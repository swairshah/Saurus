import AppKit
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func listShortcutScopes() throws {
  let ws = activityFixture()
  ws.shortcutEdits = []
  ws.local.config = [
    "bindings": [
      "switcher/j": ["action": "client.list.next"],
      "palette/j": ["action": "client.list.previous"],
      "activity/j": ["action": "client.list.next"],
      "palette/g>j": ["action": "client.list.next"],
      "activity/[KeyK]": ["action": "client.list.previous"],
      "activity/ctrl+n": ["action": "client.list.previous"],
      "cmd+p>e": ["action": "client.sidebar.toggle"],
      "a": ["action": "client.sidebar.toggle"],
    ]
  ]
  func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
    ws.handle(try activityKey(text, code, flags))
  }
  let esc = "\u{1b}"
  #expect(try !press("j", 38))
  #expect(try press("p", 35, .command))
  #expect(ws.sequence.keys == ["cmd+p"])
  ws.perform("session.switch")
  #expect(ws.sequence.isEmpty && ws.listMode == .switcher)
  #expect(try !press("e", 14))
  #expect(try !press("a", 0))
  #expect(try press("j", 38))
  #expect(ws.paletteStep == 1 && ws.sidebar)
  ws.dismiss()
  #expect(try !press("j", 38))
  ws.modes = [("outer", true)]
  ws.perform("client.palette.toggle")
  #expect(ws.listMode == .palette)
  #expect(try press("j", 38))
  #expect(ws.paletteStep == 0)
  #expect(try press("g", 5))
  #expect(ws.sequence.qualified == "palette/g")
  #expect(try press(esc, 53))
  #expect(ws.sequence.isEmpty && ws.listMode == .palette)
  #expect(try press("g", 5))
  #expect(try press("j", 38))
  #expect(ws.paletteStep == 1 && ws.modes.last?.0 == "outer")
  #expect(try press("g", 5))
  ws.input("Rename") { _ in Issue.record("Unexpected rename") }
  #expect(ws.sequence.isEmpty && ws.listMode == nil)
  #expect(try !press("j", 38))
  ws.dismiss()
  ws.modes.removeAll()
  ws.horizontal = true
  ws.sidebar = false
  ws.showActivity()
  #expect(ws.listMode == .activity)
  #expect(try press("j", 38))
  let list = ProgramActivity(ws, query: "")
  #expect(ws.activityPopup?.highlighted(in: list)?.pane.id == "build")
  #expect(try press("n", 45, .control))
  #expect(ws.activityPopup?.highlighted(in: list)?.pane.id == "review")
  ws.perform("client.list.next")
  #expect(ws.activityPopup?.highlighted(in: list)?.pane.id == "build")
  #expect(try press("x", 40))  // [KeyK] on another keyboard layout
  #expect(ws.activityPopup?.highlighted(in: list)?.pane.id == "review")
  #expect(try !press("a", 0))
  #expect(!ws.sidebar && ws.paletteStep == 1)
  #expect(try press(esc, 53))
  #expect(ws.activityPopup == nil)
  ws.horizontal = false
  ws.sidebar = true
  #expect(try press("p", 35, .command))
  #expect(try press("e", 14))
  #expect(!ws.sidebar)
}

@Test @MainActor func switcherKeyChoosesHighlightedRow() async throws {
  let ws = activityFixture()
  ws.shortcutEdits = []
  ws.local.config = [
    "key_steps": [
      ["op": "bind", "keys": ["j"], "mode": "switcher", "action": "client.list.next"]
    ]
  ]
  var chosen = -1
  ws.perform("session.switch")
  ws.palette?.choices = (0...3).map { index in
    Choice(id: String(index), title: "Session \(index)") { chosen = index }
  }
  let palette = try #require(ws.palette)
  let view = NSHostingView(
    rootView: PaletteView(ws: ws, model: palette).frame(width: 730, height: 460))
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 730, height: 460), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = view
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  view.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(100))
  #expect(ws.handle(try activityKey("j", 38)))
  let held = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 3, windowNumber: 0,
      context: nil, characters: "j", charactersIgnoringModifiers: "j", isARepeat: true, keyCode: 38)
  )
  #expect(ws.handle(held))
  try await Task.sleep(for: .milliseconds(100))
  func input(in parent: NSView) -> NSTextField? {
    if let field = parent as? SearchInput.Field { return field }
    for child in parent.subviews {
      if let field = input(in: child) { return field }
    }
    return nil
  }
  let field = try #require(input(in: view))
  let delegate = try #require(field.delegate as? SearchInput.Coordinator)
  #expect(
    delegate.control(
      field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
  #expect(chosen == 2 && ws.palette == nil)
}
