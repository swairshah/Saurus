import AppKit
import SwiftUI
import Testing

@testable import Saurus

private struct ListsOverWorkspace: View {
  @ObservedObject var ws: Workspace
  let click: () -> Void

  var body: some View {
    ZStack {
      Color.gray.contentShape(Rectangle()).onTapGesture(perform: click)
      if ws.activityPopup != nil { ActivityPopup(ws: ws) }
      if let palette = ws.palette {
        if let path = palette.pathPicker {
          PathBrowserView(model: path, card: palette.card).id(palette.id)
        } else {
          PaletteView(ws: ws, model: palette).id(palette.id)
        }
      }
    }.frame(width: 780, height: 570)
  }
}

extension WorkspaceInteractionTests {
  @Test @MainActor func listClickThrough() async throws {
    let ws = activityFixture()
    ws.horizontal = true
    var clicks = 0
    let view = NSHostingView(rootView: ListsOverWorkspace(ws: ws) { clicks += 1 })
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 780, height: 570), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.contentView = view
    window.orderBack(nil)
    ws.window = window
    ws.installEventMonitor()
    defer {
      ws.stop()
      window.orderOut(nil)
    }
    func settle() async throws {
      try await Task.sleep(for: .milliseconds(70))
      view.layoutSubtreeIfNeeded()
    }
    func click(_ point: CGPoint) async throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        NSApp.sendEvent(event)
      }
      try await settle()
    }
    let outside = CGPoint(x: 25, y: 85)
    for name in [
      "session.switch", "client.palette.toggle", "client.sidebar.activity.toggle",
      "pane.insert_path",
    ] {
      ws.perform(name)
      try await settle()
      let bounds = ws.palette?.card ?? ws.activityCard
      let card = try #require(bounds.view, "mounted card for \(name)")
      let rect = card.convert(card.bounds, to: nil)
      let compact = name == "client.palette.toggle" || name == "session.switch"
      #expect((compact ? rect.width == 330 : rect.width > 500) && !rect.contains(outside))
      let before = clicks
      try await click(CGPoint(x: rect.minX + 15, y: rect.maxY - 23))
      #expect(clicks == before && (ws.palette != nil || ws.activityPopup != nil), "inside \(name)")
      try await click(outside)
      #expect(
        clicks == before + 1 && ws.palette == nil && ws.activityPopup == nil, "outside \(name)")
    }
    #expect(clicks == 4)
    ws.perform("client.palette.toggle")
    try await settle()
    let palette = try #require(ws.palette?.card.view)
    let rect = palette.convert(palette.bounds, to: nil)
    // The first row opens Change Session. Its click must stay in the card
    // even though that action replaces the list under the pointer.
    try await click(CGPoint(x: rect.minX + 65, y: rect.maxY - 59))
    #expect(ws.palette?.listMode == .switcher && clicks == 4)
    ws.dismiss()
    try await settle()
    ws.input("Rename Tab") { _ in Issue.record("Unexpected rename") }
    try await settle()
    try await click(outside)
    #expect(clicks == 4 && ws.palette == nil)
  }
}
