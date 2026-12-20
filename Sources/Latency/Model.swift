import Monitor
import SwiftUI

enum Page: String, CaseIterable {
  case monitor = "Monitor"
  case sessions = "Sessions"
  case diagnostics = "Diagnostics"
}

@MainActor @Observable
final class Model {
  var page = Page.monitor { didSet { refresh() } }
  var visible = true { didSet { refresh() } }
  var hosts = [TargetHost]()
  let diagnostics = DiagnosticSession()
  var selected: Int? {
    didSet {
      if oldValue != selected { diagnostics.select(current?.target) }
      refresh()
    }
  }
  var window = 15 { didSet { refresh() } }
  var data = Dashboard()
  var error: String?
  var ready = false
  var paused = false { didSet { restart() } }
  var asleep = false { didSet { restart() } }
  var current: TargetHost? { hosts.first { $0.id == selected } }
  @ObservationIgnored private var store: Store?
  @ObservationIgnored private var jobs = [Int: Task<Void, Never>]()
  @ObservationIgnored private var repaint: Task<Void, Never>?

  func start() async {
    guard store == nil else { return }
    do {
      let database = try await Task.detached(priority: .utility) {
        let folder = URL.applicationSupportDirectory.appending(path: "com.pingpong.latency")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Store(path: folder.appending(path: "latency.sqlite3").path)
      }.value
      hosts = try await database.load()
      store = database
      selected = hosts.first?.id
      ready = true
      restart()
    } catch { self.error = error.localizedDescription }
  }

  func save(_ existing: TargetHost?, target: String, label: String, interval: Int) async throws {
    guard let store else { return }
    let host: TargetHost
    if var edit = existing {
      edit.interval = interval
      edit.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
      try await store.update(edit)
      host = edit
      hosts.removeAll { $0.id == edit.id }
    } else {
      host = try await store.add(target, label: label, interval: interval)
    }
    hosts.append(host)
    hosts.sort { $0.target < $1.target }
    selected = host.id
    run(host)
  }

  func remove(_ host: TargetHost) async {
    do {
      try await store?.remove(host.id)
      jobs.removeValue(forKey: host.id)?.cancel()
      hosts.removeAll { $0.id == host.id }
      selected = hosts.first?.id
    } catch { self.error = error.localizedDescription }
  }

  func sessions(_ id: Int) async throws -> [Recording] {
    try await store?.reports(id) ?? []
  }
  func record(_ id: Int, start: Bool) async {
    do {
      if start { try await store?.startSession(id) } else { try await store?.endSession(id) }
      refresh()
    } catch { self.error = error.localizedDescription }
  }

  private func restart() {
    jobs.values.forEach { $0.cancel() }
    jobs.removeAll()
    for host in hosts { run(host) }
    refresh()
  }

  private func run(_ host: TargetHost) {
    jobs.removeValue(forKey: host.id)?.cancel()
    guard let store, !paused, !asleep else { return }
    jobs[host.id] = Task {
      let probe = Pinger(host.target)
      while !Task.isCancelled {
        let deadline = ContinuousClock.now.advanced(by: .seconds(host.interval))
        let sample = await probe.next()
        guard !Task.isCancelled else { return }
        do {
          try await store.record(sample, for: host)
          refresh(coalesce: true)
        } catch {
          self.error = error.localizedDescription
          paused = true
          return
        }
        try? await Task.sleep(until: deadline, tolerance: .milliseconds(25), clock: .continuous)
      }
    }
  }

  // Combine nearby completions. A selection change always wins over a queued update.
  private func refresh(coalesce: Bool = false) {
    guard let store else { return }
    if !visible {
      repaint?.cancel()
      repaint = nil
      return
    }
    if coalesce && repaint != nil { return }
    repaint?.cancel()
    repaint = Task {
      if coalesce { try? await Task.sleep(for: .milliseconds(150)) }
      guard !Task.isCancelled else { return }
      let next = await store.snapshot(selected: page == .monitor ? selected : nil, window: window)
      guard !Task.isCancelled else { return }
      data = next
      repaint = nil
    }
  }
}
