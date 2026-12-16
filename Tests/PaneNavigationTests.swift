import AppKit
import Testing

@testable import Saurus

@Test func navigationTracksHostsAndSkipsClosedPanes() {
  let a = PaneAddress(host: "local", block: "first")
  let b = PaneAddress(host: "local", block: "second")
  let c = PaneAddress(host: "remote", block: "first")
  let d = PaneAddress(host: "remote", block: "second")
  var trail = PaneNavigation()
  let live: Set<PaneAddress> = [a, c, d]
  #expect(trail.step(forward: false, live: live) == nil)
  for pane in [a, b, c, c, d] { trail.visit(pane) }
  #expect(trail.step(forward: false, live: live) == c)
  trail.visit(c)
  #expect(trail.step(forward: false, live: live) == a)
  #expect(trail.step(forward: false, live: live) == nil)
  #expect(trail.step(forward: true, live: live) == c)
  #expect(trail.step(forward: true, live: live) == d)
  #expect(trail.step(forward: true, live: live) == nil)
  #expect(trail.step(forward: false, live: live) == c)
  trail.visit(a)
  #expect(trail.step(forward: true, live: live) == nil)
  #expect(trail.step(forward: false, live: live) == c)
}

@Test func navigationLimitsVisits() {
  var trail = PaneNavigation()
  let entries = (0...210).map { PaneAddress(host: "local", block: String($0)) }
  let live = Set(entries)
  for pane in entries { trail.visit(pane) }
  for pane in entries.suffix(200).dropLast().reversed() {
    #expect(trail.step(forward: false, live: live) == pane)
  }
  #expect(trail.step(forward: false, live: live) == nil)
}

