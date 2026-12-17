import Foundation

// The Mac pane.send_key action sends two client.key events. A logical
// key carries its unshifted character on both events. A hardware position
// or Command chord carries no text, even on a US keyboard.
struct ScriptedKey {
  private static let logical: [String: String] = {
    var keys = [
      "esc": "escape", "left": "arrow_left", "right": "arrow_right", "up": "arrow_up",
      "down": "arrow_down", "pageup": "page_up", "pagedown": "page_down",
      " ": "space", "+": "unidentified", ">": "unidentified",
      "`": "backquote", "\\": "backslash", "[": "bracket_left", "]": "bracket_right",
      ",": "comma", "=": "equal", "-": "minus", ".": "period", "'": "quote",
      ";": "semicolon", "/": "slash",
    ]
    for name in ["enter", "tab", "backspace", "delete", "end", "home", "insert"] {
      keys[name] = name
    }
    for letter in "abcdefghijklmnopqrstuvwxyz" { keys[String(letter)] = "key_\(letter)" }
    for digit in 0...9 { keys[String(digit)] = "digit_\(digit)" }
    for number in 1...25 { keys["f\(number)"] = "f\(number)" }
    return keys
  }()

  private static let positions: [String: String] = {
    var names = Set(logical.values)
    names.remove("unidentified")
    names.formUnion([
      "intl_backslash", "intl_ro", "intl_yen", "caps_lock", "pause", "numpad_add", "numpad_comma",
      "numpad_decimal", "numpad_divide", "numpad_enter", "numpad_equal", "numpad_multiply",
      "numpad_subtract",
    ])
    for digit in 0...9 { names.insert("numpad_\(digit)") }
    return Dictionary(uniqueKeysWithValues: names.map { ("[" + $0.filter { $0 != "_" } + "]", $0) })
  }()

  // Display physical bindings using the same key names as logical ones.
  // Never substitute that name in the binding itself or on the wire.
  private static let labels = Dictionary(uniqueKeysWithValues: logical.compactMap { key, position in
    position == "unidentified" ? nil : (position, key == " " ? "space" : key)
  })

  static func positionLabel(_ key: String) -> String? {
    guard key.hasPrefix("["), key.hasSuffix("]"), let name = positions[key.lowercased()]
    else { return nil }
    if name.hasPrefix("f"), Int(name.dropFirst()) != nil { return name.uppercased() }
    return labels[name] ?? String(key.dropFirst().dropLast())
  }

  let name, text, modifiers: String

  init?(_ raw: String) {
    guard let stroke = ShortcutStroke(raw, forSendKey: true) else { return nil }
    let aliases = ["space": " ", "bracketleft": "[", "bracketright": "]"]
    let base = aliases[stroke.base] ?? stroke.base
    if let position = Self.positions[base.lowercased()] {
      name = position
      text = ""
    } else if let symbol = Self.logical[base] {
      name = symbol
      text = base.count == 1 && !stroke.modifiers.contains("cmd") ? base : ""
    } else {
      return nil
    }
    modifiers = ["shift", "ctrl", "alt", "cmd"].filter(stroke.modifiers.contains)
      .map { $0 == "cmd" ? "super" : $0 }.joined(separator: "+")
  }

  func payload(_ action: String) -> Object {
    [
      "key": name, "action": action, "text": text, "mods": modifiers,
      "unshifted_codepoint": Int(text.unicodeScalars.first?.value ?? 0),
      "consumed_mods": "", "composing": false,
    ]
  }

  func send(on bridge: Bridge, session: String, block: String) {
    for action in ["press", "release"] {
      bridge.send("client.key", [
        "session_id": session, "block_id": block, "key": payload(action),
      ], id: UUID().uuidString, keyboard: true)
    }
  }
}

extension Host {
  @discardableResult
  func sendScriptedKey(_ key: ScriptedKey, to id: String, afterNativeInput surface: Surface? = nil) -> Bool {
    guard let bridge, !id.isEmpty, !closingBlocks.contains(id) else { return false }
    let pane = block?.id == id ? block : sessions.lazy.flatMap(\.tabs).flatMap(\.blocks)
      .first { $0.id == id }
    guard let pane, !pane.session.isEmpty, !pane.onboarding, !pane.exited else { return false }
    if let surface {
      guard surface.output.enqueue(key, session: pane.session, via: surface.state) else { return false }
    } else {
      key.send(on: bridge, session: pane.session, block: id)
    }
    surfaces[id]?.sentTerminalKey()
    return true
  }
}

extension Workspace {
  @discardableResult
  func sendPaneKey(_ args: Object) -> Bool {
    guard let key = ScriptedKey(args.text("key")) else { return false }
    let target = args.text("block_id").nonempty
    if let launch = host.terminalLaunch, target == nil {
      launch.send(key)
      return true
    }
    guard let id = target ?? block?.id else { return false }
    return host.sendScriptedKey(key, to: id)
  }
}
