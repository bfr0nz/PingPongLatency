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
  private var sampleInsert: OpaquePointer?
  deinit {
    sqlite3_finalize(sampleInsert)
    sqlite3_close(db)
  }

  // The only hot write path. Reuse the compiled statement and bind numbers directly.
  func insert(_ sample: Sample, host: TargetHost, timestamp: String) throws {
    if sampleInsert == nil {
      let sql =
        "INSERT INTO ping_results(host_id,target,checked_at,latency_ms,success,error) VALUES(?,?,?,?,?,?)"
      guard sqlite3_prepare_v2(db, sql, -1, &sampleInsert, nil) == SQLITE_OK else { throw issue }
    }
    guard let statement = sampleInsert else { throw issue }
    defer {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
    }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    guard sqlite3_bind_int64(statement, 1, Int64(host.id)) == SQLITE_OK,
      sqlite3_bind_text(statement, 2, host.target, -1, transient) == SQLITE_OK,
      sqlite3_bind_text(statement, 3, timestamp, -1, transient) == SQLITE_OK,
      sqlite3_bind_int(statement, 5, sample.ms == nil ? 0 : 1) == SQLITE_OK,
      sqlite3_bind_text(statement, 6, sample.error, -1, transient) == SQLITE_OK
    else { throw issue }
    if let ms = sample.ms, sqlite3_bind_double(statement, 4, ms) != SQLITE_OK { throw issue }
    guard sqlite3_step(statement) == SQLITE_DONE else { throw issue }
  }
  var issue: Problem { Problem(String(cString: sqlite3_errmsg(db))) }
  func script(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw issue }
  }
  func transaction(_ work: () throws -> Void) throws {
    try script("BEGIN IMMEDIATE")
    do {
      try work()
      try script("COMMIT")
    } catch {
      try? script("ROLLBACK")
      throw error
    }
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
  package var active = [Int: Recording]()
  package var now = Date()
  package init() {}
}

package struct Recording: Codable, Sendable, Identifiable {
  package let id: UUID
  package let host: Int
  package let started: Date
  package var ended: Date?
  package var stats = Stats()
}

package actor Store {
  private var active = [Int: Recording]()
  private let encoder = JSONEncoder()
  private func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try encoder.encode(value), as: UTF8.self)
  }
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
    guard version <= 2 else { throw Problem("History was created by a newer version.") }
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
      CREATE TABLE IF NOT EXISTS hours(host INTEGER REFERENCES hosts(id) ON DELETE CASCADE,
        stamp INTEGER, stats TEXT NOT NULL, PRIMARY KEY(host,stamp)) WITHOUT ROWID;
      CREATE TABLE IF NOT EXISTS recordings(id TEXT PRIMARY KEY, host INTEGER REFERENCES hosts(id) ON DELETE CASCADE,
        started REAL NOT NULL, report TEXT NOT NULL);
      CREATE INDEX IF NOT EXISTS recordings_host ON recordings(host,started);
      PRAGMA user_version=2;
      COMMIT;
      """)
  }

  package func load() throws -> [TargetHost] {
    pruneAt = .distantPast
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
    var invalid = false
    let decoder = JSONDecoder()
    try db.query("SELECT host,stamp,stats FROM hours ORDER BY host,stamp") { row in
      guard let stats = try? decoder.decode(Stats.self, from: Data((text(row, 2) ?? "").utf8))
      else {
        invalid = true
        return
      }
      cache[Int(sqlite3_column_int64(row, 0)), default: History()].archive.append(
        (Date(timeIntervalSince1970: sqlite3_column_double(row, 1)), stats))
    }
    guard !invalid else { throw Problem("Could not read hourly history.") }
    histories = cache
    hosts = loaded
    try prune(Date())
    active.removeAll()
    for host in hosts {
      if let last = try reports(host.id, limit: 1).first, last.ended == nil {
        active[host.id] = last
      }
    }
    return hosts
  }

  private func prune(_ now: Date) throws {
    guard now >= pruneAt else { return }
    let hour = History.hour(now)
    let cutoff = hour.addingTimeInterval(-43200)
    let oldest = hour.addingTimeInterval(-90 * 86400)
    // Publish the new cache only after the rollup and raw deletion commit together.
    var updated = histories
    try db.transaction {
      for id in histories.keys {
        for (stamp, stats) in updated[id]!.compact(before: cutoff) where stamp >= oldest {
          try db.query(
            "INSERT INTO hours VALUES(?,?,?)",
            [String(id), String(Int(stamp.timeIntervalSince1970)), try json(stats)])
        }
        updated[id]!.archive.removeAll { $0.date < oldest }
      }
      try db.query("DELETE FROM hours WHERE stamp < ?", [String(Int(oldest.timeIntervalSince1970))])
      try db.query(
        "DELETE FROM ping_results WHERE checked_at < ?", [formatter.string(from: cutoff)])
    }
    histories = updated
    pruneAt = hour.addingTimeInterval(3600)
  }

  package func reports(_ host: Int, limit: Int = -1) throws -> [Recording] {
    var values = [Recording]()
    var invalid = false
    let decoder = JSONDecoder()
    try db.query(
      "SELECT report FROM recordings WHERE host=? ORDER BY started DESC LIMIT ?",
      [String(host), String(limit)]
    ) { row in
      if let value = try? decoder.decode(Recording.self, from: Data((text(row, 0) ?? "").utf8)) {
        values.append(value)
      } else {
        invalid = true
      }
    }
    guard !invalid else { throw Problem("Could not read recorded session.") }
    return values
  }

  private func save(_ report: Recording) throws {
    try db.query(
      "INSERT INTO recordings VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET report=excluded.report",
      [
        report.id.uuidString, String(report.host), String(report.started.timeIntervalSince1970),
        try json(report),
      ])
  }

  package func startSession(_ id: Int) throws {
    guard active[id] == nil else { throw Problem("Already recording.") }
    let session = Recording(id: UUID(), host: id, started: Date())
    try save(session)
    active[id] = session
  }

  package func endSession(_ id: Int) throws {
    guard var session = active[id] else { throw Problem("No active recording.") }
    session.ended = Date()
    try save(session)
    active[id] = nil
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
    active[id] = nil
  }

  package func record(_ sample: Sample, for host: TargetHost) throws {
    guard hosts.contains(where: { $0.id == host.id }) else { return }
    try prune(sample.date)
    func insert() throws {
      try db.insert(sample, host: host, timestamp: formatter.string(from: sample.date))
    }
    if var session = active[host.id], sample.date >= session.started {
      session.stats.add(sample)
      try db.transaction {
        try insert()
        try save(session)
      }
      active[host.id] = session
    } else {
      try insert()
    }
    histories[host.id, default: History()].append(sample)
    if let ms = sample.ms {
      if ms >= 250 { logger.warning("High latency for \(host.target): \(ms) ms") }
    } else {
      logger.warning("Ping failed for \(host.target): \(sample.error ?? "unknown")")
    }
  }

  package func snapshot(selected: Int?, window: Int) -> Dashboard {
    var result = Dashboard()
    result.active = active
    for host in hosts {
      let (stats, points) = (histories[host.id] ?? History()).snapshot(
        now: result.now, window: window, plot: host.id == selected)
      result.stats[host.id] = stats
      if selected == host.id { result.points = points }
    }
    return result
  }
}
