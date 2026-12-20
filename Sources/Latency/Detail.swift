import Charts
import Monitor
import SwiftUI

struct Detail: View {
  let host: TargetHost
  @Bindable var model: Model
  @ViewState private var cursor: Date?
  private var inspected: Sample? {
    guard let cursor else { return nil }
    return model.data.points.min {
      abs($0.date.timeIntervalSince(cursor)) < abs($1.date.timeIntervalSince(cursor))
    }
  }

  var body: some View {
    let stats = model.data.stats[host.id]
    VStack(alignment: .leading, spacing: 22) {
      HStack {
        Text("Overview").font(.title2.bold())
        SessionButton(host: host, model: model)
        Spacer()
        Picker("History", selection: $model.window) {
          ForEach([1, 5, 15, 60, 360, 720, 1440, 10080, 43200, 129600], id: \.self) { minutes in
            Text(
              minutes == 1440
                ? "24 hours"
                : minutes > 1440
                  ? "\(minutes/1440) days" : minutes < 60 ? "\(minutes)m" : "\(minutes/60)h"
            ).tag(minutes)
          }
        }.pickerStyle(.menu).frame(width: 165)
      }
      HStack(spacing: 0) {
        metric(model.paused ? "Last" : "Current", latency(stats?.latest?.ms))
        metric("Average", latency(stats?.average))
        metric("Maximum", latency(stats?.maxMS))
        metric("Jitter", latency(stats?.jitter)).help(
          "Mean absolute change between consecutive successful round trips, excluding gaps over 15 seconds."
        )
        metric("Packet loss", stats?.loss.map { String(format: "%.1f%%", $0) } ?? "—")
      }
      Divider()
      HStack {
        Label("Round-trip time", systemImage: "waveform.path.ecg").font(.headline)
        Spacer()
        Text("\(stats?.count ?? 0) probes  ·  \(stats?.failed ?? 0) failed").foregroundStyle(
          .secondary)
      }
      Plot(
        points: model.data.points, end: model.data.now, window: model.window,
        interval: host.interval, cursor: $cursor)
      HStack {
        if let sample = inspected ?? stats?.latest {
          Image(systemName: sample.ms == nil ? "exclamationmark.triangle.fill" : "circle.fill")
            .foregroundStyle(sample.ms == nil ? Color.orange : .teal)
          Text(
            sample.date.formatted(
              date: model.window >= 1440 ? .abbreviated : .omitted, time: .standard))
          Text(sample.error ?? latency(sample.ms)).fontWeight(.medium)
        } else {
          Text(model.paused ? "Paused" : "Waiting for a reading…")
        }
        Spacer()
        if model.window > 5 {
          let width = Stats.bucketSeconds(model.window)
          Text(
            width >= 3600
              ? "Peaks per \(Int(width/3600))h"
              : width >= 60 ? "Peaks per \(Int(width/60)) min" : "Peaks per \(width.formatted())s"
          ).foregroundStyle(
            .secondary)
        }
      }.monospacedDigit()
    }.padding(26)
  }
  func metric(_ name: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(name).foregroundStyle(.secondary)
      Text(value).font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.6)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct Plot: View {
  let points: [Sample]
  let end: Date
  let window: Int
  let interval: Int
  @Binding var cursor: Date?
  struct Reading: Identifiable {
    let id: Int
    let sample: Sample
    let group: Int
  }
  var readings: [Reading] {
    var group = 0
    let gap = max(Double(interval), Stats.bucketSeconds(window)) * 2.5
    return points.enumerated().map { index, sample in
      if sample.ms == nil
        || (index > 0 && sample.date.timeIntervalSince(points[index - 1].date) > gap)
      {
        group += 1
      }
      return Reading(id: index, sample: sample, group: group)
    }
  }
  var body: some View {
    let start = end.addingTimeInterval(-Double(window * 60))
    let top = max(1, (points.compactMap(\.ms).max() ?? 0) * 1.15)
    Chart {
      ForEach(readings) { reading in
        let s = reading.sample
        if let ms = s.ms {
          LineMark(
            x: .value("Time", s.date), y: .value("Latency", ms),
            series: .value("Segment", reading.group)
          )
          .foregroundStyle(.teal).lineStyle(StrokeStyle(lineWidth: 2))
          PointMark(x: .value("Time", s.date), y: .value("Latency", ms)).symbolSize(
            points.count < 80 ? 22 : 5
          ).foregroundStyle(.teal)
        } else {
          PointMark(x: .value("Time", s.date), y: .value("Failed", 0.0)).symbol(.cross)
            .foregroundStyle(.orange)
        }
      }
      if let cursor {
        RuleMark(x: .value("Inspect", cursor)).foregroundStyle(.secondary.opacity(0.5))
      }
    }
    .chartXScale(domain: start...end, range: .plotDimension(padding: 6))
    .chartYScale(domain: 0...top, range: .plotDimension(padding: 6))
    .chartYAxisLabel("ms")
    .chartXAxis {
      AxisMarks(values: .automatic(desiredCount: 5)) {
        AxisGridLine()
        AxisValueLabel(
          format: window > 1440
            ? .dateTime.month().day()
            : window == 1 ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
      }
    }
    .chartOverlay { proxy in
      GeometryReader { geo in
        Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
          if case .active(let location) = phase, let frame = proxy.plotFrame,
            geo[frame].contains(location)
          {
            cursor = proxy.value(atX: location.x - geo[frame].minX)
          } else {
            cursor = nil
          }
        }
      }
    }
  }
}
