import AppKit
import SwiftUI
import Testing

@testable import Saurus

@MainActor func activityFixture() -> Workspace {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.hostFilter = .all
  ws.prefs = [:]
  ws.playActivitySound = { _, _ in }
  ws.shortcutOverrides = [:]
  ws.horizontal = false
  ws.sidebar = true
  ws.local.connected = true
  ws.local.active = "work"
  ws.local.sessions = [activitySession()]
  ws.refresh()
  return ws
}

func activitySession(
  _ states: [String] = ["", "working", "blocked", "idle"], pending: Bool = false
) -> Session {
  let ids = ["shell", "build", "review", "quiet"]
  let apps = ["zsh", "Codex", "Claude", "Pi"]
  let blocks: [Object] = states.enumerated().map { i, state in
    [
      "block_id": ids[i], "session_id": "work", "window_id": i < 3 ? "main" : "tools",
      "metadata_pending": pending,
      "program": apps[i], "state": state, "message": i == 2 ? "Approve a change" : "",
      "cwd": i == 1 ? "/tmp/Saurus" : "/tmp",
    ]
  }
  let windows: [Object] = [
    [
      "window_id": "main", "focused_block_id": "shell",
      "layers": [["layer_id": "base", "blocks": Array(blocks.prefix(3))]],
    ],
    [
      "window_id": "tools", "focused_block_id": "quiet",
      "layers": [["layer_id": "extra", "blocks": Array(blocks.dropFirst(3))]],
    ],
  ]
  return Session(["session_id": "work", "label": "Work", "windows": windows])
}

@Test @MainActor func initialSidebarReportsStayQuiet() {
  let ws = activityFixture()
  let h = ws.local
  let layout = activitySession(["", "", "", ""], pending: true)
  var sounds = 0
  ws.playActivitySound = { _, _ in sounds += 1 }
  h.sessions = [activitySession(["", "done", "error", "blocked"])]
  ws.activityChanges([layout], h)
  #expect(ws.unreadPanes.isEmpty)
  #expect(sounds == 0)
  let before = h.sessions
  h.sessions = [activitySession(["", "working", "error", "blocked"])]
  ws.activityChanges(before, h)
  let running = h.sessions
  h.sessions = before
  ws.activityChanges(running, h)
  #expect(ws.unreadPanes[PaneAddress(host: h.id, block: "build")] == .program("done"))
}

@Test @MainActor func activityUnreadBelongsToTheReportingPane() throws {
  let ws = activityFixture()
  let h = ws.local
  let previous = h.sessions
  h.sessions = [activitySession(["", "done", "error", "idle"])]
  ws.activityChanges(previous, h)
  let main = try #require(h.tab)
  #expect(ws.attentionCount() == 1)
  #expect(ws.unreadPanes.count == 2)
  #expect(ws.attentionCount(forDock: true) == 1)
  ws.select(h, main, block: "review")
  #expect(ws.block?.id == "review")
  #expect(ws.unreadPanes.count == 1 && ws.tabUnread(h, main))
  ws.prefs["status.done.dock_badge"] = "false"
  #expect(ws.attentionCount(forDock: true) == 0)
  ws.perform("client.tab.unread", ["block_id": "review", "unread": true])
  #expect(ws.attentionCount(forDock: true) == 1)
  #expect(ws.unreadPanes.count == 2)
  ws.markTab(h, main, unread: false)
  #expect(ws.unreadPanes.isEmpty && ws.attentionCount() == 0)
  ws.perform("client.tab.unread", ["window_id": "tools", "unread": true])
  #expect(ws.attentionCount() == 1)
  ws.select(h, h.sessions[0].tabs[1])
  #expect(ws.attentionCount() == 0)
  ws.markPane(h, "review")
  ws.mutedByHost[ws.local.id, default: []].insert("main")
  #expect(ws.attentionCount() == 0)
  let old = h.sessions
  h.sessions = []
  ws.activityChanges(old, h)
  #expect(ws.unreadPanes.isEmpty && ws.muted.isEmpty)
}

