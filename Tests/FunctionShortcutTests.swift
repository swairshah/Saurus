import AppKit
import Testing

@testable import Saurus

@MainActor private final class FillAction: NSObject {
  var count = 0
  @objc func fill(_ sender: Any?) { count += 1 }
}

@Test @MainActor func functionMenuShortcut() throws {
  let ws = activityFixture()
  ws.shortcutEdits = []
  ws.local.config = ["bindings": [
    "ctrl+f": ["action": "client.sidebar.toggle"],
    "ctrl+[KeyF]": ["action": "client.sidebar.toggle"],
    "f1": ["action": "client.sidebar.toggle"],
    "ctrl+left": ["action": "client.sidebar.toggle"],
  ]]
  let menu = NSMenu(title: "Window")
  let target = FillAction()
  let fill = menu.addItem(withTitle: "Fill", action: #selector(FillAction.fill(_:)), keyEquivalent: "f")
  fill.keyEquivalentModifierMask = [.control, .function]
  fill.target = target
  let event = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [.function, .control],
    timestamp: 2, windowNumber: 0, context: nil, characters: "\u{6}",
    charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
  let pane = AccessibleTerminal(frame: .zero)
  // Model the local event monitor, first responder and Window menu in order.
  if !ws.handle(event) && !pane.performKeyEquivalent(with: event) {
    #expect(menu.performKeyEquivalent(with: event))
  }
  #expect(target.count == 1)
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
