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