@Test @MainActor func activityShowsEachPaneAndSelectsItsCurrentTab() throws {
  let ws = activityFixture()
  let h = ws.local
  ws.activity = true
  ws.collapsed = ["work", "local"]
  ws.markPane(h, "shell")
  let listing = ProgramActivity(ws, query: "")
  #expect(listing.sections.map(\.id) == ["blocked", "unread", "working", "idle"])
  #expect(listing.items.map(\.pane.id) == ["review", "shell", "build", "quiet"])
  #expect(ProgramActivity(ws, query: "Approve work").items.map(\.pane.id) == ["review"])
  #expect(ProgramActivity(ws, query: "sAuRuS").items.map(\.pane.id) == ["build"])
  ws.prefs["notifications.activity.idle_in_activity"] = "false"
  ws.prefs["status.working.enabled"] = "false"
  #expect(ProgramActivity(ws, query: "").items.map(\.pane.id) == ["review", "shell"])
  ws.activityPriority = false
  #expect(ProgramActivity(ws, query: "").sections.map(\.title) == ["This Mac · Work"])
  #expect(ProgramActivity(ws, query: "Codex", includeMatches: true).items.count == 1)
  let review = try #require(listing.items.first)
  ws.visitActivity(review)
  #expect(ws.tab?.id == "main" && ws.block?.id == "review")
  #expect(ws.unreadPanes.count == 1)
  ws.visitActivity(listing.items[1])
  #expect(ws.block?.id == "shell" && ws.unreadPanes.isEmpty)
  h.closingBlocks.insert("review")
  ws.visitActivity(review)
  #expect(ws.block?.id == "shell")
  #expect(ProgramActivity(ws, query: "").items.isEmpty)
  #expect(ws.collapsed == ["work", "local"])
}

@Test @MainActor func activityCompletionTimes() async throws {
  let ws = activityFixture()
  ws.activity = true
  ws.activityPriority = true
  ws.dark = true
  ws.theme = "Charcoal Atelier"
  ws.prefs[SidebarGrid.key] = "13"
  let now = Date()
  func session(_ name: String, _ title: String, _ app: String, _ minutes: Int?) -> Session {
    var pane: Object = [
      "block_id": name, "session_id": name, "window_id": name, "program": app,
      "state": "done", "message": title,
    ]
    if let minutes {
      pane["status_updated_at"] = now.addingTimeInterval(-Double(minutes * 60) - 5)
        .ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
    let tab: Object = [
      "window_id": name, "label": title, "focused_block_id": name,
      "layers": [["layer_id": name, "blocks": [pane]]],
    ]
    return Session(["session_id": name, "label": name, "windows": [tab]])
  }
  ws.local.sessions = [
    activitySession(["", "", "", ""]),
    session("code-review", "Review API changes", "claude", 21 * 60),
    session("home", "Pi – daily report", "pi", 18 * 60),
    session("build", "Saurus Linux port", "claude", 35),
    session("studio", "Code review", "codex", 1440),
  ]
  ws.unreadPanes[PaneAddress(host: ws.local.id, block: "code-review")] = .program("done")
  let rows = ProgramActivity(ws, query: "").items
  #expect(rows.map(\.sessionName) == ["build", "home", "code-review", "studio"])
  #expect(rows.first?.title == "Saurus Linux port")
  #expect(rows.compactMap(\.completedAt).map { ProgramActivity.age(since: $0, at: now) }
    == ["35m", "18h", "21h", "1d"])
  #expect(ProgramActivity.age(since: now.addingTimeInterval(10), at: now) == "now")
  #expect(ProgramActivity.age(since: now.addingTimeInterval(-60), at: now) == "1m")
  #expect(Block(["status_updated_at": "unavailable"]).statusUpdatedAt == nil)
  if let file = ProcessInfo.processInfo.environment["SAURUS_DONE_PROOF"] {
    ws.width = 375
    let view = NSHostingView(rootView: Sidebar(ws: ws).frame(width: 375, height: 330)
      .background(ws.tabStrip).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: view.fittingSize),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.contentView = view
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(80))
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
  }
  ws.local.sessions.insert(session("old", "Legacy host", "pi", nil), at: 0)
  let priority = ProgramActivity(ws, query: "")
  #expect(priority.items.last?.sessionName == "old")
  #expect(priority.items.last?.completedAt == nil)
  ws.activityPriority = false
  #expect(ProgramActivity(ws, query: "").items.first?.sessionName == "old")
}

