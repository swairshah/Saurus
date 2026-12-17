import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func terminalFindMatches() async throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.updateAppearance()
  let surface = Surface("find", bridge: Bridge(""), controller: ws.controller)
  surface.preferences(ws)
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 680, height: 260), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  let root = NSHostingView(rootView: TerminalSurfaceView(context: surface.state))
  window.contentView = root
  window.orderBack(nil)
  defer {
    window.orderOut(nil)
    window.close()
  }
  root.layoutSubtreeIfNeeded()
  func wait(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw NSError(domain: "Find: \(step)", code: 1)
  }
  let state = surface.state
  try await wait("mount") { state.surfaceSize != nil }
  surface.session.receive(
    "birch lemon\r\nbirch grape\r\nBirch apple\r\nBIRCH mango\r\nbirch peach\r\n> ")
  try await wait("render") { surface.session.readViewportText()?.contains("peach") == true }
  let pane: Object = ["block_id": "find", "session_id": "session", "window_id": "tab"]
  let tab: Object = ["window_id": "tab", "layers": [["blocks": [pane]]]]
  ws.host.sessions = [Session(["session_id": "session", "windows": [tab]])]
  ws.host.surfaces["find"] = surface
  ws.window = window
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.perform("client.find.open")
  defer { ws.endFind() }
  let panel = try #require(ws.findPanel)
  #expect(ws.search)
  #expect(panel.parent === window)
  #expect(panel.frame.size == CGSize(width: 300, height: 38))
  #expect(panel.counter.isHidden)
  #expect(!panel.next.isEnabled && !panel.previous.isEnabled)
  func key(_ name: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
        windowNumber: panel.windowNumber,
        context: nil, characters: name, charactersIgnoringModifiers: name, isARepeat: false,
        keyCode: code))
    return ws.handle(event)
  }
  func match(_ current: Int, _ count: Int) async throws {
    let label = "\(current)/\(count)"
    try await wait(label) { panel.counter.stringValue == label && panel.selected == current - 1 }
    #expect(panel.previous.isEnabled && panel.next.isEnabled)
    #expect(panel.counter.accessibilityLabel() == "Match \(current) of \(count)")
    #expect(panel.field.frame.maxX <= panel.counter.frame.minX)
  }
  #expect(try !key("v", 9, .command))
  #expect(try !key("a", 0, .command))
  panel.changeQuery("birch")
  try await match(1, 5)
  #expect(try key("\r", 36))
  try await match(2, 5)
  #expect(try key("\r", 36, .shift))
  try await match(1, 5)
  #expect(try key("g", 5, [.shift, .command]))
  try await match(5, 5)
  #expect(ws.palette == nil)
  #expect(try key("g", 5, .command))
  try await match(1, 5)
  #expect(try !key("g", 5))
  #expect(panel.previous.sendAction(panel.previous.action, to: panel.previous.target))
  try await match(5, 5)
  #expect(panel.next.sendAction(panel.next.action, to: panel.next.target))
  try await match(1, 5)
  ws.shortcutOverrides = ["client.find.previous": "ctrl+g"]
  #expect(try key("g", 5, .control))
  try await match(5, 5)
  ws.perform("client.find.open")
  #expect(ws.findPanel === panel)
  #expect(panel.field.stringValue == "birch")
  try await match(5, 5)
  panel.changeQuery("nothing-here")
  #expect(!panel.counter.isHidden && panel.counter.stringValue == "0/0")
  #expect(panel.counter.accessibilityLabel() == "No matches")
  #expect(!panel.previous.isEnabled && !panel.next.isEnabled)
  panel.changeQuery("mango")
  try await match(1, 1)
  panel.changeQuery("")
  #expect(panel.counter.isHidden && !panel.previous.isEnabled && !panel.next.isEnabled)
  panel.changeQuery("BIRCH")
  try await match(1, 5)
  panel.changeQuery("b")
  panel.changeQuery("gra")
  panel.changeQuery("peach")
  try await match(1, 1)
  #expect(try key("\u{1b}", 53))
  #expect(!ws.search && ws.findPanel == nil && state.onSearch == nil)
  #expect(panel.parent == nil && !panel.isVisible)
  ws.perform("client.find.open")
  let reopened = try #require(ws.findPanel)
  #expect(reopened !== panel)
  #expect(reopened.field.stringValue.isEmpty && reopened.counter.isHidden)
  reopened.changeQuery("zone")
  ws.palette = Palette(title: "Commands")
  #expect(reopened.parent == nil && !reopened.isVisible)
  #expect(ws.findPanel == nil && state.onSearch == nil)
  ws.palette = nil
  ws.filtering = true
  ws.openFind()
  #expect(ws.search && !ws.filtering)
  ws.copyBuffer = CopyBuffer("Sample")
  #expect(state.onSearch == nil && !ws.search)
}
