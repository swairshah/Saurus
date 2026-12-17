import AppKit
import SwiftUI
import Testing

@testable import Saurus

// Keep the test app in the background while switching the receiving
// window between active and inactive keyboard contexts.
@MainActor private final class ListActionWindow: NSWindow {
  var active = true
  override var isKeyWindow: Bool { active }
}

@Test @MainActor func remoteControlIsOptIn() {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = [:]
  let key = "general.client.remote_control"
  #expect(!ws.enabled(key))
  let local = ws.local
  let remote = Host("remote", "Lab", "unix:///tmp/unused")
  func request(_ requester: String, from host: Saurus.Host) {
    ws.performRequest([
      "action": "client.list.next", "call_id": "step", "origin": "key",
      "requester": ["client_id": requester],
    ], host)
  }
  let window = ListActionWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless,
    backing: .buffered, defer: false)
  ws.window = window
  ws.openCommands()
  let start = ws.paletteStep
  request("", from: local)
  local.rememberConnection(["client_id": "this-window"])
  request("other-client", from: local)
  request("this-window", from: remote)
  #expect(ws.paletteStep == start)
  request("this-window", from: local)
  #expect(ws.paletteStep == start + 1)
  #expect(ws.controlNotice == nil)
  ws.prefs[key] = "true"
  request("other-client", from: remote)
  #expect(ws.controlNotice == nil)
  request("other-client", from: local)
  #expect(ws.paletteStep == start + 2)
  #expect(ws.controlNotice == "Another client: Highlight Next List Row")
  ws.prefs[key] = "false"
  local.rememberConnection(["client_id": "after-reconnect"])
  request("this-window", from: local)
  request("other-client", from: local)
  #expect(ws.paletteStep == start + 2)
  request("after-reconnect", from: local)
  #expect(ws.paletteStep == start + 3)
  window.active = false
  request("after-reconnect", from: local)
  #expect(ws.paletteStep == start + 3)
}

@Test @MainActor func remoteControlNoticesFollowSuccessfulReplies() async throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = ["general.client.remote_control": "true"]
  let window = ListActionWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless,
    backing: .buffered, defer: false)
  ws.window = window
  ws.local.rememberConnection(["client_id": "this-window"])
  ws.openCommands()
  defer { ws.stop() }
  func request(_ info: Object, action: String = "client.list.next") {
    ws.performRequest([
      "action": action, "call_id": UUID().uuidString, "origin": "cli",
      "requester": ["client_id": "other-window", "info": info],
    ], ws.local)
  }
  request(["name": "saurus"], action: "unknown")
  #expect(ws.controlNotice == nil)
  window.active = false
  request(["name": "saurus"])
  #expect(ws.controlNotice == nil)
  window.active = true
  request(["name": "saurus"])
  #expect(ws.controlNotice == "saurus: Highlight Next List Row")
  ws.show("Sign in", copyLink: URL(string: "https://example.com"))
  request(["name": "Saurus", "label": "Runner\nOne"])
  #expect(ws.controlNotice == "Runner One: Highlight Next List Row")
  #expect(ws.notice == "Sign in" && ws.noticeLink != nil)
  // Wait for the dismissal to run on the shared main actor. Other window
  // tests may keep it busy when both this test and the timer become ready.
  for _ in 0..<200 {
    if ws.controlNotice == nil { break }
    try await Task.sleep(for: .milliseconds(25))
  }
  #expect(ws.controlNotice == nil)
}

