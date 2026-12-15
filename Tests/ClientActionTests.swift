import AppKit
import Testing

@testable import Saurus

@Test @MainActor func contextualActionsAreDistinct() throws {
  let names = Workspace.offeredActions.compactMap { $0["name"] }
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
  #expect(ClientActions.tabIndex(-1, count: 12) == 11)
  #expect(ClientActions.tabIndex(9, count: 12) == 8)
  #expect(ClientActions.tabIndex(-1, count: 0) == nil)
  #expect(ClientActions.tabIndex(0, count: 1) == nil)
  #expect(ClientActions.tabIndex(10, count: 8) == nil)
  #expect(ClientActions.pageLines(-0.5, rows: 40) == -20)
  #expect(ClientActions.pageLines(1.25, rows: 20) == 25)
  #expect(ClientActions.pageLines(.infinity, rows: 40) == 0)
  #expect(ClientActions.fontSize(12, ["decrease": 2]) == 10)
  #expect(ClientActions.fontSize(12, ["increase": 4]) == 16)
  #expect(ClientActions.fontSize(12, ["reset": true]) == 22)
  #expect(ClientActions.fontSize(12, ["value": 999]) == 72)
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
