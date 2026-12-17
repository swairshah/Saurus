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

@Test func resizingWindowKeepsSidebarEdgeAndFitsAvailableScreen() {
  let screen = CGRect(x: -1512, y: 65, width: 1512, height: 884)
  let original = CGRect(x: -1305, y: 153, width: 1098, height: 707)
  for right in [false, true] {
    func resize(_ frame: CGRect, by change: CGFloat) -> CGRect {
      SidebarWindowFrame(frame: frame, bounds: screen, minimumWidth: 650, right: right)
        .resized(by: change)
    }
    let hidden = resize(original, by: -232)
    #expect(hidden.width == 866)
    #expect(hidden.minX == original.minX + (right ? 232 : 0))
    #expect(resize(hidden, by: 232) == original)
    #expect(resize(original, by: -480).width == 650)
    let full = resize(original, by: 480)
    #expect(full.minX == screen.minX && full.maxX == screen.maxX)
    #expect(full.minY == original.minY && full.height == original.height)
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

// AppKit posts a run-loop stop when a native menu closes. The Swift
// Testing executable runs its main loop only once and can exit successfully
// before reporting a test result. Keep a nested loop alive while testing
// menu tracking, as NSApplication does in the real app.
@MainActor private final class MenuTestLoop: NSObject {
  var finished = false

  func start() {
    perform(#selector(run), with: nil, afterDelay: 0)
  }

  @objc private func run() {
    while !finished {
      CFRunLoopRunInMode(.defaultMode, 0.1, true)
    }
  }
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
    let loop = MenuTestLoop()
    if ProcessInfo.processInfo.environment["SAURUS_TRACK_MENUS"] == "1" { loop.start() }
    defer { loop.finished = true }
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
    // A key test window can still belong to a background process. Set
    // appearance independently of which app has keyboard focus on this Mac.
    let fixture = DividerFixture(ws: ws, save: { _ in }).ignoresSafeArea(.container, edges: .top)
    let view = NSHostingView(rootView: fixture.environment(\.appearsActive, true))
    win.contentView = view
    WorkspaceChrome.configure(win, quick: false, compactCenter: nil)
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
    func checkHeader(_ width: CGFloat, active: Bool = true, clickBadge: Bool = false) async throws {
      view.rootView = fixture.environment(\.appearsActive, active)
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
      #expect(abs(dot.alphaComponent - (active ? 1 : 0.5)) < 0.05)
      #expect(dot.blueComponent > dot.redComponent + 0.08)
      if let dir = ProcessInfo.processInfo.environment["SAURUS_HEADER_RENDER"] {
        let data = try #require(pixels.representation(using: .png, properties: [:]))
        let file = !active ? "header-inactive.png" : clickBadge ? "header-restored.png" : "header-\(Int(width)).png"
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
      }
    }
    try await checkHeader(167)
    try await checkHeader(222)
    try await checkHeader(480)
    try await checkHeader(480, active: false)
    // A title-bar press in a background window must reach the command
    // itself, including the unread badge over the Activity button.
    for point in [
      NSPoint(x: 396 + 8, y: 492 - WorkspaceChrome.centerY + 4.5),
      NSPoint(x: 426, y: 492 - WorkspaceChrome.centerY),
      NSPoint(x: 456, y: 492 - WorkspaceChrome.centerY),
    ] {
      let target = try #require(view.superview?.hitTest(point))
      let event = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      #expect(target.acceptsFirstMouse(for: event), "First click at \(point) hits \(type(of: target))")
    }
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

// Exercise the real terminal, list overlay and titlebar together. Only run
// against the disposable server supplied by check_sidebar_header.py.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_HEADER_LAB"] != nil))
@MainActor func desktopSidebarHeader() async throws {
  _ = NSApplication.shared
  let loop = MenuTestLoop()
  loop.start()
  defer { loop.finished = true }
  let env = ProcessInfo.processInfo.environment
  let address = try #require(env["SAURUS_HEADER_LAB"])
  try #require(address.hasPrefix("unix:///tmp/saurus-compare."))
  let suite = "Saurus.header." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let ws = Workspace(
    hostPreferences: HostPreferences(defaults),
    helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = ["interface.toolbar.layout": "left"]
  ws.local.address = address
  ws.sidebar = true
  ws.horizontal = false
  ws.width = 355
  ws.start()
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1000, height: 620),
    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
    backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isReleasedWhenClosed = false
  window.isExcludedFromWindowsMenu = true
  let root = NSHostingView(rootView: RootView(ws: ws))
  window.contentView = root
  window.orderBack(nil)
  window.makeKey()
  // Another workspace can be key when the user presses a title-bar control.
  // Keep the second window invisible and route the press through NSApp.
  let other = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
    styleMask: [.titled], backing: .buffered, defer: false)
  other.alphaValue = 0
  other.isReleasedWhenClosed = false
  other.isExcludedFromWindowsMenu = true
  other.orderBack(nil)
  defer {
    ws.stop()
    other.orderOut(nil)
    other.close()
    window.orderOut(nil)
    window.close()
  }

  func waitFor(_ stage: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(stage) \(ws.local.status) \(ws.notice)", code: 1)
  }

  func click(_ x: CGFloat, y: CGFloat = WorkspaceChrome.centerY, fromOtherWindow: Bool = false) async throws {
    if fromOtherWindow {
      other.makeKey()
      try await waitFor("background window") { !window.isKeyWindow }
    }
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try #require(NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: window.frame.height - y),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      NSApp.sendEvent(event)
      try await Task.sleep(for: .milliseconds(75))
    }
  }
  try await waitFor("terminal") { ws.block != nil && ws.surface?.attachedPlatformView?.window === window }
  try await Task.sleep(for: .milliseconds(200))
  func key(_ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = try #require(NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code))
      NSApp.sendEvent(event)
    }
  }
  try key("p", 35, .command)
  try key("h", 4)
  try await waitFor("explicit hints") { ws.explicitHints && ws.keyHintsCard.view?.window === window }
  // A background test process can have no key window at all. In that
  // case deliver the notification without activating the test app.
  let wasKey = window.isKeyWindow
  other.makeKey()
  if !wasKey {
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
  }
  try await waitFor("window change cancelled hints") { !window.isKeyWindow && ws.sequence.isEmpty }
  try await click(ws.sidebarExtent - 84, fromOtherWindow: true)
  try #require(ws.showsActivity && ws.sequence.isEmpty)
  try await click(ws.sidebarExtent - 84)
  try #require(!ws.showsActivity)
  try await click(ws.sidebarExtent - 54, fromOtherWindow: true)
  try await waitFor("palette") { ws.palette?.card.view?.window === window }
  try await click(ws.sidebarExtent - 54)
  #expect(ws.palette?.id == nil, "Clicking Command Palette again should close it")
  try await click(ws.sidebarExtent - 24, fromOtherWindow: true)
  try await waitFor("plus") { ws.local.session?.tabs.count == 2 && ws.palette == nil }
  let selected = try #require(ws.block?.id)
  let first = try #require(ws.local.session?.tabs.first)
  try key("p", 35, .command)
  try await waitFor("automatic hints") { ws.showsKeyHints && ws.keyHintsCard.view?.window === window }
  ws.select(ws.local, first)
  try await waitFor("tab change cancelled hints") {
    ws.block?.id != nil && ws.block?.id != selected && ws.sequence.isEmpty
  }

  let probe = SidebarMenuProbe()
  NotificationCenter.default.addObserver(
    probe, selector: #selector(SidebarMenuProbe.opened(_:)),
    name: NSMenu.didBeginTrackingNotification, object: nil)
  defer { NotificationCenter.default.removeObserver(probe) }
  func resizeSidebar(_ width: CGFloat) async throws {
    ws.width = width
    try await Task.sleep(for: .milliseconds(250))
    root.layoutSubtreeIfNeeded()
  }
  func choose(_ index: Int, compact: Bool = true) async throws {
    probe.menu = nil
    try await click(ws.sidebarExtent - (compact ? 24 : 54), fromOtherWindow: true)
    let menu = try #require(probe.menu)
    let titles = ["Activity", "Command Palette"] + (compact ? ["New Tab"] : [])
    try #require(menu.items.map(\.title) == titles)
    menu.performActionForItem(at: index)
  }
  try await resizeSidebar(167)
  try await choose(1)
  try await waitFor("menu palette") { ws.palette?.card.view?.window === window }
  ws.dismiss()
  try await choose(2)
  try await waitFor("menu tab") { ws.local.session?.tabs.count == 3 }
  try await choose(0)
  try #require(ws.showsActivity)

  // Growing the sidebar replaces the overflow button in two stages.
  // Check the controls still act on the same window and live session.
  try await resizeSidebar(222)
  try await choose(0, compact: false)
  try #require(!ws.showsActivity)
  try await click(ws.sidebarExtent - 24)
  try await waitFor("restored plus") { ws.local.session?.tabs.count == 4 }
  try await resizeSidebar(355)
  try await click(ws.sidebarExtent - 84)
  try #require(ws.showsActivity)
  try await click(ws.sidebarExtent - 84)
  try #require(!ws.showsActivity)
  try await click(ws.sidebarExtent - 54)
  try await waitFor("restored palette") { ws.palette?.card.view?.window === window }
  try key("g", 5)
  try await waitFor("palette hints") {
    ws.sequence.qualified == "palette/g" && ws.keyHintsCard.view?.window === window
  }
  try await click(850, y: 460)
  #expect(ws.sequence.isEmpty && ws.palette == nil)

  ws.prefs["interface.toolbar.layout"] = "above"
  ws.prefs["interface.toolbar.auto_hide_toolbar"] = "always_show"
  ws.horizontal = true
  ws.sidebar = false
  try await waitFor("horizontal toolbar") { ws.toolbarPaletteButton.view?.window === window }
  func press(_ anchor: ListCardBounds) async throws {
    let button = try #require(anchor.view)
    let frame = button.convert(button.bounds, to: nil)
    try await click(frame.midX, y: window.frame.height - frame.midY)
  }
  try await press(ws.toolbarPaletteButton)
  try await waitFor("horizontal palette") { ws.palette?.card.view?.window === window }
  try await press(ws.toolbarPaletteButton)
  #expect(ws.palette?.id == nil)
  try await press(ws.toolbarActivityButton)
  try await waitFor("horizontal activity") { ws.activityCard.view?.window === window }
  try await press(ws.toolbarActivityButton)
  #expect(ws.activityPopup == nil)
  try await press(ws.toolbarActivityButton)
  try await waitFor("activity outside click") { ws.activityCard.view?.window === window }
  try await click(850, y: 460)
  #expect(ws.activityPopup == nil)
}
