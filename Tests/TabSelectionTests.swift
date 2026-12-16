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
