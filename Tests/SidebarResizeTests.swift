import AppKit
import SwiftUI
import Testing

@testable import Saurus

@MainActor private struct DividerFixture: View {
  @ObservedObject var ws: Workspace
  let save: (CGFloat) -> Void

  var body: some View {
    HStack(spacing: 0) {
      if !ws.sidebarOnRight { SlidingSidebar(ws: ws, save: save) }
      Color.gray
      if ws.sidebarOnRight { SlidingSidebar(ws: ws, save: save) }
    }
  }
}

extension WorkspaceInteractionTests {
  @Test @MainActor func resizeSidebarFromEitherSide() async throws {
    let ws = activityFixture()
    ws.sidebar = true
    ws.width = 222
    let win = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 492),
      styleMask: [.borderless], backing: .buffered, defer: false)
    win.alphaValue = 0
    win.isExcludedFromWindowsMenu = true
    win.isReleasedWhenClosed = false
    var saved = [CGFloat]()
    let view = NSHostingView(rootView: DividerFixture(ws: ws) { saved.append($0) })
    win.contentView = view
    win.orderBack(nil)
    defer {
      win.orderOut(nil)
      win.close()
    }
    func settle() async throws {
      try await Task.sleep(for: .milliseconds(60))
      view.layoutSubtreeIfNeeded()
    }
    func event(_ type: NSEvent.EventType, _ x: CGFloat) async throws {
      let event = try #require(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: x, y: 315), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      win.sendEvent(event)
      try await settle()
    }
    let selected = ws.block?.id
    for right in [false, true] {
      ws.prefs["interface.toolbar.layout"] = right ? "right" : "left"
      ws.width = 222
      saved.removeAll()
      try await settle()
      func point(_ width: CGFloat) -> CGFloat { right ? 900 - width : width }
      for margin in [-3.0, 3.0] {
        let hit = view.hitTest(NSPoint(x: point(222 + margin), y: 315))
        #expect(hit is SidebarDivider.Grip)
      }
      // The pointer starts two points inside the sidebar and reverses
      // several times. The divider must continue to track it while moving.
      try await event(.leftMouseDown, point(220))
      for proposed in [312, 206, 350, 124, 542, 231, 172] {
        try await event(.leftMouseDragged, point(CGFloat(proposed - 2)))
        let expected = CGFloat(min(480, max(167, proposed)))
        #expect(ws.width == expected && ws.sidebarExtent == expected)
        let hit = view.hitTest(NSPoint(x: point(expected), y: 315))
        #expect(hit is SidebarDivider.Grip)
        #expect(saved.isEmpty)
      }
      try await event(.leftMouseUp, point(170))
      #expect(saved == [172])
      #expect(ws.block?.id == selected && ws.sidebar)
      ws.sidebar = false
      try await settle()
      #expect(!(view.hitTest(NSPoint(x: point(2), y: 315)) is SidebarDivider.Grip))
      ws.sidebar = true
    }
  }
}