@Test @MainActor func contextualActionsAreDistinct() throws {
  let names = Workspace.offeredActions.map { $0.text("name") }
  #expect(Set(names).count == names.count)
  if let path = ProcessInfo.processInfo.environment["SAURUS_ACTIONS_REPORT"] {
    let data = try JSONSerialization.data(
      withJSONObject: Workspace.offeredActions, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
  }
  for name in [
    "client.close", "client.tab.goto", "pane.focus", "pane.copy_mode.move",
    "client.setting.interface.undo_close.time_limit",
    "client.setting.interface.floating_windows.minimized",
    "client.setting.interface.advanced_customization.enabled",
    "client.setting.terminal.selection.corners", "client.setting.terminal.advanced_fonts.smoothing",
  ] {
    #expect(names.contains(name))
  }
  #expect(!ClientActions.accepts("pane.focus", ["direction": "auto"]))
  #expect(ClientActions.accepts("pane.split", ["direction": "auto"]))
  #expect(!ClientActions.accepts("pane.resize", ["direction": "left", "amount": 0]))
  #expect(!ClientActions.accepts("pane.send_key", [:]))
  #expect(ClientActions.accepts("pane.copy_mode.move", ["to": "big_word_end"]))
  #expect(!ClientActions.accepts("pane.copy_mode.count", ["digit": 10]))
  #expect(ClientActions.accepts("pane.copy_mode.count", ["digit": 0]))
  #expect(!ClientActions.accepts("client.tab.goto", ["index": true]))
  #expect(!ClientActions.accepts("client.tab.goto", ["index": 1.2]))
}

@Test func tabsScrollingAndTypography() {
  for (raw, expected) in [
    ("-5px", "-5px"), ("2.0 PX", "2px"), ("+20", "20px"), ("4", "4px"),
    (" 1.25% ", "1.25%"), ("-50%", "-50%"), ("100%", "100%"), ("2e1%", "20%"),
  ] {
    #expect(TerminalSpacing(action: raw)?.label == expected)
    #expect(ClientActions.accepts(TerminalSpacing.setting.action, ["value": raw]))
  }
  for raw in ["badpx", "2.5px", "-5.5", "3 %", "21", "100.01%", "-50.01%", "NaN%", "inf", ""] {
    #expect(!ClientActions.accepts(TerminalSpacing.setting.action, ["value": raw]))
  }
  #expect(ClientActions.tabIndex(-1, count: 12) == 11)
  #expect(ClientActions.tabIndex(9, count: 12) == 8)
  #expect(ClientActions.tabIndex(-1, count: 0) == nil)
  #expect(ClientActions.tabIndex(0, count: 1) == nil)
  #expect(ClientActions.tabIndex(10, count: 8) == nil)
  #expect(ClientActions.pageLines(-0.5, rows: 40) == -20)
  #expect(ClientActions.pageLines(1.25, rows: 20) == 25)
  #expect(ClientActions.pageLines(.infinity, rows: 40) == 0)
  #expect(ClientActions.fontSize(12, ["decrease": 2]) == 11)
  #expect(ClientActions.fontSize(12, ["increase": 4]) == 14)
  #expect(ClientActions.fontSize(13.75, ["increase": -1]) == 13.25)
  #expect(ClientActions.fontSize(24, ["reset": true]) == 12)
  #expect(ClientActions.fontSize(12, ["value": 999]) == 64)
  #expect(ClientActions.fontSize(12, ["value": 1]) == 8)
  #expect(ClientActions.fontSize(12, ["increase": "three"]) == nil)
  #expect(ClientActions.fontSize(12, ["value": false]) == nil)
}

@Test func keyEventKeepsPhysicalAndLogicalIdentity() {
  let y = ForwardedKey.payload(
    code: 16, flags: [.control, .shift], text: "", base: "x", repeats: false)
  #expect(y.text("key") == "key_y")
  #expect(y["unshifted_codepoint"] as? Int == 120)
  #expect(y.text("mods") == "shift+ctrl")
  let typed = ForwardedKey.payload(code: 6, flags: [.shift], text: "Z", base: "z", repeats: true)
  #expect(typed.text("action") == "repeat")
  #expect(typed.text("text") == "Z")
  #expect(typed.text("consumed_mods") == "shift")
  let cmd = ForwardedKey.payload(code: 44, flags: [.command], text: "/", base: "/", repeats: false)
  #expect(cmd.text("key") == "slash")
  #expect(cmd.text("text").isEmpty)
  #expect(cmd.text("mods") == "super")
  let arrow = ForwardedKey.payload(
    code: 123, flags: [], text: "\u{F702}", base: "\u{F702}", repeats: false)
  #expect(arrow.text("key") == "arrow_left")
  #expect(arrow["unshifted_codepoint"] as? Int == 0)
}

@Test func optionKeyFollowsLayoutAndPhysicalSide() {
  let left = NSEvent.ModifierFlags.option.union(.init(rawValue: UInt(NX_DEVICELALTKEYMASK)))
  let right = NSEvent.ModifierFlags.option.union(.init(rawValue: UInt(NX_DEVICERALTKEYMASK)))
  let cases: [(TerminalOptionKey, String?, Bool, Bool)] = [
    (.alt, "true", true, true), (.compose, "false", false, false),
    (.left, "left", true, false), (.right, "right", false, true),
  ]
  for (setting, value, sendsLeft, sendsRight) in cases {
    #expect(setting.ghosttyValue == value)
    #expect(setting.sendsAlt(left, layout: nil) == sendsLeft)
    #expect(setting.sendsAlt(right.union(.shift), layout: nil) == sendsRight)
    #expect(setting.sendsAlt(.option, layout: nil) == sendsLeft)
    #expect(!setting.sendsAlt(.shift, layout: nil))
  }
  let auto = TerminalOptionKey.automatic
  #expect(auto.ghosttyValue == nil)
  #expect(auto.sendsAlt(left, layout: "com.apple.keylayout.US"))
  #expect(auto.sendsAlt(right, layout: "com.apple.keylayout.USInternational"))
  #expect(!auto.sendsAlt(.option, layout: "com.apple.keylayout.German"))
  #expect(!auto.sendsAlt(.option, layout: nil))
}

@Test @MainActor func optionKeyKeepsTheChordWhenTranslatingText() throws {
  let key = try activityKey("⁄", 18, [.option, .shift])
  let alt = ForwardedKey.payload(key, optionAsAlt: true)
  let composed = ForwardedKey.payload(key, optionAsAlt: false)
  #expect(alt.text("key") == "digit_1")
  #expect(alt.text("mods") == "shift+alt")
  #expect(alt.text("text") == key.characters(byApplyingModifiers: .shift))
  #expect(alt.text("consumed_mods") == "shift")
  #expect(composed.text("text") == "⁄")
  #expect(composed.text("consumed_mods") == "shift+alt")
  let ctrl = try activityKey("∫", 11, [.option, .control])
  #expect(ForwardedKey.payload(ctrl, optionAsAlt: true).text("text").isEmpty)
  let same = ForwardedKey.payload(code: 6, flags: .option, text: "z", base: "z", repeats: false)
  #expect(same.text("consumed_mods") == "alt")
}

@Test func goToAnythingFindsReportingProcesses() {
  var selected = false
  let rows = Palette.programs(
    [
      [
        "id": "build/test", "effective_app": "make", "state": "working", "msg": "Suites",
        "progress": 65,
      ],
      ["id": "build", "app": "make", "state": "working", "title": "Compile"],
      ["id": "lint", "state": "blocked", "kind": "question", "msg": "Choose style"],
    ], block: "block:1", session: "project", host: "lab"
  ) { selected = true }
  #expect(rows.map(\.title) == ["Compile", "make", "lint"])
  #expect(rows[1].detail == "Working 65% · project")
  let palette = Palette(title: "Go to Anything", choices: rows)
  #expect(palette.visibleChoices("suites lab").count == 1)
  #expect(palette.visibleChoices("make").count == 2)
  #expect(palette.visibleChoices("question style").first?.id == rows.last?.id)
  rows[2].run()
  #expect(selected)
}

@Test @MainActor func typedClientActions() throws {
  let catalog = Dictionary(
    uniqueKeysWithValues: Workspace.offeredActions.map { ($0.text("name"), $0) })
  #expect(catalog["client.key.forward"]?.text("category") == "Pane")
  #expect(catalog["client.key.forward"]?["repeats"] as? Bool == true)
  #expect(catalog["client.tab.close"]?["repeats"] == nil)
  #expect(catalog.values.allSatisfy { $0.text("kind") == "client" && !$0.text("category").isEmpty })
  let send = try #require(catalog["pane.send_key"]?.object("args"))
  #expect(send["required"] as? [String] == ["key"])
  #expect(send.object("properties").object("key").text("type") == "string")
  #expect(ClientActions.accepts("pane.send_key", ["key": "7"]))
  #expect(!ClientActions.accepts("pane.send_key", ["key": 7]))
  #expect(!ClientActions.accepts("client.tab.unread", ["unread": 1]))
  #expect(!ClientActions.accepts("client.tab.unread", ["unread": NSNull()]))
  #expect(ClientActions.accepts("client.tab.unread", ["unread": true]))
  #expect(!ClientActions.accepts("pane.focus", ["direction": "left", "wrap": "true"]))
  #expect(!ClientActions.accepts("client.mode.enter", ["name": "mode", "once": 0]))
  #expect(!ClientActions.accepts("client.setting.interface.tabs.count", ["session_id": "test"]))
  #expect(!ClientActions.accepts("client.setting.interface.tabs.count", ["increase": true]))
  #expect(!ClientActions.accepts("client.setting.interface.tabs.count", ["decrease": 1.5]))
  #expect(ClientActions.accepts("client.setting.interface.tabs.count", ["reset": true]))
  #expect(!ClientActions.accepts("client.setting.terminal.cursor.style", ["value": "invisible"]))
  #expect(ClientActions.accepts("client.setting.terminal.cursor.style", [:]))
  #expect(
    !ClientActions.accepts(
      "client.setting.notifications.activity.status_done", ["sound_name": "missing"]))
  #expect(!ClientActions.accepts("client.theme.import", [:]))
  #expect(!ClientActions.accepts("client.appearance.switch_mode", ["mode": "unknown"]))
  #expect(
    !ClientActions.accepts("session.select", ["session_id": "session:test", "window_id": false]))
}

