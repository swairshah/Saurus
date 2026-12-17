import Testing

@testable import Saurus

@MainActor @Test func sessionActionMatchesPaneFocusToItsRevision() throws {
  let ws = activityFixture()
  let h = ws.local
  h.bridge = Bridge("")
  defer { h.detach("Done") }
  var replies = [String]()
  func start() throws -> String {
    let sent = ws.performClientSelection("pane.focus.right", [:], id: "move") { failure in
      replies.append(failure?.text("code") ?? "ok")
    }
    try #require(sent)
    return try #require(h.routes.keys.first)
  }
  func layout(_ revision: Int) {
    let session: Object = [
      "session_id": "work", "revision": revision, "active_window_id": "main",
      "windows": [["window_id": "main"]],
    ]
    ws.receive(["type": "state", "state": ["sessions": [session]]], h)
  }
  func reply(_ id: String, _ revision: Int) {
    ws.receive(["type": "response", "id": id, "payload": ["revision": revision]], h)
  }
  let first = try start()
  reply(first, 4)
  layout(3)
  #expect(replies.isEmpty)
  layout(5) // The subscription coalesced two changes.
  #expect(replies == ["ok"])
  let second = try start()
  layout(6)
  #expect(replies == ["ok"])
  reply(second, 6)
  reply(try start(), 6) // An edge without wrapping needs no new layout.
  #expect(replies == ["ok", "ok", "ok"])
  let expired = try start()
  ws.receive(["type": "saurus.perform_expired", "call_id": "move"], h)
  reply(expired, 6)
  let failed = try start()
  ws.receive(["type": "response", "id": failed, "error": ["code": "not_found"]], h)
  #expect(replies == ["ok", "ok", "ok", "not_found"] && ws.sessionAction == nil)
}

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

@MainActor @Test func sessionActionCanSelectARetainedSessionWithoutAPane() {
  let ws = activityFixture()
  let host = ws.local
  let empty = Session(["session_id": "empty", "label": "Empty", "revision": 3])
  host.sessions.append(empty)
  ws.collapsed = [host.id, empty.id]
  var results = [String]()
  ws.selectSession(["session_id": "empty"], id: "select", activate: false) {
    results.append($0?.text("code") ?? "ok")
  }
  #expect(results == ["ok"] && ws.sessionAction == nil && ws.collapsed.isEmpty)
  #expect(host.session?.id == "empty" && ws.block == nil)
  let prior = host.sessions
  #expect(!host.reconcileSelection(previous: prior, defaultSession: "work", quick: false))
  #expect(host.session?.id == "empty" && ws.block == nil)
  ws.selectSession(["session_id": "empty", "window_id": "future"], id: "wait", activate: false) {
    results.append($0?.text("code") ?? "ok")
  }
  #expect(results == ["ok"] && ws.sessionAction?.id == "wait")
  ws.cancelSessionAction()
}

@MainActor @Test func closeOnlyFreshlyEmptiedSessionsAfterAnExit() {
  let host = activityFixture().local
  let previous = [pickerSession("work")]
  let empty = Session(["session_id": "work", "label": "Work", "revision": 2])
  host.sessions = [empty]
  #expect(host.newlyEmptySessions(previous: previous).map(\.id) == ["work"])
  #expect(host.newlyEmptySessions(previous: []).isEmpty)
  #expect(host.newlyEmptySessions(previous: [empty]).isEmpty)
  host.connected = false
  #expect(host.newlyEmptySessions(previous: previous).isEmpty)
  host.connected = true
  host.closingBlocks.insert("work-0-pane")
  #expect(host.newlyEmptySessions(previous: previous).isEmpty)
  host.closingBlocks.removeAll()
  var destination = pickerSession("destination")
  destination.tabs += previous[0].tabs
  host.sessions = [empty, destination]
  #expect(host.newlyEmptySessions(previous: previous).isEmpty)
  host.sessions = [Session(["session_id": "work", "label": "Quick Terminal", "revision": 2])]
  #expect(host.newlyEmptySessions(previous: previous).isEmpty)
  host.sessions = [pickerSession("work", count: 0)]
  #expect(host.newlyEmptySessions(previous: previous).isEmpty)
}
