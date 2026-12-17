import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func onlyForwardedLuaKeysClearTheSelection() async throws {
  let ws = activityFixture()
  let h = ws.local
  let bridge = Bridge("")
  h.bridge = bridge
  let id = try #require(ws.block?.id)
  let pane = Surface(id, bridge: bridge, controller: ws.controller)
  h.surfaces[id] = pane
  pane.preferences(ws)
  let window = CursorTestWindow(
    contentRect: NSRect(x: 0, y: 0, width: 500, height: 220), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = NSHostingView(rootView: TerminalSurfaceView(context: pane.state))
  window.orderBack(nil)
  defer { window.orderOut(nil); h.detach("Done") }
  for _ in 0..<150 where pane.state.surfaceSize == nil {
    try await Task.sleep(for: .milliseconds(10))
  }
  let view = try #require(pane.state.attachedPlatformView)
  pane.session.receive("selected text")
  try #require(pane.session.waitForPendingOutput())
  view.selectAll(nil)
  try #require(pane.state.surface?.hasSelection() == true)
  for handled in [true, false] {
    let keys = Set(h.replies.keys)
    let down = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .control,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
    ws.forwardKey(down, prefix: [], callback: "__key_selection")
    let token = try #require(h.replies.keys.first { !keys.contains($0) })
    #expect(pane.state.surface?.hasSelection() == true)
    ws.receive(["type": "response", "id": token, "payload": ["handled": handled]], h)
    #expect(pane.state.surface?.hasSelection() == handled)
  }
}

@Test func scriptedKeyKeepsUnshiftedTextForBothEvents() throws {
  let keys = [
    (" ctrl + shift + X ", "key_x", "x", "shift+ctrl"),
    ("alt+F", "key_f", "f", "alt"),
    ("shift+1", "digit_1", "1", "shift"),
    ("ctrl+ +", "unidentified", "+", "ctrl"),
    ("ctrl+>", "unidentified", ">", "ctrl"),
    ("bracketleft", "bracket_left", "[", ""),
    ("cmd+space", "space", "", "super"),
    ("cmd+ctrl+shift+option+p", "key_p", "", "shift+ctrl+alt+super"),
    ("[KeyP]", "key_p", "", ""),
    ("Alt+[keyC]", "key_c", "", "alt"),
    ("[Digit1]", "digit_1", "", ""),
    ("[Numpad1]", "numpad_1", "", ""),
    ("[IntlYen]", "intl_yen", "", ""),
    ("[ArrowLeft]", "arrow_left", "", ""),
    ("page_up", "page_up", "", ""),
    ("F25", "f25", "", ""),
  ]
  for (stroke, name, text, mods) in keys {
    let key = try #require(ScriptedKey(stroke))
    for action in ["press", "release"] {
      let event = key.payload(action)
      #expect(event.text("action") == action)
      #expect(event.text("key") == name)
      #expect(event.text("text") == text)
      #expect(event.text("mods") == mods)
      #expect(event.text("consumed_mods").isEmpty)
      #expect(event["composing"] as? Bool == false)
      #expect(event["unshifted_codepoint"] as? Int == Int(text.unicodeScalars.first?.value ?? 0))
    }
  }
}

@Test func scriptedKeysRejectInvalidStrokesWithoutChangingEditorAliases() {
  for invalid in [
    "", " ", "?", "ctrl+?", "ctrl+shift", "ctrl+++", "shift+left+right", "a>b", "a b",
    "return", "π", "arrow_up", "f26", "[bad]", "[Help]", "[AudioVolumeUp]", "[arrow_left]",
  ] {
    #expect(ScriptedKey(invalid) == nil, "\(invalid)")
  }
  #expect(ShortcutStroke.normalize("arrow_up") == "up")
}

@Test @MainActor func scriptedKeysKeepTheirPositionWhileAPaneIsMounting() throws {
  let ws = activityFixture()
  let launch = ws.local.holdTerminalInput()
  #expect(!ws.sendPaneKey(["key": "ctrl+"]))
  #expect(ws.sendPaneKey(["key": "ctrl+shift+x"]))
  #expect(!ws.sendPaneKey(["block_id": "closed", "key": "q"]))
  try #require(launch.events.count == 1)
  guard case .named(let key) = launch.events.first else {
    Issue.record("Expected a validated key for the new pane")
    return
  }
  #expect(key.name == "key_x" && key.text == "x" && key.modifiers == "shift+ctrl")
}
