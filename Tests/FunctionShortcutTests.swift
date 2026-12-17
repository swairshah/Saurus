import AppKit
import Testing

@testable import Saurus

@Test @MainActor func functionMenuShortcut() throws {
  let ws = activityFixture()
  ws.shortcutEdits = []
  ws.local.config = ["bindings": [
    "ctrl+f": ["action": "client.sidebar.toggle"],
    "ctrl+[KeyF]": ["action": "client.sidebar.toggle"],
    "f1": ["action": "client.sidebar.toggle"],
    "ctrl+left": ["action": "client.sidebar.toggle"],
  ]]
  let event = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.function, .control],
    timestamp: 2, windowNumber: 0, context: nil, characters: "\u{6}",
    charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
  // AppKit reserves Fn equivalents for system-provided items. Verify
  // that both interceptors leave the original event for the Window menu.
  let pane = AccessibleTerminal(frame: NSRect(x: 0, y: 0, width: 450, height: 240))
  let window = NSWindow(contentRect: pane.bounds, styleMask: .titled, backing: .buffered, defer: false)
  window.contentView = pane
  ws.window = window
  defer { window.contentView = nil }
  try #require(window.makeFirstResponder(pane))
  #expect(!ws.handle(event))
  #expect(!pane.performKeyEquivalent(with: event))
  pane.pasteAttachment = { _, _ in
    Issue.record("A system shortcut must not initiate a paste")
    return true
  }
  let fnPaste = try activityKey("v", 9, [.command, .function])
  #expect(!pane.performKeyEquivalent(with: fnPaste))
  #expect(ws.sidebar)
  #expect(ws.handle(try activityKey("f", 3, .control)))
  #expect(!ws.sidebar)
  #expect(ws.handle(try activityKey("\u{f704}", 122, .function)))
  #expect(ws.sidebar)
  #expect(ws.handle(try activityKey("\u{f702}", 123, [.control, .function, .numericPad])))
  #expect(!ws.sidebar)
  let launch = ws.host.holdTerminalInput()
  #expect(!ws.handle(event))
  #expect(launch.events.isEmpty)
}