@Test @MainActor func activitySidebarAppearance() throws {
  let ws = activityFixture()
  ws.activity = true
  ws.dayTheme = "Buttercream Diner"
  ws.dark = false
  ws.prefs[SidebarGrid.key] = "13"
  ws.markPane(ws.local, "shell")
  let view = NSHostingView(rootView: Sidebar(ws: ws).frame(width: 184, height: 530))
  view.frame = CGRect(origin: .zero, size: view.fittingSize)
  view.layoutSubtreeIfNeeded()
  #expect(view.bounds.width == 184)
  let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: rep)
  if let output = ProcessInfo.processInfo.environment["SAURUS_ACTIVITY_SIDEBAR"] {
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: output))
  }
}

@MainActor func activityKey(
  _ text: String, _ code: UInt16,
  _ modifiers: NSEvent.ModifierFlags = []
) throws -> NSEvent {
  try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 2,
      windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
      isARepeat: false, keyCode: code))
}

@Test @MainActor func activityPopupKeyboardAndLayout() throws {
  let ws = activityFixture()
  ws.horizontal = true
  ws.sidebar = false
  ws.shortcutOverrides = ["client.sidebar.toggle": "ctrl+j", "client.tab.previous": "cmd+y"]
  let original = ws.block?.id
  #expect(ws.handle(try activityKey("f", 3, [.command, .option])))
  #expect(ws.activityPopup != nil && !ws.sidebar && !ws.filtering && MenuSnapshot(ws).activity)
  let list = ProgramActivity(ws, query: "")
  func selected() -> String? { ws.activityPopup?.highlighted(in: list)?.pane.id }
  #expect(selected() == "review")
  for (key, code, flags, result): (String, UInt16, NSEvent.ModifierFlags, String) in [
    ("j", 38, .control, "build"), ("k", 40, .control, "review"),
    ("n", 45, .control, "build"), ("p", 35, .control, "review"),
    ("\t", 48, [], "build"), ("\t", 48, .shift, "review"),
    ("\t", 48, .control, "build"), ("y", 16, .command, "review"),
    ("]", 30, [.command, .shift], "build"),
    ("\u{f701}", 125, [], "quiet"), ("\u{f700}", 126, [], "build"),
  ] {
    #expect(ws.handle(try activityKey(key, code, flags)))
    #expect(selected() == result, "key \(key) produced \(selected() ?? "nothing")")
  }
  #expect(!ws.sidebar && ws.block?.id == original)
  #expect(!ws.handle(try activityKey("a", 0)))
  ws.filterActivity("impossible")
  #expect(ws.handle(try activityKey("\r", 36)))
  #expect(ws.activityPopup != nil && ws.block?.id == original)
  ws.filterActivity("Codex")
  #expect(ws.handle(try activityKey("\r", 36)))
  #expect(ws.activityPopup == nil && ws.block?.id == "build")
  #expect(ws.handle(try activityKey(".", 47, .command)))
  #expect(ws.activityPopup != nil)
  #expect(ws.handle(try activityKey("\u{1b}", 53)))
  #expect(ws.activityPopup == nil && ws.block?.id == "build")
  #expect(ws.performSidebarToggle("client.sidebar.toggle") == false)
  #expect(!ws.sidebar)
  ws.horizontal = false
  #expect(ws.handle(try activityKey("j", 38, .control)))
  #expect(ws.sidebar)
  ws.perform("client.palette.toggle")
  #expect(ws.handle(try activityKey("j", 38, .control)))
  #expect(ws.paletteStep == 1 && ws.sidebar)
  ws.dismiss()
  ws.sidebar = false
  ws.perform("client.sidebar.filter.focus")
  #expect(ws.sidebar && ws.filtering && ws.activityPopup == nil)
  ws.filter = "Work"
  #expect(ws.handle(try activityKey("\u{1b}", 53)))
  #expect(ws.filter.isEmpty && !ws.filtering)
  ws.perform("client.sidebar.activity.toggle")
  #expect(ws.activity && ws.activityPopup == nil)
}

