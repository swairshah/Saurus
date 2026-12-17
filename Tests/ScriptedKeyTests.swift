import Testing

@testable import Saurus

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