// scripts/check_mac_actions.py drives this workspace from both CLIs. Keep
// AppKit on its main actor and wait for the external caller without a window.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_ACTION_LAB"] != nil))
@MainActor func desktopClientActions() async throws {
  let env = ProcessInfo.processInfo.environment
  let home = URL(fileURLWithPath: try #require(env["SAURUS_ACTION_LAB"]))
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let suite = "saurus.actions.lab." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  _ = NSApplication.shared
  let ws = Workspace(hostPreferences: HostPreferences(defaults), helperURL: helper)
  ws.local.address = env["SAURUS_ACTION_ENDPOINT"] ?? ""
  ws.prefs = ["general.client.label": "ActionFixture", "general.client.remote_control": "true"]
  ws.start()
  defer { ws.stop() }
  var ready = false
  for _ in 0..<1400 {
    if !ready && ws.local.connected && ws.block != nil {
      ready = true
      try Data().write(to: home.appendingPathComponent("ready"))
    }
    if FileManager.default.fileExists(atPath: home.appendingPathComponent("finish").path) {
      #expect(ready)
      return
    }
    try await Task.sleep(for: .milliseconds(25))
  }
  Issue.record("Timed out waiting for the action fixture \(ws.local.status) \(ws.notice)")
}

@Test @MainActor func actionDiscoveryUsesTheSameSearchTermsAcrossViews() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  let catalog = Workspace.offeredActions
  let names = catalog.map { $0.text("name") }
  #expect(names == ActionSearch.entries.map(\.name))
  #expect(catalog.allSatisfy { !$0.text("keywords").isEmpty })
  let palette = Palette(title: "Commands", choices: ws.choices())
  let rows = ws.shortcutChoices()
  for (query, id) in [
    ("quake", "client.quick_terminal.toggle"),
    ("tunnel localhost", "client.host.forward_port"),
    ("restore split", "session.undo_close"),
    ("NEOVIM header", "client.setting.interface.pane_padding.program_background"),
    ("wide gamut", "client.setting.terminal.colors.display_p3"),
    ("two finger", "client.setting.interface.window.sidebar_swipe"),
    ("Fira Code", "client.setting.terminal.advanced_fonts.ligatures"),
  ] {
    let match = try #require(palette.visibleChoices(query).first(where: { $0.id == id }))
    let action = try #require(catalog.first { $0.text("name") == id })
    #expect(action.text("title") == match.title)
    let shortcut = try #require(rows.first { $0.id == id })
    #expect(ws.shortcuts.matchingKey(ShortcutFilter(query), for: shortcut) != nil)
    if let setting = preferences.first(where: { $0.action == id }) {
      #expect(setting.matchesSearch(query))
    }
  }
  #expect(palette.visibleChoices("undo close").first?.id == "session.undo_close")
  #expect(palette.visibleChoices("reopen closed pane").first?.id == "session.undo_close")
  #expect(palette.visibleChoices("new session").first?.id == "session.new")
  let reassigned = ShortcutBindings(config: [:], overrides: ["session.new": "cmd+alt+y"])
  let item = Choice(id: "session.new", title: "New Session", keywords: "cmd+n", run: {})
  #expect(reassigned.matchingKey(ShortcutFilter("cmd+n"), for: item) == nil)
  #expect(reassigned.matchingKey(ShortcutFilter("cmd+alt+y"), for: item) == "alt+cmd+y")
}

