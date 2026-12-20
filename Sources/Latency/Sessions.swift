import Monitor
import SwiftUI

struct SessionButton: View {
  let host: TargetHost
  let model: Model
  @ViewState private var busy = false
  var body: some View {
    let active = model.data.active[host.id] != nil
    Button {
      busy = true
      Task {
        await model.record(host.id, start: !active)
        busy = false
      }
    } label: {
      Label(
        active ? "End Session" : "Start Session",
        systemImage: active ? "stop.fill" : "record.circle")
    }.disabled(busy || (!active && model.paused))
  }
}

struct SessionsView: View {
  let host: TargetHost
  let model: Model
  @ViewState private var past = [Recording]()
  var body: some View {
    let current = model.data.active[host.id]
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Sessions").font(.title2.bold())
        Spacer()
        SessionButton(host: host, model: model)
      }
      if current == nil && past.isEmpty {
        ContentUnavailableView(
          "No sessions yet", systemImage: "record.circle",
          description: Text("Start a session to save a performance report for this target."))
      } else {
        ScrollView {
          LazyVStack(spacing: 12) {
            if let current { report(current) }
            ForEach(past) { report($0) }
          }.padding(2)
        }
      }
    }.padding(24).task(id: current?.id) {
      do {
        let reports = try await model.sessions(host.id)
        if !Task.isCancelled { past = reports.filter { $0.ended != nil } }
      } catch { model.error = error.localizedDescription }
    }
  }
  func report(_ item: Recording) -> some View {
    let stats = item.stats
    return GroupBox {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text(item.started.formatted(date: .abbreviated, time: .standard)).bold()
          Spacer()
          if let end = item.ended {
            Text(end.formatted(date: .abbreviated, time: .standard))
          } else {
            Text(model.paused ? "Paused" : "Recording").foregroundStyle(.red)
          }
        }
        Text(
          "\(stats.count) probes · \(stats.failed) failed · \(Duration.seconds(max(0,(item.ended ?? model.data.now).timeIntervalSince(item.started))).formatted(.time(pattern:.hourMinuteSecond)))"
        ).foregroundStyle(.secondary)
        HStack {
          value("Average", latency(stats.average))
          value("Peak", latency(stats.maxMS))
          value("Jitter", latency(stats.jitter))
          value("Loss", stats.loss.map { String(format: "%.1f%%", $0) } ?? "—")
        }
      }.padding(10)
    }
  }
  func value(_ name: String, _ content: String) -> some View {
    VStack(alignment: .leading) {
      Text(name).font(.caption).foregroundStyle(.secondary)
      Text(content).font(.headline).monospacedDigit()
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
