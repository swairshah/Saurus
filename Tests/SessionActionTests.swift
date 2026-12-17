import Testing

@testable import Saurus

@MainActor @Test func sessionActionWaitsForRequestedRemoteTab() {
  let ws = activityFixture()
  let remote = Host("remote", "Lab", "")
  remote.connected = true
  ws.hosts.append(remote)
  ws.hostFilter = .only([ws.local.id])
  ws.collapsed = [remote.id, "late"]
  var results = [String]()
  ws.selectSession(["session_id": "late", "window_id": "new"], id: "call", activate: true) {
    results.append($0?.text("code") ?? "ok")
  }
  func snapshot(_ ids: [String]) {
    let windows: [Object] = ids.map { id in
      let block: Object = ["block_id": id + "-pane", "session_id": "late", "window_id": id]
      return ["window_id": id, "focused_block_id": id + "-pane", "layers": [["blocks": [block]]]]
    }
    let row: Object = ["session_id": "late", "label": "Late", "windows": windows]
    ws.receive(["type": "state", "state": ["sessions": [row]]], remote)
  }
  snapshot(["old"])
  #expect(results.isEmpty && ws.host === ws.local)
  snapshot(["old", "new"])
  #expect(ws.host === remote && ws.block?.id == "new-pane")
  #expect(ws.hostFilter.includes(remote) && ws.collapsed.isEmpty)
  snapshot(["old", "new"])
  #expect(results == ["ok"] && ws.sessionAction == nil)
}

@MainActor @Test func sessionActionRetiresLateRequests() throws {
  let ws = activityFixture()
  let target = ["session_id": "late"]
  var results = [String]()
  func request(_ id: String) {
    ws.selectSession(target, id: id, activate: true) { results.append($0?.text("code") ?? "ok") }
  }
  request("expired")
  let expiry: Object = ["type": "saurus.perform_expired", "call_id": "expired"]
  ws.receive(expiry, Host("other", "Other", ""))
  #expect(ws.sessionAction?.id == "expired")
  ws.receive(expiry, ws.local)
  #expect(ws.sessionAction == nil && results.isEmpty)
  request("first")
  ws.receive(expiry, ws.local)
  #expect(ws.sessionAction?.id == "first")
  ws.select(ws.local, try #require(ws.local.tab))
  #expect(results == ["conflict"])
  request("second")
  ws.local.connectionGeneration += 1
  ws.local.sessions.append(pickerSession("late"))
  #expect(!ws.resolveSessionAction() && ws.local.active == "work")
  ws.expireSessionAction()
  #expect(results == ["conflict", "internal"])
  request("third")
  #expect(results == ["conflict", "internal", "ok"] && ws.local.active == "late")
}

@MainActor @Test func sessionActionRequiresALivePaneInTheRequestedTab() {
  let ws = activityFixture()
  ws.local.sessions.append(pickerSession("late", count: 2))
  var results = [String]()
  let args = ["session_id": "late", "window_id": "late-1", "block_id": "late-0-pane"]
  ws.selectSession(args, id: "mismatch", activate: true) { results.append($0?.text("code") ?? "ok") }
  #expect(results.isEmpty && ws.local.active == "work")
  ws.local.closingBlocks.insert("late-0-pane")
  ws.selectSession(["session_id": "late", "block_id": "late-0-pane"], id: "closing", activate: true) {
    results.append($0?.text("code") ?? "ok")
  }
  #expect(results == ["conflict"] && ws.local.active == "work")
  ws.local.closingBlocks.removeAll()
  #expect(ws.resolveSessionAction())
  #expect(results == ["conflict", "ok"] && ws.block?.id == "late-0-pane")
}