extension WorkspaceInteractionTests {
  @Test @MainActor func activityPopupNativeFieldAndOutsideClick() async throws {
    let ws = activityFixture()
    ws.horizontal = true
    ws.sidebar = false
    ws.dayTheme = "Buttercream Diner"
    ws.dark = false
    let original = ws.block?.id
    ws.perform("client.palette.toggle")
    let command = try #require(ws.palette?.choices.first { $0.id == "client.sidebar.filter.focus" })
    ws.dismiss(cancel: false)
    command.run()
    let frame = CGRect(x: 0, y: 0, width: 700, height: 520)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.isReleasedWhenClosed = false
    ws.window = window
    ws.installEventMonitor()
    defer { ws.stop() }
    let view = NSHostingView(
      rootView: ActivityPopup(ws: ws)
        .frame(width: frame.width, height: frame.height).background(ws.chrome))
    window.contentView = view
    window.orderBack(nil)
    window.makeKey()
    defer { window.orderOut(nil) }
    view.layoutSubtreeIfNeeded()
    func findField(_ v: NSView) -> NSTextField? {
      if let f = v as? SearchInput.Field { return f }
      for child in v.subviews {
        if let f = findField(child) { return f }
      }
      return nil
    }
    // SearchInput asks for focus on the next main-queue turn after mounting.
    // Wait for AppKit's editor without taking focus on the field's behalf.
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while findField(view)?.currentEditor() == nil && .now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    let field = try #require(findField(view))
    let editor = try #require(field.currentEditor() as? NSTextView)
    #expect(window.firstResponder === editor)
    if let path = ProcessInfo.processInfo.environment["SAURUS_ACTIVITY_POPUP"] {
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    editor.insertText("Saurus", replacementRange: NSRange(location: 0, length: 0))
    try await Task.sleep(for: .milliseconds(50))
    #expect(ws.activityPopup?.query == "Saurus")
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let mouse = try #require(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: 12, y: 80), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      NSApp.sendEvent(mouse)
      try await Task.sleep(for: .milliseconds(35))
    }
    #expect(ws.activityPopup == nil)
    #expect(ws.block?.id == original)
    #expect(!ws.sidebar)
  }
}

@Test @MainActor func blockedTabMotionHonorsActivitySettings() throws {
  let ws = activityFixture()
  let h = ws.local
  let tab = try #require(h.tab)
  let blocked = try #require(ws.trailingActivity(h, tab))
  #expect(blocked.state == "blocked")
  #expect(ws.animatedAttention(blocked, reduceMotion: false))
  #expect(!ws.animatedAttention(blocked, reduceMotion: true))
  #expect(!ws.animatedAttention(tab.blocks.first { $0.state == "working" }, reduceMotion: false))
  let setting = Preference.animateBlocked
  #expect(setting.matchesSearch("bounce icon"))
  #expect(setting.matchesSearch("scroll message"))
  #expect(settingsPreferences.contains { $0.id == setting.id })
  #expect(!Workspace.offeredActions.contains { $0.text("name") == setting.action })
  for key in [setting.id, "interface.animation.style"] {
    ws.prefs[key] = key == setting.id ? "false" : "off"
    #expect(!ws.animatedAttention(blocked, reduceMotion: false))
    #expect(ws.trailingActivity(h, tab)?.id == blocked.id)
    ws.prefs[key] = nil
  }
  ws.prefs["status.blocked.tabs"] = "false"
  #expect(!ws.animatedAttention(blocked, reduceMotion: false))
  #expect(ws.trailingActivity(h, tab)?.state == "working")
  ws.prefs["notifications.activity.tab_activity"] = "false"
  #expect(ws.trailingActivity(h, tab) == nil)
}

