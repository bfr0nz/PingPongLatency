import Foundation
import SQLite3
import Testing

@testable import Monitor

@Test func addresses() throws {
  #expect(try TargetHost.normalize(" EXAMPLE.COM ") == "example.com")
  #expect(try TargetHost.normalize("2001:db8:0::1") == "2001:db8::1")
  for invalid in [
    "", "-f", "bad..name", "host:80", ":::", "http://example.com", "256.1.2.3", "bad\0name",
  ] {
    #expect(throws: Problem.self) { try TargetHost.normalize(invalid) }
  }
}

@Test(arguments: ["127.0.0.1", "::1", "localhost"])
func loopback(address: String) async throws {
  let probe = Pinger(address)
  for _ in 0..<5 {
    let reply = await probe.next()
    #expect(reply.error == nil)
    #expect(try #require(reply.ms) >= 0)
  }
}

@Test func longWindow() throws {
  var history = History()
  let now = Date()
  for i in 0...43200 {
    history.append(
      Sample(
        date: now.addingTimeInterval(Double(i - 43200)), ms: i == 42 ? 999 : i == 43 ? nil : 1,
        error: nil))
  }
  let (stats, points) = history.snapshot(now: now, window: 720, plot: true)
  #expect(stats.count == 43201)
  #expect(stats.failed == 1)
  #expect(stats.maxMS == 999)
  #expect(stats.average == 44198.0 / 43200)
  #expect(points.count <= 482)
  #expect(points.contains { $0.ms == 999 })
  #expect(points.contains { $0.ms == nil })
  let (short, empty) = history.snapshot(now: now, window: 1, plot: false)
  #expect(short.count == 61)
  #expect(short.loss == 0)
  #expect(empty.isEmpty)
}

@Test func noReplies() {
  var stats = Stats()
  #expect(stats.loss == nil)
  stats.add(Sample(date: Date(), ms: nil, error: "Timeout"))
  #expect(stats.loss == 100)
  #expect(stats.average == nil)
  #expect(stats.maxMS == nil)
}

@Test func persistence() async throws {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let path = folder.appending(path: "latency.sqlite3").path
  let store = try Store(path: path)
  _ = try await store.load()
  var host = try await store.add("localhost", label: " Self ", interval: 1)
  await #expect(throws: Problem.self) { try await store.add("LOCALHOST", label: "", interval: 2) }
  await #expect(throws: Problem.self) { try await store.add("example.com", label: "", interval: 3) }
  host.interval = 10
  try await store.update(host)
  let failure = Sample(date: Date().addingTimeInterval(-2), ms: nil, error: "Timeout")
  try await store.record(failure, for: host)
  try await store.record(
    Sample(date: Date().addingTimeInterval(-1), ms: 0.125, error: nil), for: host)
  let reopened = try Store(path: path)
  #expect(try await reopened.load() == [host])
  let data = await reopened.snapshot(selected: host.id, window: 15)
  #expect(data.stats[host.id]?.loss == 50)
  #expect(data.stats[host.id]?.average == 0.125)
  #expect(data.points.first?.error == "Timeout")
  try await reopened.remove(host.id)
  try await reopened.record(failure, for: host)
  #expect(try await reopened.load().isEmpty)
  var db: OpaquePointer?
  sqlite3_open(path, &db)
  defer { sqlite3_close(db) }
  var query: OpaquePointer?
  sqlite3_prepare_v2(db, "SELECT count(*) FROM ping_results", -1, &query, nil)
  defer { sqlite3_finalize(query) }
  #expect(sqlite3_step(query) == SQLITE_ROW)
  #expect(sqlite3_column_int(query, 0) == 0)
}

@Test func originalDatabase() async throws {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let path = folder.appending(path: "latency.sqlite3").path
  var db: OpaquePointer?
  #expect(sqlite3_open(path, &db) == SQLITE_OK)
  let fixture = """
    PRAGMA user_version=1;
    CREATE TABLE hosts(id INTEGER PRIMARY KEY AUTOINCREMENT,target TEXT NOT NULL UNIQUE,label TEXT,
        interval_seconds INTEGER NOT NULL DEFAULT 2,enabled INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,last_checked_at TEXT);
    CREATE TABLE ping_results(id INTEGER PRIMARY KEY AUTOINCREMENT,host_id INTEGER NOT NULL,
        target TEXT NOT NULL,checked_at TEXT NOT NULL,latency_ms REAL,success INTEGER NOT NULL,
        error TEXT,FOREIGN KEY(host_id) REFERENCES hosts(id) ON DELETE CASCADE);
    INSERT INTO hosts(target,created_at) VALUES('localhost',datetime('now'));
    INSERT INTO ping_results(host_id,target,checked_at,latency_ms,success)
        VALUES(1,'localhost',strftime('%Y-%m-%dT%H:%M:%S.123456789+00:00','now','-5 seconds'),3.75,1);
    """
  #expect(sqlite3_exec(db, fixture, nil, nil, nil) == SQLITE_OK)
  sqlite3_close(db)
  let store = try Store(path: path)
  #expect(try await store.load().first?.target == "localhost")
  let data = await store.snapshot(selected: 1, window: 1)
  #expect(data.stats[1]?.average == 3.75)
}
