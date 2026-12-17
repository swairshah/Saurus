import AppKit
import Testing

@testable import Saurus

@Test func twoFingerSidebarGesture() {
  var gesture = SidebarGesture()
  func move(
    _ dx: CGFloat, _ dy: CGFloat = 0, phase: NSEvent.Phase = .changed,
    momentum: NSEvent.Phase = [], natural: Bool = true, right: Bool = false
  ) -> SidebarGesture.Result {
    gesture.scroll(dx: dx, dy: dy, natural: natural, phase: phase, momentum: momentum, right: right)
  }
  #expect(move(-7, phase: .began) == .consume)
  #expect(move(-40) == .show(false))
  #expect(move(90) == .consume)
  #expect(move(0, phase: .ended) == .consume)
  #expect(move(90, phase: [], momentum: .changed) == .consume)
  #expect(move(44, phase: .began) == .show(true))
  #expect(move(-45, phase: .began, natural: false) == .show(true))
  #expect(move(45, phase: .began, natural: false) == .show(false))
  #expect(move(-45, phase: .began, right: true) == .show(true))
  #expect(move(1, 10, phase: .began) == .pass)
  #expect(move(45, 4) == .pass)
  #expect(move(100, phase: []) == .pass)
  #expect(move(-10, -10, phase: .began) == .pass)
  #expect(move(-20, phase: .began) == .consume)
  #expect(move(0, phase: .cancelled) == .consume)
}