@Test @MainActor func activityMessageLayout() throws {
  let ws = activityFixture()
  ws.dayTheme = "Buttercream Diner"
  ws.nightTheme = "Charcoal Atelier"
  ws.prefs[SidebarGrid.key] = "13"
  let reports = [
    ("claude", "blocked", "Allow access to files in this folder?"),
    ("codex", "error", "Tests failed"),
    ("pi", "working", "Checking dependencies for the next release"),
    ("codex", "done", "All checks passed"),
  ]
  let rows: [Object] = reports.map { app, state, message in
    var block: Object = [
      "block_id": "pane-" + state, "window_id": state, "session_id": "work",
      "program": app, "state": state, "message": message,
    ]
    if state == "working" { block["progress"] = 53 }
    return ["window_id": state, "focused_block_id": "pane-" + state,
            "layers": [["layer_id": "layer-" + state, "blocks": [block]]]]
  }
  ws.local.sessions = [Session([
    "session_id": "work", "label": "Studio", "active_window_id": "working", "windows": rows,
  ])]
  let tabs = ws.local.sessions[0].tabs
  ws.unreadPanes[PaneAddress(host: ws.local.id, block: "pane-done")] = .program("done")
  let listing = ProgramActivity(ws, query: "")
  #expect(listing.items.first(where: { $0.state == "done" })?.unread == true)
  #expect(listing.sections.map(\.title) == ["Blocked", "Failed", "Done", "Working"])
  #expect(listing.items.allSatisfy { $0.sessionName == "Studio" })
  #expect(ws.animatedAttention(listing.items[1].pane, reduceMotion: false))
  for dark in [false, true] {
    ws.dark = dark
    let content = VStack(alignment: .leading, spacing: 3) {
      ForEach(tabs, id: \.id) { tab in
        TabRow(ws: ws, h: ws.local, tab: tab).appearance
      }
      Divider().padding(.vertical, 4)
      ForEach(listing.items) { item in ActivityRow(ws: ws, item: item) {}.contents }
    }.frame(width: 166).padding(8).background(ws.tabStrip)
      .environment(\.colorScheme, dark ? .dark : .light)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width == 364)
    if let output = ProcessInfo.processInfo.environment["SAURUS_ACTIVITY_PROOF"] {
      let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: output + (dark ? "-dark.png" : "-light.png")))
    }
  }
}

