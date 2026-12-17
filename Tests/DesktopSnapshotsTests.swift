import Testing

@testable import Saurus

private func frame(_ revision: Int, _ rows: [Any], config: Object? = nil) -> Object {
  var message: Object = [
    "type": "state", "state_revision": revision, "state": ["sessions": rows],
  ]
  if revision > 1 { message["state_base"] = revision - 1 }
  if let config { message["config"] = config }
  return message
}

@Test func desktopSnapshotsPreserveAuthoritativeRowsAndConfig() throws {
  let a: Object = [
    "session_id": "a", "active_window_id": "w",
    "windows": [["window_id": "w", "focused_block_id": "original"]],
  ]
  let b: Object = ["session_id": "b", "label": "Before"]
  let config: Object = ["key_revision": "one"]
  var cache = DesktopSnapshots()
  let firstReply = cache.read(frame(1, [a, b], config: config))
  var first = try #require(firstReply)
  first.sessions[0].tabs[0].focus = "local"
  first.sessions[0].active = "local"
  // A refresh or drag rollback can deliver a separate full snapshot
  // between two notifications on the same connection.
  let manual = cache.read(["state": ["sessions": [b]], "config": ["key_revision": "manual"]])
  #expect(manual?.sessions.map(\.id) == ["b"])
  #expect(manual?.config.text("key_revision") == "manual")
  let nextReply = cache.read(frame(2, [["session_id": "b", "label": "After"], "a"]))
  let next = try #require(nextReply)
  #expect(next.sessions.map(\.id) == ["b", "a"])
  #expect(next.sessions[0].label == "After")
  #expect(next.sessions[1].active == "w")
  #expect(next.sessions[1].tabs[0].focus == "original")
  #expect(next.config.text("key_revision") == "one")
  let onlyReply = cache.read(frame(3, ["a"], config: ["key_revision": "two"]))
  let only = try #require(onlyReply)
  #expect(only.config.text("key_revision") == "two")
  #expect(cache.read(frame(4, ["b"])) == nil)
  let undoReply = cache.read(frame(4, ["a", b]))
  let undo = try #require(undoReply)
  #expect(undo.sessions.map(\.label) == ["", "Before"])
  #expect(undo.config.text("key_revision") == "two")
}

@Test func desktopSnapshotsRejectMissingFramesAndStaleReferences() throws {
  var cache = DesktopSnapshots()
  let a = ["session_id": "a"]
  #expect(cache.read(frame(2, [a])) == nil)
  let startReply = cache.read(frame(1, [a], config: [:]))
  _ = try #require(startReply)
  #expect(cache.read(frame(3, ["a"])) == nil)
  #expect(cache.read(frame(2, ["a", "a"])) == nil)
  #expect(cache.read(frame(1, ["a"], config: [:])) == nil)
  #expect(cache.read(frame(2, ["a", ["label": "missing id"]])) == nil)
  let emptyReply = cache.read(frame(1, [], config: [:]))
  let empty = try #require(emptyReply)
  #expect(empty.sessions.isEmpty)
  #expect(cache.read(frame(2, ["a"])) == nil)
  let legacyReply = cache.read(["state": ["sessions": [a]]])
  let legacy = try #require(legacyReply)
  #expect(legacy.sessions.first?.id == "a")
  #expect(cache.read(frame(2, ["a"])) == nil)
}
