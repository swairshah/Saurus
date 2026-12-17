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

@Test func sidebarHeaderBreakpoints() {
  #expect(SidebarHeaderLayout(width: 167) == .compact)
  #expect(SidebarHeaderLayout(width: 196) == .compact)
  #expect(SidebarHeaderLayout(width: 197) == .medium)
  #expect(SidebarHeaderLayout(width: 226) == .medium)
  #expect(SidebarHeaderLayout(width: 228) == .full)
  #expect(SidebarHeaderLayout(width: 480) == .full)
}

@MainActor private final class SidebarMenuProbe: NSObject {
  var menu: NSMenu?
  var menuFrame = NSRect.zero

  @objc func measureAndClose() {
    guard let menu else { return }
    menuFrame = menu.accessibilityFrame()
    menu.cancelTrackingWithoutAnimation()
  }

  @objc func opened(_ note: Notification) {
    guard let menu = note.object as? NSMenu,
      menu.items.first?.target is SidebarMoreButton else { return }
    self.menu = menu
    // AppKit posts the notification just before it enters its tracking loop.
    perform(#selector(measureAndClose), with: nil, afterDelay: 0,
            inModes: [.eventTracking, .default])
  }
}

extension WorkspaceInteractionTests {
  @Test @MainActor func sidebarHeaderRespondsToResize() async throws {
    let ws = activityFixture()
    ws.sidebar = true
    ws.width = 167
    ws.dayTheme = "Coastal Linen"
    ws.dark = true
    ws.unreadPanes[PaneAddress(host: ws.local.id, block: "review")] = .program("done")
    #expect(ws.attentionCount() == 1)
    let win = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 492),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    win.alphaValue = 0
    win.isReleasedWhenClosed = false
    win.isExcludedFromWindowsMenu = true
    let view = NSHostingView(rootView: DividerFixture(ws: ws, save: { _ in })
      .ignoresSafeArea(.container, edges: .top))
    win.contentView = view
    WorkspaceChrome.configure(win, quick: false, compact: false)
    ws.window = win
    ws.installEventMonitor()
    win.orderBack(nil)
    win.makeKey()
    defer {
      ws.stop()
      win.orderOut(nil)
      win.close()
    }
    func click(_ x: CGFloat, up: CGFloat = 0) async throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(
          NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: 492 - WorkspaceChrome.centerY + up),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1))
        NSApp.sendEvent(event)
        try await Task.sleep(for: .milliseconds(60))
      }
    }
    func checkHeader(_ width: CGFloat, clickBadge: Bool = false) async throws {
      ws.width = width
      try await Task.sleep(for: .milliseconds(125))
      view.layoutSubtreeIfNeeded()
      if width < 228 {
        let center = NSPoint(x: width - (width == 167 ? 24 : 54),
                             y: 492 - WorkspaceChrome.centerY)
        let button = try #require(view.superview?.hitTest(center) as? SidebarMoreButton)
        #expect(button.bounds.size == NSSize(width: 28, height: 28))
        for offset in [-12.0, 12.0] {
          let edge = NSPoint(x: center.x, y: center.y + offset)
          #expect(view.superview?.hitTest(edge) === button)
        }
        #expect(!button.mouseDownCanMoveWindow && button.acceptsFirstMouse(for: nil))
        #expect(button.action == #selector(SidebarMoreButton.showMenu))
        // Native menu tracking runs a nested event loop. Exercise it alone
        // so concurrent window tests can't redirect the mouse or dismiss it.
        let menu: NSMenu
        if ProcessInfo.processInfo.environment["SAURUS_TRACK_MENUS"] == "1" {
          let probe = SidebarMenuProbe()
          NotificationCenter.default.addObserver(
            probe, selector: #selector(SidebarMenuProbe.opened(_:)),
            name: NSMenu.didBeginTrackingNotification, object: nil)
          defer { NotificationCenter.default.removeObserver(probe) }
          if clickBadge {
            try await click(center.x + 8, up: 4.5)
          } else {
            try await click(center.x)
          }
          menu = try #require(probe.menu)
          if #available(macOS 26, *) {
            let frame = win.convertToScreen(button.convert(button.bounds, to: nil))
            #expect(!probe.menuFrame.isEmpty)
            #expect(abs(probe.menuFrame.minX - frame.minX) <= 1)
            #expect(abs(probe.menuFrame.maxY - frame.minY) <= 1)
          }
        } else {
          menu = button.overflowMenu()
        }
        let titles = ["Activity", "Command Palette"] + (width == 167 ? ["New Tab"] : [])
        #expect(menu.items.map(\.title) == titles)
        #expect(menu.items.allSatisfy { $0.image != nil && $0.keyEquivalent.isEmpty })
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
          #expect(menu.items.allSatisfy { $0.preferredImageVisibility == .visible })
        }
        #endif
        menu.performActionForItem(at: 0)
        #expect(ws.showsActivity)
        menu.performActionForItem(at: 0)
        #expect(!ws.showsActivity)
        menu.performActionForItem(at: 1)
        #expect(ws.palette != nil)
        ws.dismiss()
        if width == 167 {
          ws.collapsed.insert("work")
          menu.performActionForItem(at: 2)
          #expect(!ws.collapsed.contains("work"))
        } else {
          ws.collapsed.insert("work")
          try await click(width - 24)
          #expect(!ws.collapsed.contains("work"))
        }
      }
      let area = NSRect(x: 0, y: view.isFlipped ? 0 : 492 - 86, width: width, height: 86)
      let pixels = try #require(view.bitmapImageRepForCachingDisplay(in: area))
      view.cacheDisplay(in: area, to: pixels)
      let buttonX = width - (width == 167 ? 24 : width == 222 ? 54 : 84)
      let dot = try #require(pixels.colorAt(
        x: Int((buttonX + 8) * CGFloat(pixels.pixelsWide) / width),
        y: Int((WorkspaceChrome.centerY - 4.5) * CGFloat(pixels.pixelsHigh) / area.height)
      )?.usingColorSpace(.sRGB))
      #expect(dot.alphaComponent > 0.9 && dot.blueComponent > dot.redComponent + 0.08)
      if let dir = ProcessInfo.processInfo.environment["SAURUS_HEADER_RENDER"] {
        let data = try #require(pixels.representation(using: .png, properties: [:]))
        let file = clickBadge ? "header-restored.png" : "header-\(Int(width)).png"
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
      }
    }
    try await checkHeader(167)
    try await checkHeader(222)
    try await checkHeader(480)
    try await click(396 + 8, up: 4.5)
    #expect(ws.showsActivity)
    try await click(397)
    #expect(!ws.showsActivity)
    try await click(426)
    #expect(ws.palette != nil)
    ws.dismiss()
    ws.collapsed.insert("work")
    try await click(456)
    #expect(!ws.collapsed.contains("work"))
    // Shrinking a previously expanded sidebar recreates the AppKit button.
    // A click over the unread badge must still open its three-item menu.
    ws.dark = false
    ws.unreadPanes[PaneAddress(host: ws.local.id, block: "review")] = .program("done")
    try await checkHeader(167, clickBadge: true)
    ws.prefs["interface.window.window_width"] = "true"
    try await click(107)
    #expect(!ws.sidebar)

    // The right side has room for all three controls even at minimum width.
    ws.prefs["interface.toolbar.layout"] = "right"
    ws.width = 167
    ws.sidebar = true
    try await Task.sleep(for: .milliseconds(125))
    view.layoutSubtreeIfNeeded()
    try await click(816)
    #expect(ws.showsActivity)
    try await click(816)
    #expect(!ws.showsActivity)
    try await click(786)
    #expect(ws.palette != nil)
    ws.dismiss()
    ws.collapsed.insert("work")
    try await click(756)
    #expect(!ws.collapsed.contains("work"))
  }
}
