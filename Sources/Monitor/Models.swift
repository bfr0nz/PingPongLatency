import Echo
import Foundation

#if !os(macOS) || !arch(arm64)
  #error("Only arm64 macOS is supported")
#endif

package struct Problem: LocalizedError {
  package let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

package struct TargetHost: Identifiable, Sendable, Equatable {
  package let id: Int
  package let target: String
  package var label: String
  package var interval: Int
  package var name: String { label.isEmpty ? target : label }
  package static let intervals = [1, 2, 5, 10]

  static func normalize(_ raw: String) throws -> String {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var v4 = in_addr()
    var v6 = in6_addr()
    if !value.utf8.contains(0) {
      if inet_pton(AF_INET, value, &v4) == 1 { return value }
      if inet_pton(AF_INET6, value, &v6) == 1 {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return String(cString: inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count))!)
      }
    }
    let dns = value.hasSuffix(".") ? String(value.dropLast()) : value
    guard dns.utf8.count <= 253, dns.contains(where: { $0.isLetter }),
      dns.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ part in
        (1...63).contains(part.count) && part.first != "-" && part.last != "-"
          && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
      })
    else { throw Problem("Enter a hostname, IPv4 or IPv6 address.") }
    return value
  }
}

package struct Sample: Sendable, Equatable {
  package let date: Date
  package let ms: Double?
  package let error: String?
}

// The pointer never leaves the private serial queue. Blocking DNS and poll
// stay off both the main actor and the cooperative Swift executor.
package final class Pinger: @unchecked Sendable {
  private let queue = DispatchQueue(label: "latency.echo", qos: .utility)
  private let pointer = probe_create()
  private let target: String
  package init(_ target: String) { self.target = target }
  deinit { if let pointer { probe_destroy(pointer) } }

  package func next() async -> Sample {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        var message: UnsafePointer<CChar>?
        let time = pointer.map { probe_run($0, target, &message) } ?? -1
        continuation.resume(
          returning: Sample(
            date: Date(), ms: time < 0 ? nil : time,
            error: time < 0 ? message.map { String(cString: $0) } ?? "Probe unavailable" : nil))
      }
    }
  }
}

package struct Stats: Sendable {
  package var count = 0
  package var failed = 0
  private var sum = 0.0
  package var maxMS: Double?
  package var latest: Sample?
  package var average: Double? { count > failed ? sum / Double(count - failed) : nil }
  package var loss: Double? { count > 0 ? 100 * Double(failed) / Double(count) : nil }

  mutating func add(_ sample: Sample) {
    count += 1
    latest = sample
    if let ms = sample.ms {
      sum += ms
      maxMS = max(maxMS ?? 0, ms)
    } else {
      failed += 1
    }
  }

  mutating func merge(_ other: Stats) {
    count += other.count
    failed += other.failed
    sum += other.sum
    if let peak = other.maxMS { maxMS = max(maxMS ?? 0, peak) }
    latest = other.latest ?? latest
  }
}

// Summarize complete minutes once. Only boundary minutes need raw scans.
struct History {
  struct Minute {
    let start: Date
    var samples = [Sample]()
    var stats = Stats()
    mutating func add(_ s: Sample) {
      samples.append(s)
      stats.add(s)
    }
  }
  var minutes = [Minute]()

  mutating func append(_ sample: Sample) {
    let start = Date(timeIntervalSince1970: floor(sample.date.timeIntervalSince1970 / 60) * 60)
    if minutes.last?.start != start {
      minutes.append(Minute(start: start))
      minutes.removeAll { start.timeIntervalSince($0.start) > 13 * 3600 }
    }
    minutes[minutes.count - 1].add(sample)
  }

  func snapshot(now: Date, window: Int, plot: Bool) -> (Stats, [Sample]) {
    let since = now.addingTimeInterval(-Double(window * 60))
    var stats = Stats()
    var points = [Sample]()
    // Keep the peak and the last failure in each time bucket.
    let width = max(1, Double(window * 60) / 480)
    var bucket = -1
    var peak: Sample?
    var failure: Sample?
    func flush() {
      if let peak { points.append(peak) }
      if let failure { points.append(failure) }
      peak = nil
      failure = nil
    }
    for minute in minutes where minute.start.addingTimeInterval(60) > since && minute.start <= now {
      let complete = minute.start >= since && minute.start.addingTimeInterval(60) <= now
      if complete {
        stats.merge(minute.stats)
        if !plot { continue }
      }
      for s in minute.samples where s.date >= since && s.date <= now {
        if !complete { stats.add(s) }
        if !plot { continue }
        let key = Int(s.date.timeIntervalSince(since) / width)
        if key != bucket {
          flush()
          bucket = key
        }
        if let ms = s.ms {
          if ms >= peak?.ms ?? -1 { peak = s }
        } else {
          failure = s
        }
      }
    }
    flush()
    return (stats, points.sorted { $0.date < $1.date })
  }
}
