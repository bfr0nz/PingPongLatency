import Monitor
import SwiftUI

private enum Check: String, CaseIterable {
  case trace = "Traceroute"
  case dns = "DNS"
  case tcp = "TCP"
  case https = "HTTPS"
  var explanation: String {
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

struct DiagnosticsView: View {
  let initial: String
  @ViewState private var target = ""
  @ViewState private var port = "443"
  @ViewState private var check = Check.trace
  @ViewState private var running: Task<Void, Never>?
  @ViewState private var hops = [Hop]()
  @ViewState private var timing: Timing?
  @ViewState private var status = ""
  @ViewState private var failure = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Picker("Diagnostic", selection: $check) {
        ForEach(Check.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden().disabled(running != nil)
      HStack {
        TextField("Hostname or IP address", text: $target).disabled(running != nil)
        if check == .tcp {
          TextField("Port", text: $port).frame(width: 65).disabled(running != nil)
        }
        if running == nil {
          Button("Run", action: run).buttonStyle(.borderedProminent).disabled(target.isEmpty)
        } else {
          ProgressView().controlSize(.small)
          Button("Stop", action: stop)
        }
      }
      Text(check.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(
        horizontal: false, vertical: true)
      Divider()
      if !failure.isEmpty { Text(failure).foregroundStyle(.orange) }
      if let timing {
        Text(latency(timing.ms)).font(.largeTitle.bold()).monospacedDigit()
        Text(timing.detail).textSelection(.enabled)
      }
      if !status.isEmpty { Text(status).font(.headline) }
      if !hops.isEmpty {
        let peak = hops.compactMap(\.ms).max() ?? 1
        ScrollView {
          VStack(spacing: 12) {
            ForEach(hops) { hop in
              HStack {
                Text("\(hop.id)").foregroundStyle(.secondary).frame(width: 24)
                Text(hop.address).font(.system(.callout, design: .monospaced)).frame(
                  width: 185, alignment: .leading
                ).textSelection(.enabled)
                GeometryReader { geo in
                  if let ms = hop.ms {
                    Capsule().fill(.teal).frame(
                      width: max(3, geo.size.width * ms / max(0.001, peak)))
                  } else {
                    Divider().frame(maxHeight: .infinity)
                  }
                }.frame(height: 9)
                Text(latency(hop.ms)).monospacedDigit().frame(width: 95, alignment: .trailing)
              }
            }
          }
        }
      }
      Spacer(minLength: 0)
    }.padding(24)
      .onAppear { target = initial }
      .onChange(of: check) { clear() }
      .onChange(of: target) { clear() }
      .onChange(of: port) { clear() }
      .onDisappear { stop() }
  }

  private func clear() {
    hops = []
    status = ""
    timing = nil
    failure = ""
  }
  private func stop() {
    running?.cancel()
    running = nil
    status = "Stopped"
  }
  private func run() {
    clear()
    running = Task { @MainActor in
      defer { if !Task.isCancelled { running = nil } }
      do {
        let result: Timing
        switch check {
        case .trace:
          status = "Tracing route…"
          let message = try await Diagnostics.trace(target) { hop in
            await MainActor.run { if !Task.isCancelled { hops.append(hop) } }
          }
          if !Task.isCancelled { status = message }
          return
        case .dns: result = try await Diagnostics.dns(target)
        case .tcp:
          guard let number = UInt16(port), number > 0 else {
            failure = "Choose a port from 1 to 65535."
            return
          }
          result = try await Diagnostics.tcp(target, port: number)
        case .https: result = try await Diagnostics.https(target)
        }
        if !Task.isCancelled { timing = result }
      } catch {
        if !Task.isCancelled {
          status = ""
          failure = error.localizedDescription
        }
      }
    }
  }
}
