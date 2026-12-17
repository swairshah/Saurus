import AppKit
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
  ws.prefs[key] = "true"
  request("other-client", from: local)
  request("other-client", from: remote)
  #expect(ws.paletteStep == start + 2)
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
  #expect(ClientActions.spacing("-2px")?.amount == -2)
  #expect(ClientActions.spacing("3 %")?.unit == "%")
  #expect(ClientActions.spacing("4")?.unit == nil)
  #expect(!ClientActions.accepts(
    "client.setting.terminal.advanced_fonts.character_spacing", ["value": "badpx"]))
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