@Test @MainActor func tabMutePersistsPerHostAndKeepsTheIndicator() throws {
  _ = NSApplication.shared
  let suite = "saurus.test.mute." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let profile = HostPreferences(defaults)
  let ws = Workspace(hostPreferences: profile)
  ws.hostFilter = .all
  ws.prefs = [:]
  let remote = Host("other", "Lab", "/tmp/lab.sock")
  let local = ws.local
  ws.hosts = [local, remote]
  for h in ws.hosts {
    h.connected = true
    h.sessions = [activitySession()]
  }
  var tones = [String]()
  ws.playActivitySound = { name, _ in tones.append(name) }
  ws.muteTabs(["main", "unknown"], on: remote, muted: true)
  #expect(!ws.isMuted("main", on: local))
  #expect(ws.isMuted("main", on: remote))
  #expect(profile.mutedTabs == ["other": ["main"]])
  let other = Workspace(hostPreferences: HostPreferences(defaults))
  #expect(other.isMuted("main", on: remote))
  let old = remote.sessions
  remote.sessions = [activitySession(["", "done", "blocked", "idle"])]
  ws.activityChanges(old, remote)
  let tab = try #require(remote.tab)
  #expect(tones.isEmpty && ws.attentionCount(forDock: true) == 0)
  #expect(ws.tabIndicator(remote, tab) == .program("done"))
  #expect(ws.trailingActivity(remote, tab) == nil)
  let previous = local.sessions
  local.sessions = remote.sessions
  ws.activityChanges(previous, local)
  #expect(tones == ["success"] && ws.attentionCount(forDock: true) == 1)
  ws.select(remote, tab, block: "build")
  #expect(ws.tabIndicator(remote, tab) == .program("blocked"))
  #expect(!ws.tabUnread(remote, tab))
  ws.muteTabs(["main"], on: remote, muted: false)
  #expect(profile.mutedTabs.isEmpty && ws.trailingActivity(remote, tab)?.state == "blocked")
  ws.perform("client.tab.mute", ["window_id": "main", "muted": true])
  #expect(profile.mutedTabs == ["other": ["main"]])
  let beforeClose = remote.sessions
  remote.sessions.removeAll()
  ws.activityChanges(beforeClose, remote)
  #expect(profile.mutedTabs.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_MUTE_LAB"] != nil))
@MainActor func desktopMuteWindows() async throws {
  _ = NSApplication.shared
  let helper = try #require(ProcessInfo.processInfo.environment["SAURUS_TEST_HELPER"])
  let suite = "saurus.test.windows." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var tones = [String]()
  func open() -> Workspace {
    let ws = Workspace(hostPreferences: HostPreferences(defaults), helperURL: URL(fileURLWithPath: helper))
    ws.prefs = [:]
    ws.playActivitySound = { tone, _ in tones.append(tone) }
    ws.start()
    AppPresence.shared.register(ws)
    return ws
  }
  func wait(_ windows: [Workspace], _ state: String) async throws {
    for _ in 0..<240 {
      if windows.allSatisfy({ $0.local.connected && $0.block?.state == state }) { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "waiting for \(state) in \(windows.map { $0.local.status })", code: 1)
  }
  let first = open()
  let second = open()
  defer { first.stop(); second.stop() }
  try await wait([first, second], "working")
  let tab = try #require(first.tab)
  first.perform("client.tab.mute", ["window_id": tab.id, "muted": true])
  #expect(second.muted == [tab.id])
  first.local.terminal("write", ["data": "finish\r"])
  try await wait([first, second], "done")
  #expect(tones.isEmpty)
  for ws in [first, second] {
    let completed = try #require(ws.tab)
    #expect(ws.tabIndicator(ws.local, completed) == .program("done"))
    #expect(ws.attentionCount(forDock: true) == 0)
  }
  let third = open()
  defer { third.stop() }
  try await wait([third], "done")
  #expect(third.muted == [tab.id])
  third.perform("client.tab.mute", ["window_id": tab.id, "muted": false])
  #expect(first.muted.isEmpty && second.muted.isEmpty && tones.isEmpty)
  first.local.terminal("write", ["data": "again\r"])
  try await wait([first, second, third], "working")
  first.local.terminal("write", ["data": "finish\r"])
  try await wait([first, second, third], "done")
  #expect(tones == ["success"])

  // Deliver the same clean auto-exit to the sound presenter last. Each
  // window must see that this exit was muted, regardless of arrival order.
  let windows = [first, second, third]
  first.muteTabs([tab.id], muted: true)
  first.local.terminal("write", ["data": "again\r"])
  try await wait(windows, "working")
  let presenter = try #require(windows.first {
    AppPresence.shared.presentsActivity($0, for: $0.local.id)
  })
  for ws in windows.filter({ $0 !== presenter }) + [presenter] {
    let old = ws.local.sessions
    let exited = try #require(ws.block?.id)
    ws.local.sessions = []
    ws.activityChanges(old, ws.local, successfulExits: [exited])
  }
  #expect(tones == ["success"])
  #expect(windows.allSatisfy { $0.muted.isEmpty })
  #expect(first.hostPreferences.mutedTabs.isEmpty)
}
