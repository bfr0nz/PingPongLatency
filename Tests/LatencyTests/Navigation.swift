import Monitor
import SwiftUI
import Testing

@testable import Latency

@Test @MainActor func diagnosticsFitsWindow() async throws {
  _ = NSApplication.shared
  let model = Model()
  let db = try Store(path: ":memory:")
  let host = try await db.add("127.0.0.1", label: "Local", interval: 2)
  model.hosts = [host]
  model.selected = host.id
  model.ready = true
  let root = NSHostingView(rootView: MainView(model: model))
  root.sizingOptions = []
  let window = NSWindow(
    contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  window.contentView = root
  defer { window.contentView = nil }
  func segments(_ view: NSView) -> [NSSegmentedControl] {
    if let picker = view as? NSSegmentedControl { return [picker] }
    return view.subviews.flatMap { segments($0) }
  }
  for size in [CGSize(width: 1080, height: 670), CGSize(width: 840, height: 535)] {
    window.setContentSize(size)
    for page in [Page.monitor, .diagnostics, .monitor] {
      model.page = page
      try await Task.sleep(for: .milliseconds(100))
      root.layoutSubtreeIfNeeded()
      let controls = segments(root)
      #expect(controls.count == (page == .diagnostics ? 2 : 1))
      for control in controls {
        #expect(root.bounds.contains(control.convert(control.bounds, to: root)))
      }
    }
  }
}
