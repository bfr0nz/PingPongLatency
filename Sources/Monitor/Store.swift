import Foundation
import OSLog
import SQLite3

private final class Database {
  let db: OpaquePointer
  init(path: String) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
      sqlite3_close(handle)
      throw Problem("Could not open history at \(path)")
    }
    db = handle
    sqlite3_busy_timeout(db, 3000)
  }
  deinit { sqlite3_close(db) }
  var issue: Problem { Problem(String(cString: sqlite3_errmsg(db))) }
  func script(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw issue }
  }
  func query(_ sql: String, _ args: [String?] = [], read: (OpaquePointer) -> Void = { _ in }) throws
  {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw issue }
    defer { sqlite3_finalize(stmt) }
    for (index, arg) in args.enumerated() {
      guard
        sqlite3_bind_text(
          stmt, Int32(index + 1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
          == SQLITE_OK
      else { throw issue }
    }
    while true {
      switch sqlite3_step(stmt) {
      case SQLITE_ROW: read(stmt)
      case SQLITE_DONE: return
      default: throw issue
      }
    }
  }
}

private func text(_ row: OpaquePointer, _ i: Int32) -> String? {
  sqlite3_column_text(row, i).map { String(cString: $0) }
}

package struct Dashboard: Sendable {
  package var stats: [Int: Stats] = [:]
  package var points: [Sample] = []
  package var now = Date()
  package init() {}
}

package actor Store {
  private let db: Database
  private var hosts = [TargetHost]()
  private var histories = [Int: History]()
  private var pruneAt = Date.distantPast
  private let logger = Logger(subsystem: "com.pingpong.latency", category: "Echo")
  private let formatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()

  package init(path: String) throws {
    let connection = try Database(path: path)
    db = connection
    var version: Int32 = 0
    try connection.query("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
    guard version <= 1 else { throw Problem("History was created by a newer version.") }
    try connection.script(
      """
      PRAGMA foreign_keys=ON;
      PRAGMA journal_mode=WAL;
      PRAGMA synchronous=NORMAL;
      BEGIN IMMEDIATE;
      CREATE TABLE IF NOT EXISTS hosts(
          id INTEGER PRIMARY KEY AUTOINCREMENT, target TEXT NOT NULL UNIQUE, label TEXT,
          interval_seconds INTEGER NOT NULL DEFAULT 2, enabled INTEGER NOT NULL DEFAULT 1,
          created_at TEXT NOT NULL, last_checked_at TEXT);
      CREATE TABLE IF NOT EXISTS ping_results(
          id INTEGER PRIMARY KEY AUTOINCREMENT, host_id INTEGER NOT NULL, target TEXT NOT NULL,
          checked_at TEXT NOT NULL, latency_ms REAL, success INTEGER NOT NULL, error TEXT,
          FOREIGN KEY(host_id) REFERENCES hosts(id) ON DELETE CASCADE);
      CREATE INDEX IF NOT EXISTS idx_ping_results_host_time ON ping_results(host_id,checked_at);
      CREATE INDEX IF NOT EXISTS idx_ping_results_time ON ping_results(checked_at);
      PRAGMA user_version=1;
      COMMIT;
      """)
  }

  package func load() throws -> [TargetHost] {
    try prune(Date())
    var loaded = [TargetHost]()
    try db.query(
      "SELECT id,target,label,interval_seconds FROM hosts WHERE enabled=1 ORDER BY target"
    ) { row in
      let interval = Int(sqlite3_column_int(row, 3))
      loaded.append(
        TargetHost(
          id: Int(sqlite3_column_int64(row, 0)), target: text(row, 1)!, label: text(row, 2) ?? "",
          interval: TargetHost.intervals.contains(interval) ? interval : 2))
    }
    var cache = [Int: History]()
    try db.query(
      """
      SELECT host_id,(julianday(checked_at)-2440587.5)*86400,latency_ms,success,error
      FROM ping_results ORDER BY checked_at,id
      """
    ) { row in
      guard sqlite3_column_type(row, 1) != SQLITE_NULL else { return }
      let sample = Sample(
        date: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)),
        ms: sqlite3_column_int(row, 3) == 1 ? sqlite3_column_double(row, 2) : nil,
        error: text(row, 4))
      cache[Int(sqlite3_column_int64(row, 0)), default: History()].append(sample)
    }
    histories = cache
    hosts = loaded
    return hosts
  }

  private func prune(_ now: Date) throws {
    guard now >= pruneAt else { return }
    try db.query(
      "DELETE FROM ping_results WHERE checked_at < ?",
      [formatter.string(from: now.addingTimeInterval(-46800))])
    pruneAt = now.addingTimeInterval(300)
  }

  package func add(_ raw: String, label: String, interval: Int) throws -> TargetHost {
    let target = try TargetHost.normalize(raw)
    guard TargetHost.intervals.contains(interval) else { throw Problem("Invalid interval.") }
    guard !hosts.contains(where: { $0.target == target }) else {
      throw Problem("Already monitoring \(target).")
    }
    let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
    try db.query(
      "INSERT INTO hosts(target,label,interval_seconds,created_at) VALUES(?,?,?,?)",
      [target, name, String(interval), formatter.string(from: Date())])
    let host = TargetHost(
      id: Int(sqlite3_last_insert_rowid(db.db)), target: target, label: name, interval: interval)
    hosts.append(host)
    return host
  }

  package func update(_ host: TargetHost) throws {
    guard TargetHost.intervals.contains(host.interval),
      let i = hosts.firstIndex(where: { $0.id == host.id })
    else { throw Problem("Invalid host or interval.") }
    try db.query(
      "UPDATE hosts SET interval_seconds=?,label=? WHERE id=?",
      [String(host.interval), host.label, String(host.id)])
    hosts[i] = host
  }

  package func remove(_ id: Int) throws {
    try db.query("DELETE FROM hosts WHERE id=?", [String(id)])
    hosts.removeAll { $0.id == id }
    histories[id] = nil
  }

  package func record(_ sample: Sample, for host: TargetHost) throws {
    guard hosts.contains(where: { $0.id == host.id }) else { return }
    try prune(sample.date)
    try db.query(
      "INSERT INTO ping_results(host_id,target,checked_at,latency_ms,success,error) VALUES(?,?,?,?,?,?)",
      [
        String(host.id), host.target, formatter.string(from: sample.date),
        sample.ms.map { String($0) }, sample.ms == nil ? "0" : "1", sample.error,
      ])
    histories[host.id, default: History()].append(sample)
    if let ms = sample.ms {
      if ms >= 250 { logger.warning("High latency for \(host.target): \(ms) ms") }
    } else {
      logger.warning("Ping failed for \(host.target): \(sample.error ?? "unknown")")
    }
  }

  package func snapshot(selected: Int?, window: Int) -> Dashboard {
    var result = Dashboard()
    for host in hosts {
      let (stats, points) = (histories[host.id] ?? History()).snapshot(
        now: result.now, window: window, plot: host.id == selected)
      result.stats[host.id] = stats
      if selected == host.id { result.points = points }
    }
    return result
  }
}
