import Monitor
import SwiftUI

@main
struct LatencyApp: App {
  @ViewState private var model = Model()
  var body: some Scene {
    Window("Ping Pong Latency", id: "monitor") {
      MainView(model: model)
        .frame(minWidth: 840, minHeight: 535)
        .task { await model.start() }
        .onReceive(
          NotificationCenter.default.publisher(
            for: NSApplication.didChangeOcclusionStateNotification)
        ) { _ in
          model.visible = NSApp.occlusionState.contains(.visible)
        }
        .onReceive(
          NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
        ) { _ in model.asleep = true }
        .onReceive(
          NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
        ) { _ in model.asleep = false }
    }.defaultSize(width: 1080, height: 670)
  }
}

func latency(_ ms: Double?) -> String {
  guard let ms else { return "—" }
  return ms.formatted(.number.precision(.fractionLength(ms < 1 ? 3 : 1))) + " ms"
}

struct MainView: View {
  @Bindable var model: Model
  @ViewState private var showingForm = false
  @ViewState private var editing: TargetHost?
  @ViewState private var deleting: TargetHost?
  var body: some View {
    NavigationSplitView {
      List(selection: $model.selected) {
        Section("Targets") {
          ForEach(model.hosts) { host in
            let stats = model.data.stats[host.id]
            let latest = stats?.latest
            HStack(spacing: 10) {
              Image(
                systemName: model.paused
                  ? "pause.circle"
                  : latest == nil
                    ? "circle.dotted"
                    : latest?.ms == nil ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
              )
              .foregroundStyle(
                model.paused || latest == nil
                  ? Color.secondary : latest?.ms == nil ? .orange : .green)
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Text(host.name).fontWeight(.medium).lineLimit(1)
                  if model.data.active[host.id] != nil {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red).help(
                      "Recording session")
                  }
                }
                HStack {
                  Text(
                    latest == nil ? "Waiting" : latest?.ms == nil ? "No reply" : latency(latest?.ms)
                  )
                  Spacer()
                  if let loss = stats?.loss { Text(String(format: "%.1f%% loss", loss)) }
                }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
              }
            }.padding(.vertical, 6).tag(host.id)
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 210, ideal: 245, max: 340)
      .safeAreaInset(edge: .bottom) {
        Button {
          add()
        } label: {
          Label("Add Target", systemImage: "plus")
        }
        .buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding()
        .keyboardShortcut("n").disabled(!model.ready)
      }
    } detail: {
      VStack(spacing: 0) {
        Picker("View", selection: $model.page) {
          ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 330).padding(.top, 16)
        Group {
          if model.page == .diagnostics {
            DiagnosticsView(initial: model.current?.target ?? "").id(model.selected)
          } else if let host = model.current {
            if model.page == .sessions {
              SessionsView(host: host, model: model).id(host.id)
            } else {
              Detail(host: host, model: model)
            }
          } else if !model.ready && model.error == nil {
            ProgressView("Opening history…")
          } else if !model.ready {
            ContentUnavailableView(
              "Couldn’t open history", systemImage: "externaldrive.badge.exclamationmark",
              description: Text(model.error ?? ""))
          } else {
            ContentUnavailableView {
              Label("Ping Pong Latency", systemImage: "waveform.path.ecg.rectangle")
            } description: {
              Text(
                model.hosts.isEmpty
                  ? "Track round-trip time and packet loss for a Mac, router or server."
                  : "Select a target in the sidebar.")
            } actions: {
              Button("Add Target…", action: add).buttonStyle(.borderedProminent)
            }
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .navigationTitle(model.current?.name ?? "Ping Pong Latency")
      .navigationSubtitle(
        model.paused
          ? "Paused" : model.current.map { "\($0.target)  ·  Every \($0.interval)s" } ?? ""
      )
      .toolbar {
        Button {
          model.paused.toggle()
        } label: {
          Label(
            model.paused ? "Resume All" : "Pause All",
            systemImage: model.paused ? "play.fill" : "pause.fill")
        }.help(model.paused ? "Resume all targets" : "Pause all targets").disabled(
          model.hosts.isEmpty)
        if let host = model.current {
          Button {
            editing = host
            showingForm = true
          } label: {
            Label("Edit Target", systemImage: "slider.horizontal.3")
          }.help("Edit label and interval")
          Button {
            deleting = host
          } label: {
            Label("Remove Target", systemImage: "trash")
          }.help("Remove target")
        }
      }
    }
    .sheet(isPresented: $showingForm) { HostForm(model: model, host: editing) }
    .alert(
      "Remove \(deleting?.name ?? "target")?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      presenting: deleting
    ) { host in
      Button("Remove", role: .destructive) { Task { await model.remove(host) } }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("All saved readings and sessions for this target will be deleted.")
    }
    .safeAreaInset(edge: .bottom) {
      if model.ready, let error = model.error {
        HStack {
          Text(error)
          Button("Dismiss") { model.error = nil }
        }.padding()
      }
    }
  }
  func add() {
    editing = nil
    showingForm = true
  }
}

struct HostForm: View {
  let model: Model
  let host: TargetHost?
  @Environment(\.dismiss) var dismiss
  @ViewState private var target = ""
  @ViewState private var label = ""
  @ViewState private var interval = 2
  @ViewState private var error: String?
  @ViewState private var saving = false
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      Text(host == nil ? "Add Target" : "Edit Target").font(.title2.bold())
      Form {
        TextField("Address", text: $target, prompt: Text("Hostname or IP address")).disabled(
          host != nil)
        TextField("Label", text: $label, prompt: Text("Optional"))
        Picker("Ping every", selection: $interval) {
          ForEach(TargetHost.intervals, id: \.self) { Text("\($0)s").tag($0) }
        }.pickerStyle(.segmented)
      }
      if let error { Text(error).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
        Button(host == nil ? "Add" : "Save") {
          saving = true
          Task {
            do {
              try await model.save(host, target: target, label: label, interval: interval)
              dismiss()
            } catch {
              self.error = error.localizedDescription
              saving = false
            }
          }
        }.keyboardShortcut(.defaultAction).disabled(target.isEmpty || saving)
      }
    }.padding(24).frame(width: 400)
      .onAppear {
        if let host {
          target = host.target
          label = host.label
          interval = host.interval
        }
      }
  }
}

// Select the property wrapper explicitly for Command Line Tools without SwiftUIMacros.
typealias ViewState<Value> = SwiftUI.State<Value>
