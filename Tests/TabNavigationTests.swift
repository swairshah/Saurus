import AppKit
import Testing

@testable import Saurus

// Test window routing without moving the user's active desktop. The test
// observes the AppKit activation request, not Mission Control's animation.
@MainActor private final class SpaceWindow: NSWindow {
  var active = false
  var activations = 0
  override var isKeyWindow: Bool { active }
  override var isOnActiveSpace: Bool { active }
  override var canBecomeKey: Bool { true }
  override func makeKeyAndOrderFront(_ sender: Any?) { activations += 1 }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_TAB_LAB"] == "1"))
@MainActor func desktopTabShortcuts() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let folder = try #require(env["SAURUS_TEST_FOLDER"])
  let ws = Workspace(helperURL: helper)
  ws.prefs = ["interface.undo_close.time_limit": "10"]
  ws.shortcutOverrides = [:]
  ws.start()
  defer { ws.stop() }
  let h = ws.local
  func waitFor(_ description: String, _ ready: () -> Bool) async throws {
    for _ in 0..<240 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain: "\(description): \(ws.notice) \(h.status) \(ws.tab?.name ?? "-")", code: 1)
  }
  func press(_ text: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1,
        windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code))
    #expect(ws.handle(event))
  }
  try await waitFor("connection") { h.connected && h.sessions.count == 2 }
  let first = try #require(h.sessions.first?.tab)
  let second = try #require(h.sessions.last?.tab)
  let originalID = try #require(first.focused?.id)
  ws.select(h, first)
  try press("\t", 48, .control)
  #expect(ws.tab?.id == second.id)
  try press("[", 33, [.command, .shift])
  #expect(ws.tab?.id == first.id)
  try press("9", 25, .command)
  #expect(ws.tab?.id == second.id)
  try press("1", 18, .command)
  #expect(ws.tab?.id == first.id)
  try await waitFor("first session focus") { h.active == first.focused?.session }
  do {
    let another = Workspace(helperURL: helper)
    another.shortcutOverrides = [:]
    another.start()
    defer {
      another.stop()
      ws.window = nil
      another.window = nil
    }
    try await waitFor("second window connection") {
      another.local.connected && another.local.sessions.count == 2
    }
    let here = SpaceWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
    let there = SpaceWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
    here.active = true
    ws.window = here
    another.window = there
    AppPresence.shared.register(ws)
    AppPresence.shared.register(another)
    another.local.active = try #require(second.focused?.session)
    #expect(another.tab?.id == second.id)
    try press("\t", 48, .control)
    try press("9", 25, .command)
    #expect(there.activations == 2)
    #expect(ws.tab?.id == first.id)
    here.active = false
    there.active = true
    let reverse = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control, .shift], timestamp: 1,
        windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
        isARepeat: false, keyCode: 48))
    #expect(another.handle(reverse))
    #expect(here.activations == 1)
    #expect(another.tab?.id == second.id)
    here.active = true
    try press("\t", 48, .control)
    #expect(there.activations == 2)
    #expect(ws.tab?.id == second.id)
    try press("1", 18, .command)
    #expect(ws.tab?.id == first.id)
  }

}

