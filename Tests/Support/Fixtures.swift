import AppKit

@testable import Saurus

/// Builders for the layout rows the server sends, in the dictionary form
/// that `Session`, `Tab`, `Layer` and `Block` decode.
///
/// A builder writes a key only when its argument is given, so a fixture
/// built here decodes exactly like the literal it replaces: an omitted
/// label, focus or layer identifier stays absent from the row.
enum Fixture {
  /// A tab row (the server calls it a window) with one layer of panes.
  static func window(
    _ id: String? = nil, label: String? = nil, focus: String? = nil, layer: String? = nil,
    blocks: [Object]
  ) -> Object {
    var row: Object = ["blocks": blocks]
    if let layer { row["layer_id"] = layer }
    var tab: Object = ["layers": [row]]
    if let id { tab["window_id"] = id }
    if let label { tab["label"] = label }
    if let focus { tab["focused_block_id"] = focus }
    return tab
  }

  /// A session decoded from its row. Without `windows` it has no tabs.
  static func session(
    _ id: String, label: String? = nil, active: String? = nil, revision: Int? = nil,
    windows: [Object]? = nil
  ) -> Session {
    var row: Object = ["session_id": id]
    if let label { row["label"] = label }
    if let active { row["active_window_id"] = active }
    if let revision { row["revision"] = revision }
    if let windows { row["windows"] = windows }
    return Session(row)
  }
}

/// A connected local workspace holding `activitySession()`, with saved
/// preferences, shortcut overrides and sounds kept out of the test.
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

/// The "work" session: three panes in the "main" tab and one in "tools",
/// each reporting the matching entry of `states`.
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
  let windows = [
    Fixture.window("main", focus: "shell", layer: "base", blocks: Array(blocks.prefix(3))),
    Fixture.window("tools", focus: "quiet", layer: "extra", blocks: Array(blocks.dropFirst(3))),
  ]
  return Fixture.session("work", label: "Work", windows: windows)
}

/// A session named `name` with `count` single-pane shell tabs.
func pickerSession(_ name: String, count: Int = 1) -> Session {
  let tabs: [Object] = (0..<count).map { i in
    let id = "\(name)-\(i)"
    let pane: Object = [
      "block_id": id + "-pane", "session_id": name, "window_id": id, "program": "zsh",
    ]
    return Fixture.window(id, focus: id + "-pane", layer: id + "-layer", blocks: [pane])
  }
  return Fixture.session(name, label: name, windows: tabs)
}