// Test window routing without moving the user's active desktop. The test
// observes the AppKit activation request, not Mission Control's animation.
@MainActor private final class SpaceWindow: NSWindow {
  var active = false
  var activations = 0
  override var isKeyWindow: Bool { active }
  override var isOnActiveSpace: Bool { active }
  override var canBecomeKey: Bool { true }
  override func makeKeyAndOrderFront(_ sender: Any?) { activations += 1 }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_TAB_LAB"] == "1"))
@MainActor func desktopTabShortcuts() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let folder = try #require(env["SAURUS_TEST_FOLDER"])
  let ws = Workspace(helperURL: helper)
  ws.prefs = ["interface.undo_close.time_limit": "10"]
  ws.horizontal = false
  ws.sidebar = true
  ws.shortcutOverrides = [:]
  ws.start()
  defer { ws.stop() }
  let h = ws.local
  func waitFor(_ description: String, _ ready: () -> Bool) async throws {
    for _ in 0..<240 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain: "\(description): \(ws.notice) \(h.status) \(ws.tab?.name ?? "-")", code: 1)
  }
  func press(
    _ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags, held: Bool = false
  ) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: held, keyCode: code))
    #expect(ws.handle(event))
  }
  try await waitFor("connection") { h.connected && h.sessions.count == 2 }
  let first = try #require(h.sessions.first?.tab)
  let second = try #require(h.sessions.last?.tab)
  let originalID = try #require(first.focused?.id)
  ws.select(h, first)
  let initial = ws.sidebar
  try press("/", 44, .command)
  try press("/", 44, .command, held: true)
  #expect(ws.sidebar != initial)
  try press("/", 44, .command)
  #expect(ws.sidebar == initial)
  try press("\t", 48, .control)
  #expect(ws.tab?.id == second.id)
  try press("\t", 48, .control, held: true)
  #expect(ws.tab?.id == first.id)
  try press("\t", 48, .control, held: true)
  #expect(ws.tab?.id == second.id)
  try press("[", 33, [.command, .shift])
  #expect(ws.tab?.id == first.id)
  try press("9", 25, .command)
  #expect(ws.tab?.id == second.id)
  try press("1", 18, .command)
  #expect(ws.tab?.id == first.id)
  try await waitFor("first session focus") { h.active == first.focused?.session }
  do {
    let another = Workspace(helperURL: helper)
    another.shortcutOverrides = [:]
    another.start()
    defer {
      another.stop()
      ws.window = nil
      another.window = nil
    }
    try await waitFor("second window connection") {
      another.local.connected && another.local.sessions.count == 2
    }
    let here = SpaceWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
    let there = SpaceWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
    here.active = true
    ws.window = here
    another.window = there
    AppPresence.shared.register(ws)
    AppPresence.shared.register(another)
    another.local.active = try #require(second.focused?.session)
    #expect(another.tab?.id == second.id)
    try press("\t", 48, .control)
    try press("9", 25, .command)
    #expect(there.activations == 2)
    #expect(ws.tab?.id == first.id)
    here.active = false
    there.active = true
    let reverse = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control, .shift], timestamp: 1,
        windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
        isARepeat: false, keyCode: 48))
    #expect(another.handle(reverse))
    #expect(here.activations == 1)
    #expect(another.tab?.id == second.id)
    here.active = true
    try press("\t", 48, .control)
    #expect(there.activations == 2)
    #expect(ws.tab?.id == second.id)
    try press("1", 18, .command)
    #expect(ws.tab?.id == first.id)
  }
  // Keeping the empty group must not leave the window without a terminal.
  ws.prefs["interface.tab_closing.last_tab"] = "keep_session"
  try press("w", 13, .command)
  try await waitFor("kept session") {
    h.sessions.count == 2 && h.sessions.first?.tabs.isEmpty == true
      && ws.recentCloses.last?.pending == false
  }
  #expect(ws.block?.id == second.focused?.id)
  let resumedID = try #require(second.focused?.id)
  #expect(h.watching.contains(resumedID))
  try press("T", 17, [.command, .shift])
  try await waitFor("undo kept session") { ws.recentCloses.isEmpty && ws.block?.id == originalID }
  ws.prefs["interface.tab_closing.last_tab"] = "close_session"
  // No wait between close and reopen. The server reply can arrive after both keystrokes.
  try press("w", 13, .command)
  try press("T", 17, [.command, .shift])
  try await waitFor("first undo") { ws.recentCloses.isEmpty && ws.block?.id == originalID }
  #expect(ws.notice.isEmpty)
  try press("w", 13, [.command, .option])
  try await waitFor("tab closed") {
    ws.tab?.id == second.id && ws.recentCloses.last?.pending == false
  }
  #expect(ws.recentCloses.last?.directory == folder)
  try press("T", 17, [.command, .shift])
  try await waitFor("tab restored") { ws.block?.id == originalID && ws.recentCloses.isEmpty }
  var directory = ""
  h.terminal("process") { p in directory = p.object("child").text("cwd") }
  try await waitFor("preserved shell directory") { directory == folder }
  ws.prefs["interface.undo_close.time_limit"] = "1"
  ws.closeItem(h, tab: first.id)
  // A close button is nested inside a clickable row. A focus callback can
  // run before the server publishes the removal, then again during teardown.
  ws.select(h, first)
  h.call("session.focus_block", ["block_id": originalID])
  try await waitFor("sidebar close") {
    ws.tab?.id == second.id && ws.recentCloses.last?.pending == false
  }
  ws.select(h, first)
  try await Task.sleep(for: .milliseconds(1300))
  #expect(ws.notice.isEmpty)
  #expect(ws.tab?.id == second.id)
  try press("T", 17, [.command, .shift])
  try await waitFor("directory fallback") {
    h.sessions.count == 2 && ws.block?.id != originalID && ws.block?.cwd == folder
  }
  #expect(ws.recentCloses.isEmpty)
  #expect(ws.host.session?.label == "one")
  directory = ""
  h.terminal("process") { p in directory = p.object("child").text("cwd") }
  try await waitFor("actual shell directory after fallback") { directory == folder }

  let existing = Set(h.sessions.map(\.id))
  var windowsRequested = [WindowTarget?]()
  ws.openWorkspaceWindow = { windowsRequested.append($0) }
  try press("n", 45, .command)
  try await waitFor("new session on current host") {
    h.sessions.count == existing.count + 1 && !existing.contains(h.active) && ws.block != nil
  }
  #expect(windowsRequested.isEmpty)
  try press("N", 45, [.command, .shift])
  #expect(windowsRequested.count == 1)
  let request = try #require(windowsRequested.first ?? nil)
  #expect(request.session == h.active && request.tab == ws.tab?.id && request.host == h.id)
  let session = h.active
  let original = try #require(ws.tab?.id)
  try press("t", 17, .command)
  try await waitFor("new tab in this session") {
    h.active == session && h.session?.tabs.count == 2 && ws.tab?.id != original
  }
  let created = try #require(ws.tab?.id)
  try press("w", 13, [.command, .option])
  try await waitFor("back to original") { ws.tab?.id == original && h.session?.tabs.count == 1 }
  try press("T", 17, [.command, .shift])
  try await waitFor("selected reopened tab") { ws.tab?.id == created && h.session?.tabs.count == 2 }
}

