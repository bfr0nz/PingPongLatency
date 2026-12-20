import Monitor
import SwiftUI

struct DiagnosticsView: View {
  @Bindable var session: DiagnosticSession
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Picker("Diagnostic", selection: $session.check) {
        ForEach(Check.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden().disabled(session.running != nil)
      HStack {
        TextField("Hostname, IP or website address", text: $session.target).disabled(
          session.running != nil)
        if session.check == .tcp {
          TextField("Port", text: $session.port).frame(width: 65).disabled(session.running != nil)
        }
        if session.running == nil {
          Button("Run", action: session.run).buttonStyle(.borderedProminent).keyboardShortcut(
            .defaultAction)
        } else {
          ProgressView().controlSize(.small)
          Button("Stop", action: session.stop)
        }
      }
      .onSubmit { session.run() }
      if session.empty {
        HStack {
          Text("Enter a host or try").foregroundStyle(.secondary)
          Button("example.com") { session.target = "example.com" }.buttonStyle(.link)
          Button("localhost") { session.target = "localhost" }.buttonStyle(.link)
        }
      }
      // A vertically fixed paragraph can demand a full line per character
      // when NavigationSplitView measures its minimum width.
      Text(session.check.explanation).font(.callout).foregroundStyle(.secondary)
      Divider()
      if !session.failure.isEmpty { Text(session.failure).foregroundStyle(.orange) }
      if let timing = session.timing {
        Text(latency(timing.ms)).font(.largeTitle.bold()).monospacedDigit()
        Text(timing.detail).textSelection(.enabled)
      }
      if !session.status.isEmpty { Text(session.status).font(.headline) }
      if !session.hops.isEmpty {
        let peak = session.hops.compactMap(\.ms).max() ?? 1
        ScrollView {
          VStack(spacing: 12) {
            ForEach(session.hops) { hop in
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
  }
}
