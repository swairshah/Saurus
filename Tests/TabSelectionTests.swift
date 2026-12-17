import AppKit
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func tabSelectionScope() throws {
  _ = NSApplication.shared
  let suite = "saurus.test.selection." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let ws = Workspace(hostPreferences: HostPreferences(defaults))
  let h = ws.local
  h.connected = true
  h.sessions = ["a", "b"].map { name in
    let windows: [Object] = (0..<4).map { i in
      let id = name + String(i)
      let block = ["block_id": id, "window_id": id, "session_id": name, "program": "zsh"]
      return ["window_id": id, "label": id, "layers": [["blocks": [block]]]]
    }
    return Session(["session_id": name, "windows": windows])
  }
  let tabs = h.sessions[0].tabs
  ws.select(h, tabs[2])
  ws.extendSelection(h, through: tabs[0])
  let range = try #require(ws.tabSelection)
  #expect(range.ids == ["a0", "a1", "a2"])
  #expect(range.anchor == "a2")
  #expect(ws.rangeIncluding(h, "a3") == nil)
  ws.extendSelection(h, through: tabs[1])
  #expect(ws.tabSelection?.ids == ["a1", "a2"])
  ws.perform("client.tab.mute", ["window_id": "a3"])
  #expect(ws.muted == ["a3"])
  ws.perform("client.tab.mute", fromAPI: true)
  #expect(ws.muted == ["a2", "a3"])
  ws.perform("client.tab.mute")
  #expect(ws.muted == ["a1", "a2", "a3"])
  ws.perform("client.tab.mute")
  #expect(ws.muted == ["a3"])
  ws.extendSelection(h, through: h.sessions[1].tabs[1])
  #expect(ws.tabSelection == nil && h.tab?.id == "b1")
  ws.extendSelection(h, through: h.sessions[1].tabs[3])
  #expect(ws.tabSelection?.ids == ["b1", "b2", "b3"])
  h.sessions[1].tabs.remove(at: 2)
  ws.refresh()
  #expect(ws.tabSelection == nil)
  ws.select(h, tabs[2])
  ws.extendSelection(h, through: tabs[0])
  h.connectionGeneration += 1
  ws.refresh()
  #expect(ws.tabSelection == nil)
  #expect(!range.matches(h))
}

@Test @MainActor func pendingRangeKeepsFreshMetadataAndAcceptsAuthoritativeOrder() throws {
  let ws = activityFixture()
  let h = Host("range", "Lab", "")
  h.connected = true
  h.active = "work"
  h.sessions = [pickerSession("work")]
  h.bridge = Bridge("")
  ws.host = h
  ws.hosts = [h]
  defer { h.detach("Done") }

  func receive(_ revision: Int, _ ids: [String]) {
    let rows = ids.map { ["window_id": $0, "label": "\($0) \(revision)"] }
    let session: Object = [
      "session_id": "work", "revision": revision, "active_window_id": "c", "windows": rows,
    ]
    ws.receive(["type": "state", "state": ["sessions": [session]]], h)
  }
  func reply(_ revision: Int) throws {
    let token = try #require(h.routes.keys.first)
    ws.receive(["type": "response", "id": token, "payload": ["revision": revision]], h)
  }
  func order() -> [String] { h.session?.tabs.map(\.id) ?? [] }

  let original = ["a", "b", "c", "d"], moved = ["b", "c", "a", "d"]
  receive(1, original)
  ws.extendSelection(h, through: h.sessions[0].tabs[1])
  let selection = try #require(ws.tabSelection)
  ws.perform("client.tab.move.backward")
  #expect(order() == moved)
  receive(2, ["b", "a", "c", "d"])
  #expect(order() == moved && h.tab?.label == "c 2" && ws.tabSelection == selection)
  // A rapid second shortcut uses the projected range, before either reply.
  ws.perform("client.tab.move.forward")
  #expect(order() == original && h.routes.count == 4)
  receive(3, moved)
  #expect(order() == original && h.tab?.label == "c 3")
  for revision in [3, 2, 5, 4] { try reply(revision) }
  receive(4, ["c", "a", "b", "d"])
  #expect(order() == original && ws.tabSelection == selection)
  receive(5, original)
  #expect(h.pendingTabOrders.isEmpty && ws.tabSelection == selection)

  // Another window's edit arrived after the last move, before its replies.
  ws.perform("client.tab.move.backward")
  receive(8, ["b", "d", "c", "a"])
  try reply(6)
  try reply(7)
  #expect(order() == ["b", "d", "c", "a"])
  #expect(h.pendingTabOrders.isEmpty && ws.tabSelection == nil)

  #expect(ws.reorderTabs(["c"], in: "work", before: "b", on: h))
  receive(10, ["b", "new", "d", "c", "a"])
  try reply(9)
  #expect(h.pendingTabOrders.isEmpty && order() == ["b", "new", "d", "c", "a"])
  #expect(ws.reorderTabs(["b"], in: "work", before: nil, on: h))
  let token = try #require(h.routes.keys.first)
  ws.receive(["type": "response", "id": token, "error": ["message": "Rejected"]], h)
  #expect(ws.notice == "Rejected" && h.pendingTabOrders.isEmpty)
  #expect(order() == ["b", "new", "d", "c", "a"])
  #expect(ws.reorderTabs(["b"], in: "work", before: nil, on: h))
  h.detach("Disconnected")
  #expect(h.pendingTabOrders.isEmpty && h.routes.isEmpty)
}