@Test @MainActor func navigationRecordsActivityAndZoom() throws {
  let ws = activityFixture()
  let h = ws.local
  ws.showActivity(priority: false)
  ws.activityPriority = true
  ws.select(h, try #require(h.tab), block: "review")
  ws.select(h, try #require(h.tab), block: "review", restoringZoom: true)
  let zoom = try #require(ws.paneNavigation.current)
  ws.stepThroughPanes(forward: false)
  #expect(ws.block?.id == "review" && ws.tab?.zoom.isEmpty == true && ws.activity)
  ws.stepThroughPanes(forward: false)
  #expect(ws.block?.id == "shell" && ws.activityPriority)
  ws.stepThroughPanes(forward: false)
  #expect(ws.activity && !ws.activityPriority)
  ws.stepThroughPanes(forward: false)
  #expect(!ws.activity)
  ws.navigate(to: zoom)
  #expect(ws.block?.id == "review" && ws.tab?.zoom == "review")
  #expect(ws.activity && ws.activityPriority && ws.paneNavigation.current == zoom)
  ws.stepThroughPanes(forward: false)
  h.closingBlocks.insert("review")
  ws.stepThroughPanes(forward: false)
  #expect(ws.block?.id == "shell" && ws.activity)
  ws.navigate(to: zoom)
  #expect(ws.block?.id == "shell")
  ws.activity = false
  h.closingBlocks = []
  ws.navigate(to: zoom)
  #expect(ws.block?.id == "shell" && !ws.activity)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_ACTIVITY_LAB"] == "1"))
@MainActor func desktopActivityHistory() async throws {
  let env = ProcessInfo.processInfo.environment
  _ = NSApplication.shared
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  ws.hostFilter = .all
  ws.horizontal = false
  let h = Host("activity", "Lab", try #require(env["SAURUS_ACTIVITY_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<180 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    let state = h.tab?.blocks.map { $0.state + " " + $0.message } ?? []
    throw NSError(domain: "\(label) \(h.status) \(ws.notice) \(state)", code: 1)
  }
  func verifyServer(_ id: String, zoomed: Bool) async throws {
    try await waitFor("focus acknowledged") { h.pendingTabFocus == nil }
    var reply: Object?
    h.call("saurus.state") { reply = $0 }
    try await waitFor("snapshot") { reply != nil }
    let snapshot = try #require(reply)
    let tab = try #require(snapshot.object("state").rows("sessions").first?.rows("windows").first)
    #expect(tab.text("focused_block_id") == id)
    #expect(tab.text("zoomed_block_id") == (zoomed ? id : ""))
  }
  try await waitFor("two reports") {
    h.connected && Set(h.tab?.blocks.map(\.state) ?? []) == ["blocked", "working"]
  }
  let list = ProgramActivity(ws, query: "")
  let review = try #require(list.items.first { $0.state == "blocked" })
  let build = try #require(list.items.first { $0.state == "working" })
  #expect(build.pane.progress == 36 && review.pane.message == "Approve")
  #expect(h.block?.id == build.pane.id)
  ws.toggleActivity()
  ws.visitActivity(review)
  try await verifyServer(review.pane.id, zoomed: false)
  ws.perform("pane.zoom")
  try await waitFor("zoom") { ws.tab?.zoom == review.pane.id }
  ws.perform("client.navigate.back")
  try await verifyServer(review.pane.id, zoomed: false)
  ws.perform("client.navigate.forward")
  try await verifyServer(review.pane.id, zoomed: true)
  ws.perform("client.navigate.back")
  ws.perform("client.navigate.back")
  try await verifyServer(build.pane.id, zoomed: false)
  #expect(ws.activity)
  ws.perform("client.navigate.back")
  #expect(!ws.activity)
  ws.horizontal = true
  ws.sidebar = false
  ws.focusTabFilter()
  ws.filterActivity("Approve")
  ws.submitActivity()
  try await verifyServer(review.pane.id, zoomed: false)
  #expect(!ws.sidebar && ws.activityPopup == nil)
  ws.closeActivity(review)
  #expect(ws.pendingClose?.programs.map(\.id) == [review.pane.id])
  #expect(h.closingBlocks.isEmpty && ws.recentCloses.isEmpty)
  #expect(ws.handle(try activityKey("\u{1b}", 53)))
  try await verifyServer(review.pane.id, zoomed: false)
  #expect(ws.pendingClose == nil && h.hasPane(review.pane.id))
  ws.closeActivity(build, wholeTab: true)
  #expect(ws.pendingClose?.programs.count == 2)
  ws.visitClosingProgram(build.pane.id)
  try await verifyServer(build.pane.id, zoomed: false)
  ws.closeActivity(review)
  #expect(ws.handle(try activityKey("\r", 36)))
  try await waitFor("close one reporting pane") {
    ws.tab?.blocks.count == 1 && ws.block?.id == build.pane.id
  }
  ws.reopen()
  try await waitFor("restore reporting pane") { h.hasPane(review.pane.id) }
  ws.visitActivity(build)
  try await verifyServer(build.pane.id, zoomed: false)
}

@Test func zoomedTileStaysBehindFloatingPanes() {
  let tiled = Layer(["kind": "tiled", "blocks": [["block_id": "a"], ["block_id": "b"]]])
  let floating = Layer(["kind": "floating", "blocks": [["block_id": "c"], ["block_id": "d"]]])
  var tab = Tab([
    "focused_block_id": "c", "tiled_zoomed_block_id": "a",
    "layers": [
      ["kind": "tiled", "blocks": [["block_id": "a"], ["block_id": "b"]]],
      ["kind": "floating", "blocks": [["block_id": "c"], ["block_id": "d"]]],
    ],
  ])
  #expect(tab.zoom.isEmpty)
  #expect(tab.displayedPanes(in: tiled).map(\.id) == ["a"])
  #expect(tab.displayedPanes(in: floating).map(\.id) == ["c", "d"])
  tab.focusPane("c", restoringZoom: true)
  #expect(tab.displayedPanes(in: floating).map(\.id) == ["c"])
  tab.focusPane("d")
  #expect(tab.zoom.isEmpty && tab.tiledZoom == "a")
  tab.focusPane("a")
  #expect(tab.zoom == "a")
  tab.focusPane("b")
  #expect(tab.zoom.isEmpty && tab.tiledZoom.isEmpty)
  #expect(tab.displayedPanes(in: tiled).map(\.id) == ["a", "b"])
  tab.focusPane("c", restoringZoom: true)
  tab.focusPane("a", restoringZoom: true)
  #expect(tab.zoom == "a" && tab.tiledZoom == "a")
}
