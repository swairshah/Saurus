import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test func launchGridUsesBackingPixelsAndRejectsInvalidMeasurements() {
  let cell = TerminalLaunch.Cell(width: 14, height: 28, scale: 2, font: "Menlo", points: 12)
  #expect(cell.grid(content: CGSize(width: 763, height: 434)) == [
    "columns": 109, "rows": 31, "cell_width_px": 14, "cell_height_px": 28,
  ])
  #expect(cell.grid(content: CGSize(width: 763.3, height: 433.6))?["rows"] == 30)
  #expect(cell.grid(content: .zero) == nil)
  #expect(cell.grid(content: CGSize(width: CGFloat.infinity, height: 434)) == nil)
  #expect(cell.grid(content: CGSize(width: 8192, height: 434)) == nil)
  let missing = TerminalLaunch.Cell(width: 0, height: 28, scale: 2, font: "Menlo", points: 12)
  #expect(missing.grid(content: CGSize(width: 763, height: 434)) == nil)
}

@Test func launchMeasuresNewLeafWithGapsAndPendingDividers() {
  let tree: Object = [
    "split_id": "outer", "direction": "horizontal", "ratio": 0.5,
    "before": ["block_id": "a"], "after": ["block_id": "b"],
  ]
  func pane(
    _ anchor: String, _ axis: String, _ side: String, _ ratio: Double, balance: Bool = false,
    pending: [String: Double] = [:]
  ) -> CGSize? {
    LayoutPart.newPane(
      in: tree, anchor: anchor, axis: axis, side: side, ratio: ratio,
      size: CGSize(width: 1212, height: 812), gap: 12, pending: pending, balance: balance)
  }
  #expect(pane("b", "horizontal", "after", 0) == CGSize(width: 294, height: 812))
  #expect(pane("b", "horizontal", "after", 0.5, balance: true)?.width.rounded() == 394)
  #expect(pane("a", "vertical", "before", 0.25, pending: ["outer": 0.25])
    == CGSize(width: 300, height: 200))
  #expect(pane("b", "vertical", "after", 0.25) == CGSize(width: 600, height: 600))
  #expect(pane("", "vertical", "before", 0.5) == nil)
  #expect(pane("missing", "horizontal", "after", 0.5) == nil)
}

@Test @MainActor func launchUsesCurrentThemeEvenWithoutAMountedSurface() throws {
  let ws = activityFixture()
  let remote = Host("other", "Other", "unix:///tmp/unused")
  for dark in [true, false] {
    ws.dark = dark
    let mode = dark ? "dark" : "light"
    for extended in [true, false] {
      ws.prefs["themes.\(mode).extended_palette"] = String(extended)
      let definition = ws.definition(dark: dark)
      for h in [ws.local, remote] {
        let layout = try #require(ws.terminalLayout(on: h, directory: nil))
        let options = layout.object("block").object("options")
        #expect(options["size"] == nil)
        let theme = options.object("theme")
        #expect(theme.text("scheme") == mode)
        #expect(theme.text("background") == definition.background)
        #expect(theme.text("foreground") == definition.foreground)
        #expect(theme.text("cursor") == (definition.cursorColor ?? definition.foreground))
        let palette = try #require(theme["palette"] as? [String])
        #expect(palette.count == (extended ? 256 : 16))
        #expect(palette == definition.palette.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
      }
    }
  }
}

@Test @MainActor func launchBeforeSidebarDetailsKeepsTheSourcePane() {
  let h = activityFixture().local
  h.sessions = [activitySession(["", "", "", ""], pending: true)]
  let tab: Object = ["session_id": "work"]
  #expect(h.inheritingPendingDirectory("session.new_window", tab).text("inherit_cwd_from") == "shell")
  let split: Object = ["anchor_id": "quiet"]
  #expect(h.inheritingPendingDirectory("session.new_split", split).text("inherit_cwd_from") == "quiet")
  let floating: Object = ["block_id": "review"]
  #expect(h.inheritingPendingDirectory("session.new_layer", floating).text("inherit_cwd_from") == "review")
  let explicit: Object = ["session_id": "work", "layout": ["block": ["options": ["cwd": "/tmp"]]]]
  #expect(h.inheritingPendingDirectory("session.new_window", explicit)["inherit_cwd_from"] == nil)
  #expect(h.inheritingPendingDirectory("session.create", tab)["inherit_cwd_from"] == nil)
  h.sessions = [activitySession()]
  #expect(h.inheritingPendingDirectory("session.new_window", tab)["inherit_cwd_from"] == nil)
}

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
  if env["SAURUS_PENDING_DIRECTORY"] == "1" {
    #expect(source.tab?.focused?.metadataPending == true)
  }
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

@Test @MainActor func parkedTerminalDeliversKeysWhenItsViewReturns() async throws {
  let ws = activityFixture()
  let h = ws.local
  let id = try #require(ws.block?.id)
  h.bridge = Bridge("")
  h.watch([id], controller: ws.controller, workspace: ws)
  let pane = try #require(h.surfaces[id])
  let window = CursorTestWindow(
    contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  ws.window = window
  let root = NSHostingView(rootView: TerminalSurfaceView(context: pane.state))
  window.contentView = root
  window.orderBack(nil)
  defer {
    ws.stop()
    window.orderOut(nil)
    window.close()
  }
  root.layoutSubtreeIfNeeded()
  for _ in 0..<100 where pane.state.surfaceSize == nil {
    try await Task.sleep(for: .milliseconds(10))
  }
  let view = try #require(pane.state.attachedPlatformView)
  pane.ready = true
  window.contentView = nil
  try #require(view.window == nil)
  let hold = h.holdTerminalInput(for: id)
  ws.focus()
  // The first focus attempt runs before AppKit returns the existing
  // NSView. Its grid is already measured and won't trigger a new mount.
  try await Task.sleep(for: .milliseconds(30))
  try #require(ws.sendPaneKey(["key": "e"]))
  try #require(h.terminalLaunch === hold && hold.events.count == 1)
  window.contentView = root
  for _ in 0..<100 where h.terminalLaunch != nil {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(h.terminalLaunch == nil)
  #expect(window.firstResponder === view)
  #expect(ws.notice.isEmpty)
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
