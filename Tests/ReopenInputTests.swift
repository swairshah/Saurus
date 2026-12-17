import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

// The prior terminal remains first responder while the remote server handles Undo.
// Exercise AppKit events in that interval as well as the scripting path.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REOPEN_ADDRESS"] != nil))
@MainActor func remoteReopenTyping() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Host("remote", "Work", try #require(env["SAURUS_REOPEN_ADDRESS"]))
  let other = Host("other", "Other", try #require(env["SAURUS_OTHER_ADDRESS"]))
  ws.hosts = [h, other]
  ws.host = h
  ws.prefs = ["interface.undo_close.time_limit": "30", "interface.tab_closing.last_tab": "close_session"]
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 960, height: 560),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  ws.window = window
  window.contentView = NSHostingView(rootView: TestPaneWindow(ws: ws).frame(width: 960, height: 560))
  window.orderBack(nil)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func waitFor(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<500 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(12))
    }
    throw NSError(domain: "\(step) \(ws.notice) \(h.status) current=\(ws.block?.id ?? "-") held=\(ws.host.terminalLaunch?.pane ?? "-")", code: 1)
  }
  func mounted(_ id: String, _ text: String = "ready>") -> Bool {
    guard ws.block?.id == id, ws.host.terminalLaunch == nil,
      let surface = ws.host.surfaces[id], surface.ready,
      surface.state.attachedPlatformView?.window === window else { return false }
    return surface.session.readViewportText()?.contains(text) == true
  }
  func close(_ tab: Bool = true) throws {
    try #require(ws.handle(try activityKey("w", 13, tab ? [.option, .command] : .command)))
    if ws.pendingClose != nil { ws.confirmClose() }
  }
  func undo() throws {
    try #require(ws.handle(try activityKey("T", 17, [.command, .shift])))
  }
  func send(_ key: String) throws {
    try #require(ws.sendPaneKey(["key": key]))
  }
  func reportEcho(_ name: String, since start: TimeInterval) {
    let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    print("Undo to Ghostty viewport (\(name)) \(ms) ms")
  }
  ws.connect(h)
  ws.connect(other)
  try await waitFor("two hosts") { h.connected && other.connected && h.sessions.count == 2 }
  let tabs = try #require(h.sessions.first(where: { $0.label == "Work" })?.tabs)
  try #require(tabs.count == 3)
  let first = try #require(tabs[0].focused?.id)
  let second = try #require(tabs[1].focused?.id)
  let third = try #require(tabs[2].focused?.id)
  let solo = try #require(h.sessions.first(where: { $0.label == "Solo" })?.tab)
  let soloID = try #require(solo.focused?.id)
  let away = try #require(other.tab)
  let awayID = try #require(away.focused?.id)

  func typeDuringUndo() async throws {
    ws.select(h, tabs[1])
    try await waitFor("target") { mounted(second) }
    try close()
    try await waitFor("closed") { !h.hasPane(second) && ws.recentCloses.last?.pending == false }
    ws.select(h, tabs[0])
    try await waitFor("neighbor") { mounted(first) }
    try #require(window.makeFirstResponder(ws.surface?.attachedPlatformView))
    func typeA(_ kind: NSEvent.EventType, repeating: Bool = false) throws {
      let event = try #require(NSEvent.keyEvent(
        with: kind, location: .zero, modifierFlags: [], timestamp: 1,
        windowNumber: window.windowNumber, context: nil, characters: "a",
        charactersIgnoringModifiers: "a", isARepeat: repeating, keyCode: 0))
      let handled = kind == .keyUp ? h.terminalLaunch?.release(event) == true : ws.handle(event)
      if !handled { window.sendEvent(event) }
    }
    let start = ProcessInfo.processInfo.systemUptime
    try undo()
    try typeA(.keyDown)
    try typeA(.keyDown, repeating: true)
    try typeA(.keyUp)
    try send("b")
    try typeA(.keyDown)
    try typeA(.keyUp)
    try send("b")
    try await waitFor("first keys on reopened tab") { mounted(second, "ready>aabab") }
    reportEcho("tab", since: start)
  }

  func changeSelectionAndUndoTwice() async throws {
    // Choosing a different tab while Undo is in flight wins over its late reply.
    try close()
    try await waitFor("second close") { !h.hasPane(second) && ws.recentCloses.last?.pending == false }
    try undo()
    try send("x")
    ws.select(h, tabs[2])
    try await waitFor("explicit selection") {
      ws.recentCloses.isEmpty && h.hasPane(second) && mounted(third)
    }
    try send("c")
    try await waitFor("new selection input") { mounted(third, "ready>c") }

    // Both undos and the key arrive before either close acknowledgement.
    ws.select(h, tabs[0])
    try await waitFor("return to first") { mounted(first) }
    ws.requestClose(h, [.tab(tabs[1].id), .tab(tabs[2].id)])
    if ws.pendingClose != nil { ws.confirmClose() }
    try #require(ws.recentCloses.count == 2 && ws.recentCloses.allSatisfy(\.pending))
    try undo()
    try undo()
    try send("d")
    try await waitFor("two early undos") {
      ws.recentCloses.isEmpty && h.hasPane(third) && mounted(second, "ready>aababd")
    }
  }

  func restoreSessionAcrossHosts() async throws {
    // Closing a sole tab may remove the whole session before Undo can run.
    ws.select(h, solo)
    try await waitFor("sole tab") { mounted(soloID) }
    try close(false)
    try undo()
    try send("e")
    try await waitFor("immediate last tab undo") { mounted(soloID, "ready>e") }
    try close(false)
    try await waitFor("session removed") {
      !h.sessions.contains { $0.id == solo.focused?.session } && ws.recentCloses.last?.pending == false
    }
    ws.select(other, away)
    try await waitFor("other machine") { mounted(awayID) }
    let start = ProcessInfo.processInfo.systemUptime
    try undo()
    try send("f")
    try await waitFor("return to original host") { mounted(soloID, "ready>ef") }
    reportEcho("session", since: start)
  }

  func restoreSplit() async throws {
    // Restoring a split keeps the same tab ID. Only its pane identifies where
    // the next character belongs.
    let right = try #require(env["SAURUS_SPLIT_TARGET"])
    ws.select(h, tabs[0], block: right)
    try await waitFor("focused split") { mounted(right) && h.pendingTabFocus == nil }
    try close(false)
    try await waitFor("single pane") {
      ws.tab?.blocks.count == 1 && ws.block?.id != right && ws.recentCloses.last?.pending == false
    }
    let start = ProcessInfo.processInfo.systemUptime
    try undo()
    try send("g")
    try await waitFor("restored split") { mounted(right, "ready>g") }
    reportEcho("pane", since: start)

    // Now both panes disappear in one close. Only the focused pane
    // should receive the key, and both views need a fresh display.
    try close()
    try await waitFor("split tab closed") {
      !h.hasPane(first) && !h.hasPane(right) && ws.recentCloses.last?.pending == false
    }
    let both = ProcessInfo.processInfo.systemUptime
    try undo()
    try send("h")
    try await waitFor("restored both halves") {
      mounted(right, "ready>gh") && ws.tab?.blocks.count == 2
        && h.surfaces[first]?.session.readViewportText()?.contains("ready>") == true
    }
    reportEcho("split tab", since: both)
  }

  try await typeDuringUndo()
  try await changeSelectionAndUndoTwice()
  try await restoreSessionAcrossHosts()
  try await restoreSplit()
  #expect(ws.recentCloses.isEmpty && h.closingBlocks.isEmpty && ws.notice.isEmpty)
}
