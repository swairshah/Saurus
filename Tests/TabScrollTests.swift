import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

private final class ScrollTestWindow: NSWindow {
  override var isKeyWindow: Bool { true }
  override var canBecomeKey: Bool { true }
}

private final class PaneWheel: NSEvent {
  var point = CGPoint.zero
  var precise = true
  override var type: EventType { .scrollWheel }
  override var locationInWindow: NSPoint { point }
  override var modifierFlags: ModifierFlags { [] }
  override var hasPreciseScrollingDeltas: Bool { precise }
  override var isDirectionInvertedFromDevice: Bool { true }
  override var phase: Phase { precise ? .began : [] }
  override var momentumPhase: Phase { [] }
  override var scrollingDeltaX: CGFloat { 0 }
  override var scrollingDeltaY: CGFloat { precise ? 52 : 1 }
}

@Test @MainActor func initialScrollLifetime() {
  let start = ContinuousClock.now
  let old = PaneWheel(), first = PaneWheel(), second = PaneWheel()
  var events = InitialScroll()
  events.append(old, now: start)
  events.append(first, now: start + .milliseconds(500))
  events.append(second, now: start + .milliseconds(900))
  let fresh = events.take(now: start + .seconds(1))
  #expect(fresh.map(ObjectIdentifier.init) == [ObjectIdentifier(first), ObjectIdentifier(second)])
  #expect(events.take(now: start + .seconds(1)).isEmpty)
  for _ in 0..<200 { events.append(first, now: start) }
  #expect(events.take(now: start).count == 128)
}

private struct ScrollTestTabs: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    if let tab = ws.tab { LayoutView(ws: ws, tab: tab) }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_WHEEL_ADDRESS"] != nil))
@MainActor func scrollImmediatelyAfterTabSwitch() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  ws.updateAppearance()
  let h = Host("wheel", "Lab", try #require(env["SAURUS_WHEEL_ADDRESS"]))
  ws.hosts.append(h)
  let window = ScrollTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 800, height: 540),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  let content = NSHostingView(rootView: ScrollTestTabs(ws: ws).frame(width: 800, height: 540))
  window.contentView = content
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  ws.connect(h)
  defer {
    ws.stop()
    window.orderOut(nil)
  }

  func wait(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  try await wait("tabs") { h.connected && ws.tabOrder.count == 4 }
  let ordered = ws.tabOrder.map(\.1)
  let tabs = [ordered[0], ordered[3]]
  ws.select(h, tabs[0])
  try await wait("first tab") {
    h.surfaces[ws.block?.id ?? ""]?.session.readViewportText()?.contains("READY") == true
  }
  for index in [1, 0] {
    if index == 1 {
      ws.select(h, tabs[index])
    } else {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .control,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false,
          keyCode: 48))
      #expect(ws.handle(event))
    }
    #expect(ws.tab?.id == tabs[index].id)
    let id = try #require(ws.block?.id)
    let surface = try #require(h.surfaces[id])
    // Scroll in the first mounted frame, before the remote application
    // has restored mouse reporting. The return visit reuses a live pane.
    try await wait("mounted pane") {
      surface.state.attachedPlatformView?.window === window && surface.state.surfaceSize != nil
    }
    if index == 1 {
      #expect(!surface.state.isMouseCaptured)
      #expect(surface.session.readViewportText()?.contains("READY") != true)
    }
    let view = try #require(surface.state.attachedPlatformView as? AccessibleTerminal)
    let grid = try #require(surface.state.surfaceSize)
    let origin = grid.centeredFrame(scale: window.backingScaleFactor).origin
    let wheel = PaneWheel()
    wheel.precise = index == 1
    wheel.point = view.convert(
      CGPoint(
        x: origin.x + CGFloat(grid.cellWidthPixels) * 14.5 / window.backingScaleFactor,
        y: view.bounds.height - origin.y - CGFloat(grid.cellHeightPixels) * 6.5 / window.backingScaleFactor),
      to: nil)
    #expect(window.firstResponder === view)
    #expect(!ws.handleSidebarGesture(wheel))
    view.scrollWheel(with: wheel)
    try await wait("wheel report") { surface.session.readViewportText()?.contains("WHEEL") == true }
    let text = try #require(surface.session.readViewportText())
    #expect(text.contains("WHEEL 64 15 7"), "First report \(text.prefix(70))")
    view.selectAll(nil)
    try await wait("selection in mouse mode") { surface.state.selectionRegion != nil }
    view.scrollWheel(with: wheel)
    try await wait("clear mouse-mode selection") { surface.state.selectionRegion == nil }
    #expect(surface.scroller?.isEnabled == false)
  }

  // Park a still-connecting pane, then return to it while the queued
  // event would still be fresh. It must not reach either program.
  func earlyWheel(_ tab: Saurus.Tab) async throws -> Surface {
    ws.select(h, tab)
    let id = try #require(ws.block?.id)
    let pane = try #require(h.surfaces[id])
    try await wait("initial grid") {
      pane.ready && pane.state.attachedPlatformView?.window === window
    }
    try #require(!pane.screenReady)
    let view = try #require(pane.state.attachedPlatformView as? AccessibleTerminal)
    let wheel = PaneWheel()
    wheel.precise = false
    wheel.point = view.convert(CGPoint(x: 60, y: 150), to: nil)
    view.scrollWheel(with: wheel)
    return pane
  }

  let parked = try await earlyWheel(ordered[1])
  let history = try await earlyWheel(ordered[2])
  try await wait("history scrolled from first wheel") {
    guard let rows = history.scroller?.rows else { return false }
    return rows.count > 150 && rows.top < rows.last
  }
  ws.select(h, ordered[1])
  #expect(h.surfaces[ws.block?.id ?? ""] === parked)
  try await wait("restored app") {
    parked.screenReady && parked.session.readViewportText()?.contains("READY") == true
  }
  try await Task.sleep(for: .milliseconds(350))
  #expect(parked.session.readViewportText()?.contains("WHEEL") == false)
}

