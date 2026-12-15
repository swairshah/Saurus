import AppKit
import SwiftUI
import Testing

@testable import Saurus

@MainActor func activityFixture() -> Workspace {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.hostFilter = .all
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  ws.horizontal = false
  ws.local.connected = true
  ws.local.active = "work"
  ws.local.sessions = [activitySession()]
  ws.refresh()
  return ws
}

func activitySession(_ states: [String] = ["", "working", "blocked", "idle"]) -> Session {
  let ids = ["shell", "build", "review", "quiet"]
  let apps = ["zsh", "Codex", "Claude", "Pi"]
  let blocks: [Object] = states.enumerated().map { i, state in
    [
      "block_id": ids[i], "session_id": "work", "window_id": i < 3 ? "main" : "tools",
      "program": apps[i], "state": state, "message": i == 2 ? "Approve a change" : "",
      "cwd": i == 1 ? "/tmp/Saurus" : "/tmp",
    ]
  }
  let windows: [Object] = [
    ["window_id": "main", "focused_block_id": "shell",
     "layers": [["layer_id": "base", "blocks": Array(blocks.prefix(3))]]],
    ["window_id": "tools", "focused_block_id": "quiet",
     "layers": [["layer_id": "extra", "blocks": Array(blocks.dropFirst(3))]]],
  ]
  return Session(["session_id": "work", "label": "Work", "windows": windows])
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
  ws.muted.insert("main")
  #expect(ws.attentionCount() == 0)
  let old = h.sessions
  h.sessions = []
  ws.activityChanges(old, h)
  #expect(ws.unreadPanes.isEmpty && ws.muted.isEmpty)
}