private final class SidebarScroll: NSEvent {
  var delta: CGFloat = 0
  var modifiers: ModifierFlags = []
  var phases: Phase = .began
  var precise = true
  override var type: EventType { .scrollWheel }
  override var modifierFlags: ModifierFlags { modifiers }
  override var hasPreciseScrollingDeltas: Bool { precise }
  override var isDirectionInvertedFromDevice: Bool { true }
  override var phase: Phase { phases }
  override var momentumPhase: Phase { [] }
  override var scrollingDeltaX: CGFloat { delta }
  override var scrollingDeltaY: CGFloat { 0 }
}

@Test @MainActor func sidebarGesturePreferences() {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.horizontal = false
  ws.sidebar = true
  ws.prefs = [:]
  let event = SidebarScroll()
  event.delta = -21
  #expect(ws.handleSidebarGesture(event))
  if ws.layoutAnimation != nil { #expect(abs(ws.sidebarExtent - (ws.width - 21)) < 0.001) }
  #expect(ws.sidebarLayoutWidth == ws.width)
  event.phases = .cancelled
  #expect(ws.handleSidebarGesture(event))
  #expect(ws.sidebar && ws.sidebarExtent == ws.width)
  event.phases = .began
  event.delta = -55
  #expect(ws.handleSidebarGesture(event))
  #expect(!ws.sidebar)
  #expect(ws.sidebarExtent == 0)
  event.delta = 17
  #expect(ws.handleSidebarGesture(event))
  if ws.layoutAnimation != nil { #expect(ws.sidebarExtent == 17) }
  #expect(ws.sidebarLayoutWidth == 0)
  event.phases = .changed
  event.delta = 55
  #expect(ws.handleSidebarGesture(event))
  event.phases = .began
  #expect(ws.sidebar)
  event.delta = -55
  ws.prefs["interface.window.sidebar_swipe"] = "option_swipe"
  #expect(!ws.handleSidebarGesture(event))
  event.modifiers = .option
  #expect(ws.handleSidebarGesture(event))
  #expect(!ws.sidebar)
  event.delta = 55
  event.precise = false
  #expect(!ws.handleSidebarGesture(event))
  event.precise = true
  ws.prefs["interface.keyboard_trackpad.use_gestures"] = "false"
  #expect(!ws.handleSidebarGesture(event))
  #expect(!ws.sidebar)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_WINDOW_LAB"] != nil))
@MainActor func desktopNewWindow() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let address = try #require(env["SAURUS_WINDOW_LAB"])
  let sid = try #require(env["SAURUS_WINDOW_SESSION"])
  let tab = try #require(env["SAURUS_WINDOW_TAB"])
  let suite = "saurus-new-window-\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let prefs = HostPreferences(defaults)
  prefs.macHosts = [["id": "remote", "label": "Studio", "endpoints": [address]]]

  func attach(_ ws: Workspace) async throws {
    ws.start()
    for _ in 0..<320 {
      if ws.host.id == "remote", ws.host.connected, ws.host.active == sid, ws.tab?.id == tab {
        #expect(ws.local.sessions.isEmpty)
        return
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "Window opened on \(ws.host.label) \(ws.host.status) \(ws.tab?.id ?? "-") \(ws.notice)", code: 1)
  }

  let initial = WindowTarget(id: UUID(), host: "remote", tab: tab, session: sid)
  let source = Workspace(target: initial, hostPreferences: prefs, helperURL: helper)
  let win = SpaceWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
  win.active = true
  source.window = win
  defer {
    source.stop()
    source.window = nil
  }
  try await attach(source)
  #expect(prefs.lastWindow?.host == "remote")
  #expect(prefs.lastWindow?.session == sid)
  #expect(prefs.lastWindow?.tab == tab)

  var requested: WindowTarget?
  source.openWorkspaceWindow = { requested = $0 }
  source.shortcutOverrides = [:]
  let event = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 1,
    windowNumber: 0, context: nil, characters: "N", charactersIgnoringModifiers: "N",
    isARepeat: false, keyCode: 45))
  #expect(source.handle(event))
  let target = try #require(requested)
  #expect(target.host == "remote" && target.session == sid && target.tab == tab)
  #expect(target.id != initial.id)
  let second = Workspace(target: target, hostPreferences: prefs, helperURL: helper)
  defer { second.stop() }
  try await attach(second)
  let other = try #require(second.host.sessions.first { $0.id != sid }?.tab)
  second.select(second.host, other)
  #expect(second.tab?.id == other.id)
  #expect(source.tab?.id == tab)
  #expect(prefs.lastWindow?.tab == tab)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_RANGE_LAB"] == "1"))
@MainActor func desktopWholeSessionRange() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Host("lab", "Lab", try #require(env["SAURUS_RANGE_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.horizontal = false
  ws.prefs = ["interface.undo_close.time_limit": "30"]
  ws.shortcutOverrides = [:]
  ws.connect(h)
  defer { ws.stop() }

  func waitFor(_ description: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(
      domain: "\(description) \(ws.notice) \(h.status) \(h.sessions.map { ($0.label, $0.tabs.count) })",
      code: 1)
  }
  func press(_ text: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags) throws {
    let event = try #require(
      NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 1,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code))
    #expect(ws.handle(event))
  }

  try await waitFor("initial sessions") { h.connected && h.sessions.count == 2 }
  let work = try #require(h.sessions.first?.tab)
  let session = try #require(h.sessions.last)
  let tabs = session.tabs
  try #require(tabs.count == 3)
  func group() -> Session? { h.sessions.first { $0.id == session.id } }
  for keep in [true, false] {
    ws.prefs["interface.tab_closing.last_tab"] = keep ? "keep_session" : "close_session"
    let anchor = keep ? 2 : 0
    ws.select(h, work)
    ws.select(h, tabs[anchor])
    ws.extendSelection(h, through: tabs[2 - anchor])
    try #require(ws.tabSelection?.ids == tabs.map(\.id))
    try press("w", 13, [.option, .command])
    if ws.pendingClose != nil { ws.confirmClose() }
    try await waitFor("closed full range, keep=\(keep)") {
      (keep ? group()?.tabs.isEmpty == true : group() == nil) && h.tab?.id == work.id
    }
    #expect(ws.tabSelection == nil)
    // The anchor closes last. Undo should put it back first, then restore
    // the siblings one by one in their original positions.
    var restored = Set<String>()
    for index in (keep ? [2, 1, 0] : [0, 2, 1]) {
      try press("t", 17, [.shift, .command])
      restored.insert(tabs[index].id)
      let expected = tabs.map(\.id).filter { restored.contains($0) }
      try await waitFor("undo \(index), keep=\(keep)") {
        group()?.tabs.map(\.id) == expected && h.tab?.id == tabs[index].id
      }
    }
    #expect(h.closingBlocks.isEmpty && ws.recentCloses.isEmpty)
  }
}