@Test func terminalScrollRange() {
  for (count, page, top, expected) in [(0, 0, 7, 0), (12, 24, 1, 0), (50, 0, 60, 49), (100, 20, -5, 0)] {
    let rows = ScrollRows(count: count, page: page, top: top)
    #expect(rows.top == expected)
    #expect(rows.fraction > 0 && rows.fraction <= 1)
  }
  let rows = ScrollRows(TerminalScrollbar(total: 120, offset: 27, len: 30))
  #expect(rows.position == 0.3 && rows.fraction == 0.25)
  #expect(rows.row(at: rows.position) == 27)
  #expect(rows.row(at: -0.1) == 0 && rows.row(at: 1.1) == 90)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_SCROLLER_LAB"] != nil))
@MainActor func desktopScrollbar() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = ["terminal.cursor.blink": "off", "terminal.cursor.corners": "true"]
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.local.config = ["key_steps": [
    ["op": "bind", "keys": ["ctrl+u"], "action": "pane.send_key", "args": ["key": "x"]] as Object,
    ["op": "bind", "keys": ["ctrl+w", "y"], "action": "client.key.forward"] as Object,
  ]]
  ws.dark = false
  ws.scrollerStyle = .overlay
  ws.updateAppearance()
  let h = Host("scroll", "Lab", try #require(env["SAURUS_SCROLLER_LAB"]))
  ws.hosts = [h]
  ws.host = h
  let size = CGSize(width: 720, height: 378)
  let window = ScrollTestWindow(
    contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
    defer: false)
  ws.window = window
  let root = NSHostingView(rootView: ScrollTestTabs(ws: ws).frame(width: size.width, height: size.height))
  window.contentView = root
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  ws.connect(h)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func wait(_ name: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(name) \(h.status) \(ws.notice)", code: 1)
  }
  func capture(_ name: String, _ view: NSView) throws {
    guard let dir = env["SAURUS_SCROLL_PROOF"] else { return }
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
  }
  try await wait("attach") { h.connected && ws.tabOrder.count == 1 }
  ws.select(h, ws.tabOrder[0].1)
  try await wait("fixture") {
    h.surfaces[ws.block?.id ?? ""]?.session.readViewportText()?.contains("READY") == true
  }
  let s = try #require(h.surfaces[ws.block?.id ?? ""])
  let view = try #require(s.state.attachedPlatformView as? AccessibleTerminal)
  let bar = try #require(s.scroller)
  let initial = view.bounds.width
  #expect(!bar.pinned && bar.alphaValue == 0 && !bar.isEnabled)
  h.terminal("write", ["data": "start\r"])
  try await wait("output") { bar.rows.count > 180 && bar.rows.top == bar.rows.last }
  #expect(bar.alphaValue == 0 && bar.isEnabled)
  // The scroller covers the visible pane, excluding Ghostty's cropped edges.
  #expect(abs(bar.bounds.height - (view.bounds.height - ws.panePadding.overhang.height)) <= 1)
  let point = bar.convert(CGPoint(x: bar.bounds.maxX - 2, y: bar.bounds.midY), to: root)
  func checkRightEdge() {
    let hit = root.hitTest(point)
    let reachesTerminal = hit === view
    #expect(reachesTerminal, "Right edge received by \(String(describing: hit))")
  }
  checkRightEdge()
  let wheel = PaneWheel()
  wheel.point = view.convert(CGPoint(x: 40, y: 70), to: nil)
  wheel.precise = false
  view.scrollWheel(with: wheel)
  try await wait("wheel") { bar.rows.top < bar.rows.last }
  #expect(bar.alphaValue > 0 && bar.doubleValue < 1)
  try capture("overlay", bar)
  try capture("overlay-pane", root)
  try await wait("fade") { bar.alphaValue == 0 }
  checkRightEdge()
  ws.perform("client.scroll.top")
  try await wait("top") { bar.rows.top == 0 && bar.alphaValue > 0 }
  #expect(bar.doubleValue == 0)
  ws.scrollerStyle = .legacy
  try await wait("fixed gutter") { bar.pinned && view.bounds.width < initial }
  #expect(abs(initial - view.bounds.width - TerminalScroller.width) < 1)
  #expect(window.firstResponder === view)
  try await Task.sleep(for: .milliseconds(1000))
  #expect(bar.alphaValue == 1 && bar.isEnabled)
  try capture("pinned", bar)
  try capture("pinned-pane", root)
  let knob = bar.rect(for: .knob)
  let center = CGPoint(x: knob.midX, y: knob.midY)
  #expect(root.hitTest(bar.convert(center, to: root)) === bar)
  func mouse(_ type: NSEvent.EventType, _ position: CGPoint) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
      with: type, location: bar.convert(position, to: nil), modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
  }
  let end = NSPoint(x: center.x, y: bar.bounds.midY)
  // AppKit can stop the enclosing run loop when it finishes tracking.
  // Post and consume the entire gesture in a nested loop, keeping the
  // Swift Testing async main loop alive (swiftlang/swift#91716).
  func track(_ action: @MainActor @escaping @Sendable () -> Void) {
    let timer = Timer.scheduledTimer(withTimeInterval: 0.002, repeats: false) { _ in
      MainActor.assumeIsolated { action() }
    }
    let deadline = Date(timeIntervalSinceNow: 1)
    while timer.isValid && Date() < deadline {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
    }
    #expect(!timer.isValid)
    timer.invalidate()
  }
  let up = try mouse(.leftMouseUp, end)
  let drag = try mouse(.leftMouseDragged, end)
  let down = try mouse(.leftMouseDown, center)
  track {
    NSApp.postEvent(up, atStart: true)
    NSApp.postEvent(drag, atStart: true)
    window.sendEvent(down)
  }
  try await wait("native drag") { bar.rows.position > 0.4 && bar.rows.position < 0.6 }
  #expect(window.firstResponder === view)
  #expect(bar.rows.top == Int(s.state.scrollbar?.offset ?? 0))
  ws.copyCommand("enter")
  try await wait("copy") { ws.copyBuffer?.top == bar.rows.top }
  let frozen = try #require(ws.copyBuffer)
  let live = s.state.scrollbar
  view.scrollWheel(with: wheel)
  try await wait("scroll snapshot") { ws.copyBuffer?.top == frozen.top - 3 }
  #expect(s.state.scrollbar == live)
  bar.doubleValue = 0
  #expect(bar.sendAction(bar.action, to: bar.target))
  try await wait("copy top") { ws.copyBuffer?.top == 0 && bar.rows.top == 0 }
  #expect(s.state.scrollbar == live)
  ws.copyCommand("exit")
  try await wait("resume") { bar.rows == ScrollRows(live) }
  ws.scrollerStyle = .overlay
  try await wait("restore overlay") { !bar.pinned && view.bounds.width == initial }
  #expect(bar.alphaValue == 0)
  bar.viewWillStartLiveResize()
  #expect(bar.alphaValue == 1)
  bar.viewDidEndLiveResize()
  try await wait("end resize") { bar.alphaValue == 0 }

  // The program logs input without echoing. No output is available to
  // clear a selection, reveal the live prompt or restart the cursor.
  let path = try #require(env["SAURUS_SCROLLER_INPUT"])
  let cursor = s.display.cursor
  func event(_ letter: String, _ code: UInt16, control: Bool = false, up: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
      with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: control ? .control : [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: letter, charactersIgnoringModifiers: letter,
      isARepeat: false, keyCode: code))
  }
  func selectedHistory() async throws {
    ws.perform("client.scroll.top")
    try await wait("history") { bar.rows.top == 0 && cursor.isHidden }
    view.selectAll(nil)
    try await wait("selection") { s.state.surface?.hasSelection() == true }
    #expect(bar.rows.top == 0)
  }
  func received(_ text: String) async throws {
    try await wait("recorded \(text)") {
      (try? String(contentsOfFile: path, encoding: .utf8)) == text
    }
    // Allow the frame after the IO callback while staying well below
    // the next 750 ms blink. A natural blink must not satisfy the check.
    for _ in 0..<12 {
      if bar.rows.top == bar.rows.last && !cursor.isHidden { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(s.state.surface?.hasSelection() == false)
    #expect(!view.hasMarkedText())
    #expect(bar.rows.top == bar.rows.last)
    #expect(s.session.readViewportText()?.contains("LIVE PROMPT") == true)
    #expect(cursor.superlayer != nil && !cursor.isHidden)
  }
  try await selectedHistory()
  #expect(!ws.sendPaneKey(["key": "ctrl+"]))
  #expect(bar.rows.top == 0 && s.state.surface?.hasSelection() == true)
  try #require(ws.handle(try event("u", 32, control: true)))
  try await received("x")
  try await selectedHistory()
  try #require(ws.handle(try event("w", 13, control: true)))
  #expect(bar.rows.top == 0 && s.state.surface?.hasSelection() == true)
  try #require(ws.handle(try event("y", 16)))
  #expect(ws.releaseForwardedKey(try event("y", 16, up: true)))
  try await received("xy")
  ws.prefs["terminal.cursor.blink"] = "slow"
  s.preferences(ws)
  try await wait("blink off phase") { cursor.isHidden && s.display.blinking }
  try #require(ws.sendPaneKey(["key": "s"]))
  try await received("xys")
  try await wait("second blink off phase") { cursor.isHidden && s.display.blinking }
  view.keyDown(with: try event("z", 6))
  view.keyUp(with: try event("z", 6, up: true))
  try await received("xysz")
  // Ghostty processes scrolling on its IO queue. The published scrollbar
  // can still report the live prompt while the move into history is queued.
  let rapid: [Object] = [
    ["action": "client.scroll.top"], ["action": "pane.send_key", "args": ["key": "r"]],
  ]
  ws.performQueuedActions(rapid[...])
  try await received("xyszr")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_COPY_ADDRESS"] != nil))
@MainActor func desktopCopyViewport() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  // updateAppearance saves the fixed screenshot settings in the test runner.
  let defaults = UserDefaults.standard
  let saved = ["font", "fontSize", "dayTheme", "nightTheme", "blink", "cursor", "hideHeaders"]
    .map { ($0, defaults.object(forKey: $0)) }
  defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
  let ws = Workspace(helperURL: helper)
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  // Give each disposable server the same grid. The header contains the
  // temporary working directory and overlay scrollbars fade on a timer.
  ws.headers = false
  ws.scrollerStyle = .legacy
  ws.size = 12
  ws.font = "Menlo"
  ws.dark = false
  ws.dayTheme = "Buttercream Diner"
  ws.updateAppearance()
  let h = Host("copy", "Lab", try #require(env["SAURUS_COPY_ADDRESS"]))
  ws.hosts.append(h)
  let window = ScrollTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 800, height: 540),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  let content = NSHostingView(rootView: ScrollTestTabs(ws: ws).frame(width: 800, height: 540))
  window.contentView = content
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  ws.connect(h)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func wait(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  func press(_ letter: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: letter,
        charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
    #expect(ws.handle(event))
  }
  try await wait("tabs") { h.connected && ws.tabOrder.count == 1 }
  ws.select(h, ws.tabOrder[0].1)
  try await wait("ready") {
    h.surfaces[ws.block?.id ?? ""]?.session.readViewportText()?.contains("READY") == true
  }
  let s = try #require(h.surfaces[ws.block?.id ?? ""])
  h.terminal("write", ["base64": Data("start\n".utf8).base64EncodedString()])
  try await wait("output") {
    s.session.readViewportText()?.contains("workspace > completed") == true
      && (s.state.scrollbar?.total ?? 0) > 110
  }
  // Exercise the real renderer. A changing counter alone doesn't show that
  // the selected row is visible or that Escape gives the terminal focus.
  try press("f", 3, .command)
  let find = try #require(ws.findPanel)
  find.changeQuery("TASK-")
  try await wait("120 matches") {
    find.counter.stringValue == "1/120" && find.selected == 0
  }
  try press("g", 5, [.command, .shift])
  try await wait("wrap to the oldest result") {
    find.counter.stringValue == "120/120" && s.session.readViewportText()?.contains("task-001") == true
  }
  try press("g", 5, .command)
  try await wait("wrap to the newest result") {
    find.counter.stringValue == "1/120" && s.session.readViewportText()?.contains("task-120") == true
  }
  find.changeQuery("task-052")
  try await wait("middle result") {
    find.counter.stringValue == "1/1" && s.session.readViewportText()?.contains("task-052") == true
  }
  try press("\u{1b}", 53)
  try await wait("focus after finding a result") {
    ws.findPanel == nil && window.firstResponder === s.state.attachedPlatformView
  }
  print("Find wrapped through 120 results, revealed row 52 and returned focus to the terminal")
  ws.perform("client.scroll.bottom")
  // Ghostty can repaint before publishing the new scrollbar offset.
  try await wait("return to prompt") {
    guard let bar = s.state.scrollbar else { return false }
    return bar.offset + bar.len == bar.total
      && s.session.readViewportText()?.contains("workspace > completed") == true
  }

  let start = ProcessInfo.processInfo.systemUptime
  try press("c", 8, [.command, .shift])
  let live = try #require(ws.copyBuffer)
  print("Copy mode opened synchronously in \((ProcessInfo.processInfo.systemUptime-start)*1000) ms")
  #expect(live.lines[live.cursor.row] == "workspace > completed")
  #expect(live.cursor.col == "workspace > completed".count)
  #expect(live.page == Int(s.state.surfaceSize?.rows ?? 0))
  let jump = ProcessInfo.processInfo.systemUptime
  try press("g", 5)
  #expect(ws.copyBuffer?.cursor.row == 0)
  try await wait("active colors") {
    ws.copyBuffer?.spans(live.cursor.row).first?.style.ink == .rgb(0x0c2238)
  }
  let firstLine = try #require(live.lines.firstIndex { $0.hasPrefix("line 001") })
  try await wait("colors after jumping to history") {
    ws.copyBuffer?.spans(firstLine).first?.style.ink == .index(1)
  }
  #expect(ws.copyBuffer?.cursor.row == 0)
  #expect(ws.copyBuffer?.styledPages.count == 2)
  let history = ProcessInfo.processInfo.systemUptime
  print("Jump to colored history in \((history - jump) * 1000) ms")
  #expect(ws.copyScroll("client.scroll.pages", ["count": 1]))
  let moved = try #require(ws.copyBuffer)
  #expect(moved.top == live.page)
  let next = moved.top + moved.page - 1
  #expect(moved.spans(next).first?.style.ink == .index(1))
  #expect(moved.pendingStyles.isEmpty)
  print("Adjacent page already styled on the first scroll event")

  // A replay can omit older rows. Screen-relative offsets then point to
  // other text on the server, while the live page is still addressable.
  var short = CopyBuffer(live.lines.suffix(live.page * 2).joined(separator: "\n"), columns: live.columns)
  short.page = live.page
  short.move("history_bottom")
  ws.copyBuffer = short
  ws.sampleCopyStyles()
  try await wait("active colors after a shorter replay") {
    ws.copyBuffer?.spans(short.cursor.row).first?.style.ink == .rgb(0x0c2238)
  }
  #expect(ws.copyBuffer?.lines == short.lines)
  #expect(ws.copyBuffer?.styledPages.first?.coverage == short.sample.coverage)
  try press("q", 12)
  #expect(s.state.scrollToRow(5))
  try await wait("scrollbar") { s.state.scrollbar?.offset == 5 }
  let visible = try #require(s.session.readViewportText())
  try press("c", 8, [.command, .shift])
  let scrolled = try #require(ws.copyBuffer)
  #expect(scrolled.top == 5 && scrolled.cursor.row == 5)
  let displayed = scrolled.lines.dropFirst(scrolled.top).prefix(scrolled.page).joined(
    separator: "\n")
  #expect(displayed == visible)
  try press("v", 9, .shift)
  try press("j", 38)
  let expected = visible.components(separatedBy: "\n").prefix(2).joined(separator: "\n") + "\n"
  #expect(ws.copyBuffer?.selected == expected)
  try await wait("scrollback colors") {
    ws.copyBuffer?.spans(scrolled.top).first?.style.ink == .index(1)
  }
  #expect(ws.copyBuffer?.spans(scrolled.top).first?.style.bold == true)
  #expect(ws.copyBuffer?.selected == expected)
  try press("g", 5, .shift)
  #expect(ws.copyBuffer?.cursor.row == scrolled.lines.count - 1)
  try press("q", 12)
  try await Task.sleep(for: .milliseconds(160))
  #expect(ws.copyBuffer == nil)
  #expect(s.state.scrollbar?.offset == 5)
  #expect(s.session.readViewportText() == visible)

  try press("c", 8, [.command, .shift])
  try press("v", 9)
  try press("j", 38)
  let selection = try #require(ws.copyBuffer?.selected)
  #expect(selection.contains("/workspace/milestones/"))
  let original = try #require(ws.copyBuffer?.columns)
  func resize(_ width: CGFloat) {
    content.rootView = ScrollTestTabs(ws: ws).frame(width: width, height: 540)
    window.setContentSize(CGSize(width: width, height: 540))
    content.layoutSubtreeIfNeeded()
  }
  resize(230)
  try await wait("narrow") { (ws.copyBuffer?.columns ?? original) < 38 }
  #expect(ws.copyBuffer?.selected == selection)
  #expect((ws.copyBuffer?.lines.count ?? 0) > scrolled.lines.count)
  try press("/", 44)
  let frozen = try #require(ws.findPanel)
  frozen.changeQuery("milestones/task-074")
  try await wait("frozen search over a soft wrap") {
    frozen.counter.stringValue == "1/1" && ws.copyBuffer?.selected.contains("task-073") == true
  }
  let preview = try #require(ws.copyBuffer?.selected)
  h.terminal("write", ["base64": Data("more output\n".utf8).base64EncodedString()])
  try await wait("background output") {
    s.state.surface?.readScreenText()?.contains("more output") == true
  }
  resize(800)
  try await wait("wide") { ws.copyBuffer?.columns == original }
  #expect(ws.copyBuffer?.lines == scrolled.lines)
  #expect(ws.findPanel === frozen && ws.copyBuffer?.selected == preview)
  frozen.changeQuery("more output")
  try await wait("live output excluded from copy Find") {
    !frozen.counter.isHidden && frozen.counter.stringValue == "0/0"
  }
  frozen.changeQuery("task-")
  try await wait("frozen search through 120 lines") { frozen.counter.stringValue == "1/120" }
  try press("g", 5, [.command, .shift])
  #expect(frozen.counter.stringValue == "120/120")
  try press("\u{1b}", 53)
  try await wait("focus after leaving copy Find") {
    ws.findPanel == nil && window.firstResponder === s.state.attachedPlatformView
  }
  #expect(ws.copyBuffer?.selected == selection)
  #expect(ws.copyBuffer?.top == scrolled.top)
  print("Copy Find followed reflow, excluded live output and restored the selection on Escape")
  try press("q", 12)

  // A full-screen app starts a new grid. The primary buffer and its
  // scrollbar must not change the copy cursor or the selected characters.
  h.terminal("write", ["data": "enter\n"])
  try await wait("alternate buffer") {
    s.display.alternateScreen && s.session.readViewportText()?.contains("किZ") == true
  }
  try press("c", 8, [.command, .shift])
  let alternate = try #require(ws.copyBuffer)
  #expect(alternate.top == 0)
  #expect(alternate.lines.first == "FULL SCREEN")
  #expect(!alternate.lines.contains(where: { $0.contains("task-") }))
  #expect(alternate.cursor == .init(row: 3, col: 3))
  #expect(alternate.column(alternate.cursor) == 4)
  try press("h", 4)
  try press("v", 9, .control)
  try press("k", 40)
  #expect(ws.copyBuffer?.selected == "🇯🇵\nZ")
  #expect(ws.copyBuffer?.selectedCells(3) == 3..<5)
  try await wait("alternate buffer color") {
    ws.copyBuffer?.spans(3).last?.style.ink == .index(2)
  }
  try press("q", 12)
  h.terminal("write", ["data": "leave\n"])
  try await wait("return to primary buffer") {
    !s.display.alternateScreen && s.state.surface?.readScreenText()?.contains("BACK TO SHELL") == true
  }
  let primaryViewport = try #require(s.session.readViewportText())
  try press("c", 8, [.command, .shift])
  let restored = try #require(ws.copyBuffer)
  #expect(restored.lines.contains(where: { $0.contains("task-001") }))
  #expect(!restored.lines.contains("FULL SCREEN"))
  #expect(restored.lines.dropFirst(restored.top).prefix(restored.page).joined(separator: "\n")
    == primaryViewport)
  try press("q", 12)
  print("Copy Mode tracked Unicode cells on the alternate screen and restored shell history")

  // Exercise a legacy server that ignores the area argument. Leave its
  // scrollback intact, including enough VT to require more than one reply.
  h.terminal("write", ["data": "large\n"])
  try await wait("large history") {
    s.session.readViewportText()?.contains("LARGE END") == true
      && (s.state.scrollbar?.total ?? 0) > 15_900
  }
  try press("c", 8, [.command, .shift])
  let large = try #require(ws.copyBuffer)
  let last = try #require(large.lines.firstIndex(of: "LARGE END"))
  let first = try #require(large.lines.firstIndex(of: "styled-00000 界界界界界"))
  let middle = first + 8000
  #expect(large.lines[middle] == "styled-08000 界界界界界")
  #expect(large.lines[last - 1].isEmpty)
  #expect(large.lines[last - 2].hasSuffix("界 wrap"))
  try press("g", 5)
  try await wait("last colored prompt and first colored history page") {
    ws.copyBuffer?.spans(last).first?.style.ink == .rgb(0x0c2238)
      && ws.copyBuffer?.spans(first).first?.style.ink == .index(1)
  }
  #expect(ws.copyBuffer?.spans(last - 2).first?.style.ink == .index(5))
  #expect(ws.copyBuffer?.spans(last - 2).first?.style.italic == true)
  let midStart = ProcessInfo.processInfo.systemUptime
  ws.copyBuffer?.top = middle
  ws.copyBuffer?.cursor = .init(row: middle, col: 0)
  try press("v", 9, .shift)
  let selected = try #require(ws.copyBuffer?.selected)
  #expect(selected == "styled-08000 界界界界界\n")
  try await wait("middle of colored scrollback") {
    ws.copyBuffer?.spans(middle).first?.style.ink == .index(3)
  }
  if env["SAURUS_COPY_DENSE"] == "1" {
    #expect(ws.copyBuffer?.spans(middle).last?.style.ink == .rgb(0x84b290))
  }
  let elapsed = ProcessInfo.processInfo.systemUptime - midStart
  print("Middle page in \(Int(elapsed * 1000)) ms")
  #expect(ws.copyBuffer?.selected == selected)
  #expect(ws.copyBuffer?.spans(middle + 1).first?.style.ink == .index(1))
  if let path = env["SAURUS_COPY_FRAME"] {
    // The style request publishes before SwiftUI redraws the overlay.
    // Capture the mounted pane on the same Retina grid as the live text.
    try await Task.sleep(for: .milliseconds(80))
    content.layoutSubtreeIfNeeded()
    content.displayIfNeeded()
    let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
    content.cacheDisplay(in: content.bounds, to: image)
    let data = try #require(image.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: path))
  }
  // Neither jump hits a decoded style page. The older server already
  // supplied both regions in the same snapshot as the previous reads.
  for row in [first + 7500, first + 15_750] {
    ws.copyBuffer?.top = row
    ws.copyBuffer?.cursor = .init(row: row, col: 0)
    try await wait("jump outside the last decoded pages") {
      ws.copyBuffer?.spans(row).first?.style.ink == .index(1)
    }
  }
  try press("q", 12)
  print("Copy Mode kept colors at both ends and in the middle of 16,000 styled rows")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PROMPTS_ADDRESS"] != nil))
@MainActor func jumpAcrossReplayedAndLivePrompts() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  ws.updateAppearance()
  let host = Host("prompts", "Lab", try #require(env["SAURUS_PROMPTS_ADDRESS"]))
  ws.hosts.append(host)
  let window = ScrollTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 800, height: 540),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  window.contentView = NSHostingView(rootView: ScrollTestTabs(ws: ws).frame(width: 800, height: 540))
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  ws.connect(host)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func text() -> String {
    host.surfaces[ws.block?.id ?? ""]?.session.readViewportText() ?? ""
  }
  func wait(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(step) \(host.status) \(ws.notice) \(text().prefix(84))", code: 1)
  }
  func jump(_ previous: Bool) throws {
    let key = previous ? "\u{f700}" : "\u{f701}"
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: key,
      charactersIgnoringModifiers: key, isARepeat: false, keyCode: previous ? 126 : 125))
    try #require(ws.handle(event))
  }

  try await wait("session") { host.connected && ws.tabOrder.count == 1 }
  ws.select(host, ws.tabOrder[0].1)
  for phase in ["saved", "live"] {
    if phase == "live" {
      ws.perform("client.scroll.bottom")
      host.terminal("write", ["data": "next\r"])
    }
    try await wait("\(phase) shell output") { text().contains("end-\(phase)") }
    try jump(true)
    try await wait("\(phase) previous") { text().hasPrefix("\(phase)-prompt-") }
    let first = String(text().prefix(16))
    try jump(true)
    try await wait("\(phase) older") {
      text().hasPrefix("\(phase)-prompt-") && !text().hasPrefix(first)
    }
    try jump(false)
    try await wait("\(phase) next") { text().hasPrefix(first) }
  }
}
