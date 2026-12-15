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
