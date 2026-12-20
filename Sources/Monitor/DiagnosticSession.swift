import Foundation
import Observation

package enum Check: String, CaseIterable, Sendable {
  case trace = "Traceroute"
  case dns = "DNS"
  case tcp = "TCP"
  case https = "HTTPS"
  package var explanation: String {
    switch self {
    case .trace:
      "One probe per hop, up to 30 hops. Bars show round-trip time from this Mac. A silent router may still forward traffic."
    case .dns:
      "Time for the macOS resolver to return addresses. Cached answers and numeric addresses may resolve locally."
    case .tcp:
      "Connection time to the first resolved address, excluding DNS. The connection closes immediately."
    case .https:
      "Elapsed time through response headers for HEAD /, including DNS, TCP and TLS. Redirects are not followed."
    }
  }
}

@MainActor @Observable
package final class DiagnosticSession {
  package init() {}
  package var target = "" { didSet { if oldValue != target { clear() } } }
  package var port = "443" { didSet { if oldValue != port { clear() } } }
  package var check = Check.trace { didSet { if oldValue != check { clear() } } }
  package private(set) var running: Task<Void, Never>?
  package private(set) var hops = [Hop]()
  package private(set) var timing: Timing?
  package private(set) var status = ""
  package private(set) var failure = ""
  package var empty: Bool { target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  package func select(_ address: String?) {
    stop()
    target = address ?? ""
    clear()
  }

  private func clear() {
    hops = []
    status = ""
    timing = nil
    failure = ""
  }
  package func stop() {
    guard running != nil else { return }
    running?.cancel()
    running = nil
    status = "Stopped"
  }
  package func run() {
    guard running == nil else { return }
    clear()
    let host: String
    do { host = try Diagnostics.hostname(target) } catch {
      failure = error.localizedDescription
      return
    }
    let check = check
    let port = port.trimmingCharacters(in: .whitespacesAndNewlines)
    status = "Running " + check.rawValue + " for " + host + "…"

    running = Task { @MainActor [self] in
      guard !Task.isCancelled else { return }
      defer { if !Task.isCancelled { running = nil } }
      do {
        let result: Timing
        switch check {
        case .trace:
          status = "Tracing " + host + " · Waiting for the first hop…"
          let message = try await Diagnostics.trace(host) { hop in
            await MainActor.run {
              if !Task.isCancelled {
                self.hops.append(hop)
                self.status = "Tracing " + host + " · Hop " + String(hop.id) + " of 30"
              }
            }
          }
          if !Task.isCancelled { status = message }
          return
        case .dns: result = try await Diagnostics.dns(host)
        case .tcp:
          guard let number = UInt16(port), number > 0 else {
            status = ""
            failure = "Choose a port from 1 to 65535."
            return
          }
          result = try await Diagnostics.tcp(host, port: number)
        case .https: result = try await Diagnostics.https(host)
        }
        if !Task.isCancelled {
          timing = result
          status = check.rawValue + " · " + host
        }
      } catch {
        if !Task.isCancelled {
          status = ""
          failure = error.localizedDescription
        }
      }
    }
  }
}
