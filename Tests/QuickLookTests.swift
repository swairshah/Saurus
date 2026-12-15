import Foundation
import Testing

@testable import Saurus

@Test func viewportLinks() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  try Data().write(to: dir.appendingPathComponent("space name.md"))
  try Data().write(to: dir.appendingPathComponent("test.swift"))
  let screen = """
    $ cat space\\ name.md 'space name.md'
    test.swift:19:1: test.swift:5 nonexisting.swift
    (https://example.net/hello) https://example.net/hello
    file:///etc/hosts javascript:void(0) /dev/zero
    """
  let local = VisibleLinks.candidates(screen, directory: dir.path)
  #expect(local.map(\.lastPathComponent) == ["space name.md", "test.swift", "hello"])
  #expect(
    VisibleLinks.candidates(screen, directory: nil).map(\.absoluteString) == [
      "https://example.net/hello"
    ])
}

@Test func independentWindowFocus() {
  let old = Session([
    "session_id": "a", "active_window_id": "one",
    "windows": [["window_id": "one"], ["window_id": "two"]],
  ])
  var next = Session([
    "session_id": "a", "active_window_id": "two",
    "windows": [["window_id": "one"], ["window_id": "two"]],
  ])
  next.keepSelection(old)
  #expect(next.tab?.id == "one")
  var closed = Session([
    "session_id": "a", "active_window_id": "two", "windows": [["window_id": "two"]],
  ])
  closed.keepSelection(old)
  #expect(closed.tab?.id == "two")
}
