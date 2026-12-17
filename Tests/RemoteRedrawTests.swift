import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

// A real terminal key travels out to the PTY. Its echo appears only after
// Ghostty has consumed every preceding colored cell in the same update.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REDRAW_ECHO"] != nil))
@MainActor func remoteRedrawEcho() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  ws.size = 13
  ws.updateAppearance()
  let host = Saurus.Host("redraw", "Lab", try #require(env["SAURUS_REDRAW_ECHO"]))
  ws.hosts.append(host)
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 1080, height: 720),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  ws.window = window
  window.contentView = NSHostingView(rootView: RemoteTabsView(ws: ws).frame(width: 1080, height: 720))
  window.orderBack(nil)
  ws.connect(host)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func wait(_ step: String, _ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while ContinuousClock.now < deadline {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(2))
    }
    throw NSError(domain: "\(step) \(host.status) \(ws.notice)", code: 1)
  }
  try await wait("connection") { host.connected && host.tab != nil }
  ws.select(host, try #require(host.tab))
  let id = try #require(ws.block?.id)
  let pane = try #require(host.surfaces[id])
  func screen() -> String { pane.session.readViewportText() ?? "" }
  try await wait("ready") { pane.screenReady && screen().contains("READY") }
  let grid = try #require(pane.state.surfaceSize)
  try #require(grid.columns >= 100 && grid.rows >= 32)
  let view = try #require(pane.state.attachedPlatformView)
  try #require(window.makeFirstResponder(view))
  var typed = ""
  let keys: [(String, UInt16)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5)]
  func send(_ text: String, _ code: UInt16) throws {
    func event(_ type: NSEvent.EventType) throws -> NSEvent {
      try #require(NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code))
    }
    typed.append(text)
    view.keyDown(with: try event(.keyDown))
    view.keyUp(with: try event(.keyUp))
  }
  func measure(_ batch: [(String, UInt16)]) async throws -> Int {
    let start = ProcessInfo.processInfo.systemUptime
    for (text, code) in batch { try send(text, code) }
    try await wait("echo \(typed)") { screen().contains("ECHO>" + typed) }
    let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    let lines = screen().components(separatedBy: "\n")
    try #require(lines.count >= 32)
    let final = try #require(batch.last?.0)
    #expect(lines[0].hasPrefix("ECHO>" + typed))
    let expected = String(repeating: final, count: 99)
    for row in 1...31 {
      #expect(lines[row].trimmingCharacters(in: .whitespaces) == expected)
    }
    return elapsed
  }
  for force in [false, true] {
    ws.prefs["terminal.colors.palette"] = force ? "true" : "false"
    pane.preferences(ws)
    var times = [Int]()
    for key in keys { times.append(try await measure([key])) }
    let burst = try await measure(keys + keys)
    print("Redraw palette=\(force) key to viewport ms \(times), 12-key burst ms \(burst)")
  }
  #expect(ws.notice.isEmpty)
}