@Test func clientArgumentHelpRespectsActionContext() {
  func help(_ action: String, _ key: String) -> String {
    ClientActions.descriptor(action, action).object("args").object("properties").object(key)
      .text("description")
  }
  #expect(help("pane.copy_mode.select", "mode").isEmpty)
  #expect(help("client.appearance.switch_mode", "mode").contains("dark"))
  #expect(help("client.tab.goto", "index").contains("-1"))
  #expect(help("pane.focus", "wrap").contains("edge"))
  #expect(help("client.scroll.pages", "count").contains("half a page"))
  #expect(help("client.scroll.lines", "count").contains("rows"))
  #expect(help("client.setting.interface.tabs.count", "value").contains("numeric"))
  #expect(help("client.setting.interface.appearance.scheme", "value").contains("option"))
}

@Test @MainActor func contextualCommandsTrackTheCurrentWindow() throws {
  let ws = activityFixture()
  let local = ws.local
  local.sessions = [pickerSession("work"), pickerSession("Quick Terminal")]
  ws.refresh()
  let disabled = [
    "session.next", "session.previous", "session.collapse_others",
    "client.tab.next", "client.tab.previous", "client.tab.move_to_next_session",
    "client.tab.close_others", "client.tab.move.backward", "client.tab.move.forward",
    "client.navigate.forward", "client.list.next", "client.mode.exit", "client.find.next",
  ]
  for action in disabled {
    #expect(!ws.commandAvailable(action))
  }
  #expect(ws.commandAvailable("client.tab.goto", args: ["index": -1]))
  #expect(!ws.commandAvailable("client.tab.goto", args: ["index": 2]))
  ws.openCommands()
  let commands = try #require(ws.palette).choices.map(\.id)
  #expect(Set(commands).isDisjoint(with: disabled))
  #expect(!ws.commandAvailable("client.list.next"))
  ws.dismiss()
  local.sessions.append(pickerSession("build", count: 2))
  ws.refresh()
  #expect(ws.commandAvailable("session.next"))
  #expect(ws.commandAvailable("client.tab.goto", args: ["index": 3]))
  #expect(ws.commandAvailable("client.tab.previous"))
  #expect(!ws.commandAvailable("client.tab.move.forward"))
  ws.perform("session.next")
  #expect(local.session?.id == "build")
  #expect(ws.commandAvailable("client.tab.move.forward"))
  #expect(ws.commandAvailable("client.tab.move.backward"))
  let selection = try #require(TabSelection(local, through: "build-1"))
  ws.tabSelection = selection
  #expect(!ws.commandAvailable("client.tab.move.backward"))
  #expect(!ws.commandAvailable("client.tab.close_others"))
  #expect(ws.commandAvailable("client.tab.move.backward", args: [:]))
  ws.perform("session.previous")
  #expect(local.session?.id == "work")
}

