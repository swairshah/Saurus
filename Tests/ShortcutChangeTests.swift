import AppKit
import SwiftUI
import Testing

@testable import Saurus

private func actionMap(_ id: String = "rexstack_files", number: Int = 1) -> Object {
  let definitions: [Object] = [
    ["op": "bind", "keys": ["ctrl+e"], "action": id],
    [
      "op": "bind", "keys": ["cmd+p", "e"], "action": id,
      "args": [
        "file": "two \" words", "enabled": true, "index": number,
        "nested": ["order": [2, 3]],
      ] as Object,
    ],
    ["op": "bind", "keys": ["cmd+p", "m"], "action": "rexstack_monitor"],
  ]
  return [
    "actions": [id: ["title": "Files"], "rexstack_monitor": ["title": "Monitor"]],
    "key_steps": definitions,
  ]
}

@Test @MainActor func shortcutEditLuaPrefixAndArguments() throws {
  let ws = Workspace()
  ws.local.config = actionMap()
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  let id = "rexstack_files"
  #expect(ws.shortcuts.keys(for: id) == ["cmd+p>e", "ctrl+e"])
  #expect(ws.changeShortcut(id, from: "cmd+p>e", to: "ctrl+alt+f") == nil)
  #expect(ws.shortcuts.keys(for: id) == ["ctrl+alt+f", "ctrl+e"])
  func resolved(_ key: String, prefix: [String] = []) -> ShortcutBindings.Match {
    ws.shortcuts.resolve(key, physical: "", modes: [], sequence: .init(keys: prefix))
  }
  guard case .prefix = resolved("cmd+p"),
    case .run(let monitor, _) = resolved("m", prefix: ["cmd+p"]),
    case .cancel = resolved("e", prefix: ["cmd+p"]),
    case .run(let files, _) = resolved("ctrl+alt+f")
  else {
    Issue.record("Editing the E key should leave the M shortcut active")
    return
  }
  #expect(monitor.action == "rexstack_monitor")
  #expect(files.action == id && files.args["index"] as? Int == 1)
  let exported = ws.recordedShortcuts.export
  #expect(exported.contains(#"rex.unbind("cmd+p>e", "rexstack_files")"#))
  #expect(exported.contains(#"rex.bind("ctrl+alt+f", "rexstack_files","#))
  #expect(exported.contains(#"["enabled"] = true"#))
  #expect(exported.contains(#"["index"] = 1"#))
  #expect(exported.contains(#"["order"] = { 2, 3 }"#))
  #expect(exported.contains(#""two \034 words""#))
  if let path = ProcessInfo.processInfo.environment["SAURUS_SHORTCUT_EXPORT"] {
    try exported.write(toFile: path, atomically: true, encoding: .utf8)
  }
  ws.local.config = actionMap(number: 2)
  guard case .run(let after, _) = resolved("ctrl+alt+f") else {
    Issue.record("Missing key after reload")
    return
  }
  #expect(after.args["index"] as? Int == 2)
  ws.local.config = actionMap("replacement")
  #expect(ws.shortcuts.applied.isEmpty)
  #expect(ws.recordedShortcuts.export.isEmpty)
  #expect(ws.shortcuts.keys(for: "replacement") == ["cmd+p>e", "ctrl+e"])
  ws.local.config = actionMap()
  #expect(ws.changeShortcut(id, from: "ctrl+alt+f", to: nil) == nil)
  #expect(ws.shortcuts.keys(for: id) == ["ctrl+e"])
  #expect(ws.recordedShortcuts.export == #"rex.unbind("cmd+p>e", "rexstack_files")"#)
  #expect(ws.shortcutEdits.count == 1)
  ws.resetShortcut(id)
  #expect(ws.shortcuts.keys(for: id) == ["cmd+p>e", "ctrl+e"])
}

@Test @MainActor func shortcutAliasRemovalAndScope() throws {
  let ws = Workspace()
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  let split = "pane.split.right"
  #expect(ws.changeShortcut(split, from: "cmd+d", to: nil) == nil)
  #expect(ws.shortcuts.keys(for: split) == ["shift+cmd+right"])
  #expect(ws.shortcuts.overlayAction("cmd+d", physical: "") == nil)
  #expect(ws.recordedShortcuts.problem("cmd+d", for: "client.tab.new") == nil)
  #expect(ws.changeShortcut(split, from: "shift+cmd+right", to: "ctrl+cmd+l") == nil)
  #expect(ws.recordedShortcuts.problem("ctrl+cmd+l", for: "client.tab.new") != nil)
  #expect(MenuSnapshot(ws).shortcut(split)?.key == "l")
  let alias = try #require(ws.shortcutEdits.first)
  ws.resetShortcut(split, only: alias)
  #expect(ws.shortcuts.keys(for: split) == ["ctrl+cmd+l", "cmd+d"])
  #expect(ws.changeShortcut("client.find.previous", from: "shift+cmd+g", to: nil) == nil)
  var menu = MenuSnapshot(ws)
  #expect(menu.shortcut("pane.go_to_directory") != nil)
  menu.searching = true
  #expect(menu.shortcut("client.find.previous") == nil)
  #expect(ws.changeShortcut("copy/left", from: "left", to: "x") == nil)
  #expect(ws.shortcuts.keys(for: "copy/left") == ["x", "h"])
  #expect(ws.recordedShortcuts.export.contains(#"rex.unbind("copy/left", "pane.copy_mode.move")"#))
  #expect(
    ws.recordedShortcuts.export.contains(
      #"rex.bind("copy/x", "pane.copy_mode.move", { ["to"] = "left" })"#))
  ws.resetShortcut("copy/left")
  #expect(ws.shortcuts.keys(for: "copy/left") == ["h", "left"])
  let suite = "Saurus-Edits-" + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(try JSONEncoder().encode(ws.shortcutEdits), forKey: "shortcutEdits")
  #expect(ShortcutEdit.load(defaults) == ws.shortcutEdits)
}
