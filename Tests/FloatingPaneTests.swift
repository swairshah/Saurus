import AppKit
import Testing

@testable import Saurus

@Test func floatingMovesRespectEdges() throws {
  let layer = Layer(["kind": "floating", "bounds": [0.0, 0.75, 0.5, 0.25]])
  #expect(layer.shifted(toward: "left") == nil)
  #expect(layer.shifted(toward: "down") == nil)
  #expect(layer.shifted(toward: "right") == [0.05, 0.75, 0.5, 0.25])
  #expect(layer.shifted(toward: "up") == [0.0, 0.70, 0.5, 0.25])
  #expect(Layer(["kind": "tiled"]).shifted(toward: "up") == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_FLOAT_LAB"] == "1"))
@MainActor func desktopFloatingMoves() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  let h = Host("floating", "Lab", try #require(env["SAURUS_FLOAT_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  let id = try #require(env["SAURUS_FLOAT_BLOCK"])
  func floating() -> Layer? {
    h.tab?.layers.first { $0.floating && $0.blocks.contains { $0.id == id } }
  }
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain: "\(label) \(h.status) \(ws.notice) \(h.block?.id ?? "-") \(floating()?.bounds ?? [])",
      code: 1)
  }
  try await waitFor("ready") { h.connected && h.session?.tabs.count == 2 && h.block?.id == id }
  let source = try #require(h.tab)
  let dest = try #require(h.session?.tabs.first(where: { $0.id != source.id }))
  let start = try #require(floating())
  ws.perform("pane.move.right")
  ws.perform("pane.move.right")
  ws.perform("pane.move", ["direction": "up"])
  try await waitFor("keyboard moves") {
    guard let f = floating(), h.pendingLayerBounds.isEmpty else { return false }
    return abs(f.bounds[0] - start.bounds[0] - 0.1) < 0.001
      && abs(f.bounds[1] - start.bounds[1] + 0.05) < 0.001
  }
  let moved = try #require(floating())
  #expect(moved.id == start.id && moved.bounds.suffix(2) == start.bounds.suffix(2))
  ws.perform("pane.move_to_tab")
  let choice = try #require(ws.palette?.choices.first { $0.id == dest.id })
  ws.dismiss(cancel: false)
  choice.run()
  try await waitFor("existing tab") { h.tab?.id == dest.id && h.block?.id == id && floating() != nil }
  #expect(floating()?.bounds == moved.bounds && h.tab?.blocks.count == 2)
  ws.perform("pane.move_to_new_tab")
  try await waitFor("new tab") {
    h.session?.tabs.count == 3 && h.tab?.id != dest.id && h.block?.id == id && floating() != nil
  }
  #expect(floating()?.bounds == moved.bounds && h.tab?.blocks.count == 1)
  ws.perform("pane.move.down")
  try await waitFor("still movable") {
    guard let f = floating() else { return false }
    return abs(f.bounds[1] - start.bounds[1]) < 0.001
  }
}