@Test @MainActor func contextualKeyboardActionsRequireTheirOriginalContext() {
  let ws = activityFixture()
  ws.local.config = [
    "modes": ["empty": ["exclusive": true]],
    "key_steps": [["op": "bind", "mode": "tools", "keys": ["j"], "action": "client.sidebar.toggle"]],
  ]
  #expect(!ws.commandAvailable("client.key.forward"))
  #expect(!ws.commandAvailable("client.key_hints.show"))
  ws.perform("client.key_hints.show")
  #expect(ws.palette == nil)
  for mode in ["", "missing", "Empty", "tools", "tools", "empty", "tools"] {
    ws.perform("client.mode.enter", ["name": mode])
  }
  #expect(ws.modes.map(\.0) == ["tools", "empty", "tools"])
  #expect(ws.commandAvailable("client.mode.exit_all"))
  ws.perform("client.mode.exit_all")
  #expect(!ws.commandAvailable("client.mode.exit_all"))
  ws.perform("client.mode.enter", ["name": "copy"])
  #expect(ws.commandAvailable("client.mode.exit"))
  #expect(ws.copyBuffer == nil)
}

@Test @MainActor func queuedCommandsStayOnTheirOriginatingWindow() {
  let ws = activityFixture()
  let local = ws.local
  local.sessions = [pickerSession("work", count: 3)]
  let elsewhere = Host("other", "Remote", "")
  elsewhere.supportsActionReplies = true
  let reply: Object = ["client_actions": [["action": "client.tab.next"]]]
  ws.handleActionReply(reply, from: elsewhere)
  #expect(ws.tab?.id == "work-0")
  // A legacy subscription already sent the command as a separate message.
  ws.handleActionReply(reply, from: local)
  #expect(ws.tab?.id == "work-0")
  local.supportsActionReplies = true
  ws.handleActionReply(reply, from: local)
  #expect(ws.tab?.id == "work-1")
  // An unrecognized queue item must not invoke a Lua action recursively.
  ws.handleActionReply(["client_actions": [
    ["action": "queue_itself"], ["action": "client.tab.next"],
  ]], from: local)
  #expect(ws.tab?.id == "work-1" && ws.notice.contains("queue_itself"))
  // The command has valid arguments, but this fixture has no live PTY.
  ws.handleActionReply(["client_actions": [
    ["action": "pane.send_key", "args": ["key": "a"]], ["action": "client.tab.next"],
  ] as [Object]], from: local)
  #expect(ws.tab?.id == "work-1" && ws.notice.contains("pane.send_key"))
}

