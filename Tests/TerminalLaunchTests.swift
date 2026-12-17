import AppKit
import Testing

@testable import Saurus

@Test func startupArgumentGrouping() throws {
  let command = #"/bin/tool simple "two words" x''y 'a\b' test\ x "" "$HOME" '*.txt' '\$(echo x)' '"'"#
  #expect(try TerminalLaunch.arguments(command) == [
    "/bin/tool", "simple", "two words", "xy", #"a\b"#, "test x", "", "$HOME", "*.txt",
    #"\$(echo x)"#, "\"",
  ])
  #expect(try TerminalLaunch.arguments(#"'/tmp/some dir/cli' "a\"b" '🍃'"#) == [
    "/tmp/some dir/cli", "a\"b", "🍃",
  ])
  #expect(try TerminalLaunch.arguments(" \t ").isEmpty)
  for text in ["'unfinished", "a\\", "'' value", "bad\0value"] {
    #expect(throws: TerminalLaunch.Issue.self) { try TerminalLaunch.arguments(text) }
  }
  let remote = try TerminalLaunch.options(local: false, command: "invalid '", directory: "/tmp")
  #expect(remote as? [String: String] == ["cwd": "/tmp"])
  #expect(try TerminalLaunch.options(local: true, command: "", directory: nil).isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_LAUNCH_TEST"] != nil))
@MainActor func desktopTerminalLaunch() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let remote = env["SAURUS_LAUNCH_TEST"] == "remote"
  let h = remote ? Host("other", "Other", try #require(env["SAURUS_TEST_ADDRESS"])) : ws.local
  let folder = try #require(env["SAURUS_TEST_FOLDER"])
  let command = try #require(env["SAURUS_TEST_COMMAND"])
  ws.prefs = [
    "terminal.shell.command": command, "terminal.new_sessions.default_folder": folder,
  ]
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func wait(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<260 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(step) \(ws.notice) \(h.status)", code: 1)
  }
  try await wait("connection") { h.connected && h.session != nil }
  let source = try #require(h.session)
  ws.newTab(h, source)
  try await wait("new tab") { h.session?.tabs.count == 2 && h.tab?.id != source.tab?.id }
  ws.perform("pane.split.right")
  try await wait("split") { h.tab?.blocks.count == 2 }
  ws.perform("pane.new_floating")
  try await wait("floating pane") { h.tab?.layers.count == 2 && h.tab?.blocks.count == 3 }
  ws.newSession(h, "new")
  try await wait("new session") { h.session?.label == "new" && h.tab != nil }
  ws.prefs["terminal.new_sessions.default_folder"] = folder + "/missing"
  ws.newSession(h, "fallback")
  try await wait("home fallback") { h.session?.label == "fallback" && h.tab != nil }
  if !remote {
    ws.prefs["terminal.shell.command"] = "'unclosed"
    ws.newSession(h, "ignored")
    #expect(ws.notice == TerminalLaunch.Issue.quote.rawValue)
    #expect(h.sessions.count == 3)
  }
}

@Test @MainActor func terminalLaunchWaitsForItsOwnPane() throws {
  let ws = activityFixture()
  let h = ws.local
  let launch = TerminalLaunchInput()
  h.terminalLaunch = launch
  func event(_ type: NSEvent.EventType, repeatKey: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: 0,
      context: nil, characters: "a", charactersIgnoringModifiers: "a",
      isARepeat: repeatKey, keyCode: 0))
  }
  #expect(try ws.handle(event(.keyDown)))
  #expect(try ws.handle(event(.keyDown, repeatKey: true)))
  #expect(try launch.release(event(.keyUp)))
  #expect(try !launch.release(event(.keyUp)))
  ws.perform("pane.send_key", ["key": "b"])
  ws.perform("pane.send_key", ["block_id": "build", "key": "c"])
  #expect(launch.events.count == 4)
  ws.search = true
  #expect(try !ws.handle(event(.keyDown)))
  ws.search = false
  let paste = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 2, windowNumber: 0,
    context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
  #expect(ws.handle(paste))
  guard case .paste(let change, false) = launch.events.last else {
    Issue.record("Paste must wait for the confirmed pane")
    return
  }
  #expect(change == NSPasteboard.general.changeCount)
  launch.confirm(["initial_windows": [["block_ids": ["new"]]]])
  #expect(launch.pane == "new")
  h.deliverLaunchInput()
  #expect(h.terminalLaunch === launch)
  ws.select(h, try #require(h.session?.tab))
  #expect(h.terminalLaunch == nil)

  h.terminalLaunch = TerminalLaunchInput()
  ws.host = Host("other", "Lab", "")
  #expect(h.terminalLaunch == nil)
  h.terminalLaunch = TerminalLaunchInput()
  h.detach("Disconnected")
  #expect(h.terminalLaunch == nil)
}

@Test @MainActor func terminalLaunchDiscardsOverflow() throws {
  let launch = TerminalLaunchInput()
  launch.confirm(["block_ids": ["split"]])
  #expect(launch.pane == "split")
  let key = try #require(ScriptedKey("x"))
  for _ in 0..<600 { launch.send(key) }
  launch.send(try #require(ScriptedKey("enter")))
  #expect(launch.overflow && launch.events.isEmpty)
}
