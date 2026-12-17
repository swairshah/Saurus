import AppKit
import Testing

@testable import Saurus

@Test func remotePathEntries() {
  let data: Object = [
    "path": "/srv/project", "status": "ok",
    "entries": [
      ["name": "dev run", "file": true],
      ["name": "folder", "symlink": true],
      ["name": "O'Brien", "file": true],
      ["name": "bad\rcommand", "file": true],
      ["name": "../unsafe", "file": true],
      ["name": ".dotfile", "file": true],
    ] as [Object],
  ]
  let paths = BrowserPath.entries(data, includeHidden: false)
  #expect(paths.first == BrowserPath(path: "/srv/project/folder", directory: true))
  #expect(paths.count == 3)
  #expect(BrowserPath.entries(data, includeHidden: true).count == 4)
  #expect(BrowserPath.quoted("/srv/project/dev run") == "'/srv/project/dev run'")
  #expect(BrowserPath.quoted("/srv/O'Brien") == "'/srv/O'\\''Brien'")
  #expect(BrowserPath.quoted("/srv/input\u{1B}") == nil)
}
@Test func pathQuerySuppliesParentAndPrefix() {
  #expect(BrowserPath.query("/tmp/build").0 == "/tmp")
  #expect(BrowserPath.query("/tmp/build").1 == "build")
  #expect(BrowserPath.query("/tmp/build/").0 == "/tmp/build")
  #expect(BrowserPath.query("~").0 == "~")
  #expect(BrowserPath.query("~/file").0 == "~")
  #expect(BrowserPath.query("src").0 == "")
  #expect(BrowserPath.query("/src").0 == "/")
}

@MainActor @Test func registersOnlyKnownGlobalKeys() {
  #expect(GlobalShortcuts.keyCode("ctrl+cmd+l")?.0 == 37)
  #expect(GlobalShortcuts.keyCode("ctrl+cmd+l")?.1 != 0)
  #expect(GlobalShortcuts.keyCode("l") == nil)
  #expect(GlobalShortcuts.keyCode("cmd+unknown") == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PATH_LAB"] != nil))
@MainActor func desktopPathPicker() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let root = try #require(env["SAURUS_PATH_ROOT"])
  let input = try #require(env["SAURUS_PATH_INPUT"])
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let host = Host("picker", "Lab", try #require(env["SAURUS_PATH_LAB"]))
  ws.hosts.append(host)
  ws.host = host
  ws.connect(host)
  defer { ws.stop() }
  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<350 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(step) \(ws.notice) \(host.status) \(ws.palette?.pathPicker?.note ?? "")", code: 1)
  }
  try await waitFor("connection") { host.connected && host.sessions.first?.tab != nil }
  ws.select(host, try #require(host.sessions.first?.tab))
  ws.prefs["terminal.path_browser.recent_paths"] = "false"
  func open(_ action: String) throws -> PathPicker {
    ws.perform(action)
    let picker = try #require(ws.palette?.pathPicker)
    picker.refresh()
    return picker
  }
  func received() -> String { (try? String(contentsOfFile: input, encoding: .utf8)) ?? "" }
  let picker = try open("pane.go_to_directory")
  try await waitFor("listing") { picker.folder == root }
  #expect(picker.options.count == 625)
  #expect(picker.note.isEmpty)
  picker.browse("loop")
  try await waitFor("failed listing") { picker.note != "Loading…" }
  #expect(!picker.note.isEmpty && picker.folder.isEmpty && picker.options.isEmpty)
  #expect(ws.notice.isEmpty)
  for query in ["P", "Pro", "Project 20", "Project 202"] {
    picker.query = query
    picker.refresh()
  }
  picker.enter()
  try await waitFor("Return before listing") { picker.folder == root + "/Project 202" }
  #expect(received().isEmpty)
  let bridge = try #require(host.bridge)
  let transfer = bridge.holdInput(picker.block)
  picker.refresh()
  picker.current()
  try await waitFor("confirm while loading") { ws.palette == nil }
  try await Task.sleep(for: .milliseconds(250))
  #expect(received().isEmpty)
  transfer.finish(deliver: true)
  let cd = "cd -- '\(root)/Project 202'\r"
  try await waitFor("go to directory") { received() == cd }

  let canceled = try open("pane.insert_path")
  canceled.query = "Other"
  canceled.refresh()
  canceled.enter()
  ws.dismiss()
  let insert = try open("pane.insert_path")
  insert.query = "Other"
  insert.refresh()
  insert.enter()
  insert.query = "O'B"
  insert.refresh()
  try await waitFor("changed query") { insert.options.count == 1 }
  #expect(ws.palette?.pathPicker === insert && received() == cd)
  insert.refresh()
  insert.enter()
  try await waitFor("insert path") { received() == cd + "'\(root)/O'\\''Brien.txt'" }
  #expect(ws.palette == nil)

  let stale = try open("pane.go_to_directory")
  stale.step(2)
  stale.enter()
  try await waitFor("keyboard selection") { stale.folder == root + "/Project 2" }
  stale.refresh()
  stale.current()
  host.connectionGeneration &+= 1
  try await waitFor("disconnected") { stale.note != "Loading…" }
  #expect(ws.palette?.pathPicker === stale && stale.folder.isEmpty)
  #expect(received() == cd + "'\(root)/O'\\''Brien.txt'")
}