@Test @MainActor func queuedCommandsWaitForSessionSelection() async {
  let ws = activityFixture()
  ws.local.supportsActionReplies = true
  let commands: [Object] = [
    ["action": "session.select", "args": ["session_id": "late"]],
    ["action": "client.pane_header.reveal"],
  ]
  let reply: Object = ["client_actions": commands]
  ws.handleActionReply(reply, from: ws.local)
  #expect(ws.sessionAction != nil && !ws.revealHeaders)
  ws.local.sessions.append(pickerSession("late"))
  #expect(ws.resolveSessionAction())
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  #expect(ws.revealHeaders && ws.local.active == "late")

  ws.revealHeaders = false
  ws.handleActionReply(reply, from: ws.local)
  ws.select(ws.local, ws.local.sessions[0].tabs[0])
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  #expect(!ws.revealHeaders && ws.local.active == "work")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_QUEUE_LAB"] != nil))
@MainActor func desktopLuaActionQueue() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let dir = URL(fileURLWithPath: try #require(env["SAURUS_QUEUE_LAB"]))
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let suite = "saurus.queue.lab." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let profile = HostPreferences(defaults)
  let remote = env["SAURUS_QUEUE_REMOTE"]
  if let remote {
    profile.macHosts = [["id": "project", "label": "Project", "endpoints": [remote]]]
  }
  let ws = Workspace(hostPreferences: profile, helperURL: helper)
  ws.local.address = try #require(env["SAURUS_QUEUE_ADDRESS"])
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.prefs = ["general.client.remote_control": "false"]
  let window = NSWindow(
    contentRect: CGRect(x: -8000, y: -8000, width: 960, height: 560),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = NSHostingView(rootView: RemoteTabsView(ws: ws).frame(width: 960, height: 560))
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  ws.start()
  defer { ws.stop() }
  func recorded() -> [String] {
    ["first", "second", "third"].map {
      (try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)) ?? ""
    }
  }
  func waitFor(_ ready: () -> Bool) async throws {
    for _ in 0..<300 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    let state = ws.hosts.map { "\($0.label) \($0.status) \($0.configError) \($0.session?.tabs.count ?? 0)" }
    throw NSError(domain: "\(state) \(ws.notice) \(ws.palette?.title ?? "") \(recorded())", code: 1)
  }
  try await waitFor {
    ws.local.connected && ws.hosts.contains { $0.connected && $0.session?.tabs.count == 3 }
      && recorded() == ["", "", ""]
  }
  let h = try #require(ws.hosts.first { $0.session?.tabs.count == 3 })
  let tabs = try #require(h.session?.tabs)
  ws.select(h, tabs[0])
  try await waitFor {
    h.pendingTabFocus == nil && h.terminalLaunch == nil && ws.surface?.attachedPlatformView?.window === window
  }
  func choose(_ id: String?) async throws {
    try await waitFor { ws.palette?.title == "Choose a tab" }
    let palette = try #require(ws.palette)
    #expect(palette.promptHostID == ws.local.id && palette.choices.first?.id == tabs[1].id)
    guard let id else { ws.dismiss(); return }
    let row = try #require(palette.choices.first { $0.id == id })
    ws.dismiss(cancel: false)
    row.run()
  }
  try #require(ws.shortcuts.shortcuts["queue_demo"] == "cmd+p>e")
  if remote != nil {
    let item = try #require(ws.choices().first { $0.id == "queue_demo" })
    item.run()
    try await choose(nil)
    item.run()
    try await choose("fail")
    try await waitFor { ws.notice.contains("Discard this queue") }
    #expect(h.tab?.id == tabs[0].id && recorded() == ["", "", ""])
    ws.notice = ""
  }
  for (letter, code, flags) in [("p", UInt16(35), NSEvent.ModifierFlags.command), ("e", 14, [])] {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: 0, context: nil, characters: letter, charactersIgnoringModifiers: letter,
      isARepeat: false, keyCode: code))
    try #require(ws.handle(event))
  }
  let final = remote == nil ? tabs[2] : tabs[0]
  if remote != nil { try await choose(tabs[1].id) }
  try await waitFor { recorded() == ["", "b", "c"] && h.tab?.id == final.id && h.terminalLaunch == nil }
  async let result: Void = MacAutomation(ws: ws).perform(MacAutomation.ID(value: "queue_demo"))
  if remote != nil { try await choose(tabs[1].id) }
  try await result
  try await waitFor { recorded() == ["", "bb", "cc"] && h.tab?.id == final.id && h.terminalLaunch == nil }
  // A manual selection before SwiftUI has mounted the target cancels both
  // its pending key and the rest of the queue. Never replay them elsewhere.
  ws.select(h, tabs[1])
  let interrupted: [Object] = [
    ["action": "pane.send_key", "args": ["key": "x"]],
    ["action": "client.tab.next"],
    ["action": "pane.send_key", "args": ["key": "y"]],
  ]
  ws.performQueuedActions(interrupted[...])
  #expect(h.terminalLaunch?.events.count == 1 && h.terminalLaunch?.afterDelivery.count == 1)
  ws.select(h, tabs[0])
  try await waitFor { h.terminalLaunch == nil && ws.surface?.attachedPlatformView?.window === window }
  try #require(ws.sendPaneKey(["key": "a"]))
  try await waitFor { recorded() == ["a", "bb", "cc"] && h.tab?.id == tabs[0].id }
  let left = try #require(ws.block?.id)
  try await MacAutomation(ws: ws).perform(MacAutomation.ID(value: "queue_panes"))
  try await waitFor {
    recorded() == ["alaz", "bb", "cc"] && ws.block?.id == left
      && (try? String(contentsOf: dir.appendingPathComponent("right"), encoding: .utf8)) == "rp"
  }
  // A focus change may still arrive after the user has switched tabs.
  // It must never continue the old queue on the newly selected tab.
  let interruptedFocus: [Object] = [
    ["action": "pane.focus.right"], ["action": "pane.send_key", "args": ["key": "x"]],
  ]
  ws.performQueuedActions(interruptedFocus[...])
  try #require(ws.sessionAction?.focus != nil)
  ws.select(h, tabs[1])
  #expect(ws.sessionAction == nil)
  try await waitFor {
    h.session?.tabs.first?.focus != left && h.tab?.id == tabs[1].id && h.terminalLaunch == nil
  }
  #expect(recorded() == ["alaz", "bb", "cc"])
  #expect(ws.host === h && !ws.enabled("general.client.remote_control"))
  #expect(ws.notice.isEmpty)
}
