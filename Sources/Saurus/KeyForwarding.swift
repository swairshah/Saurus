import AppKit
import Carbon.HIToolbox

// Lua bindings bypass the Ghostty view's keyDown handler. Use the same
// Option setting for both paths, including Ghostty's layout-based default.
enum TerminalOptionKey: String, CaseIterable {
  case automatic
  case compose = "composes_characters"
  case alt = "sends_alt"
  case left = "left_sends_alt"
  case right = "right_sends_alt"

  static let key = "terminal.keyboard.option"
  var ghosttyValue: String? {
    switch self {
    case .automatic: nil
    case .compose: "false"
    case .alt: "true"
    case .left: "left"
    case .right: "right"
    }
  }

  @MainActor static var layoutID: String? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
    else { return nil }
    return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
  }

  func sendsAlt(_ flags: NSEvent.ModifierFlags, layout: @autoclosure () -> String?) -> Bool {
    guard flags.contains(.option) else { return false }
    let right = flags.contains(.init(rawValue: UInt(NX_DEVICERALTKEYMASK)))
    switch self {
    case .automatic:
      // Match libghostty's input/keyboard.zig. Other layouts may need
      // Option to type regular punctuation such as brackets or @.
      let id = layout()
      return id == "com.apple.keylayout.US" || id == "com.apple.keylayout.USInternational"
    case .compose: return false
    case .alt: return true
    case .left: return !right
    case .right: return right
    }
  }
}

// client.key carries both a hardware position (independent of the selected
// keyboard layout) and the unshifted character used by logical Lua bindings.
enum ForwardedKey {
  static let names: [UInt16: String] = {
    var codes: [UInt16: String] = [
      10: "intl_backslash", 24: "equal", 27: "minus", 30: "bracket_right",
      33: "bracket_left", 36: "enter", 39: "quote", 41: "semicolon", 42: "backslash",
      43: "comma", 44: "slash", 47: "period", 48: "tab", 49: "space", 50: "backquote",
      51: "backspace", 53: "escape", 65: "numpad_decimal", 67: "numpad_multiply",
      69: "numpad_add", 71: "numpad_clear", 75: "numpad_divide", 76: "numpad_enter",
      78: "numpad_subtract", 81: "numpad_equal", 114: "help", 115: "home", 116: "page_up",
      117: "delete", 119: "end", 121: "page_down", 123: "arrow_left", 124: "arrow_right",
      125: "arrow_down", 126: "arrow_up",
    ]
    let letters: [UInt16] = [
      0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
    ]
    let digits: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
    let pad: [UInt16] = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
    let functions: [UInt16] = [
      122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
    for (code, letter) in zip(letters, "abcdefghijklmnopqrstuvwxyz") {
      codes[code] = "key_\(letter)"
    }
    for (i, code) in digits.enumerated() { codes[code] = "digit_\(i)" }
    for (i, code) in pad.enumerated() { codes[code] = "numpad_\(i)" }
    for (i, code) in functions.enumerated() { codes[code] = "f\(i+1)" }
    return codes
  }()
  static func modifierName(_ flags: NSEvent.ModifierFlags) -> String {
    let mods: [(NSEvent.ModifierFlags, String)] = [
      (.control, "ctrl+"), (.option, "alt+"), (.shift, "shift+"), (.command, "cmd+"),
    ]
    return mods.compactMap { flags.contains($0.0) ? $0.1 : nil }.joined()
  }
  static func physical(_ code: UInt16, flags: NSEvent.ModifierFlags) -> String {
    guard let name = names[code] else { return "" }
    let position = name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }
      .joined()
    return modifierName(flags) + "[" + position + "]"
  }
  static func logical(_ code: UInt16, base: String, flags: NSEvent.ModifierFlags) -> String {
    let named: [UInt16: String] = [
      36: "enter", 76: "enter", 53: "escape", 48: "tab", 49: "space", 51: "backspace",
      123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end", 116: "pageup",
      121: "pagedown", 117: "delete", 114: "help",
    ]
    let raw = names[code] ?? ""
    let key: String
    if let value = named[code] {
      key = value
    } else if raw.hasPrefix("f") || raw.hasPrefix("numpad_") {
      key = raw
    } else if !base.isEmpty {
      key = base.lowercased()
    } else if raw.hasPrefix("key_") || raw.hasPrefix("digit_") {
      key = String(raw.suffix(1))
    } else {
      key = raw
    }
    return modifierName(flags) + key
  }
  static func base(_ event: NSEvent) -> String {
    event.characters(byApplyingModifiers: [])?.nonempty ?? event.charactersIgnoringModifiers ?? ""
  }
  static func payload(_ event: NSEvent, optionAsAlt: Bool) -> Object {
    let flags = event.modifierFlags
    // Re-translate with Shift and Caps Lock intact. Keep the physical
    // modifiers on the wire so Lua still matches the original chord.
    let text = optionAsAlt && flags.contains(.option)
      ? event.characters(byApplyingModifiers: flags.subtracting(.option)) : event.characters
    var key = payload(
      code: event.keyCode, flags: flags, text: text ?? "",
      base: base(event), repeats: event.isARepeat, optionAsAlt: optionAsAlt)
    if event.type == .keyUp {
      key["action"] = "release"
      // A Kitty release identifies the key without a shifted character.
      // Both servers need the composed text to recognize consumed Option.
      if optionAsAlt || !flags.contains(.option) { key["text"] = "" }
    }
    return key
  }
  static func payload(
    code: UInt16, flags: NSEvent.ModifierFlags, text: String,
    base: String, repeats: Bool, optionAsAlt: Bool = false
  ) -> Object {
    let modifiers: [(NSEvent.ModifierFlags, String)] = [
      (.shift, "shift"), (.control, "ctrl"), (.option, "alt"), (.command, "super"),
      (.capsLock, "caps_lock"),
    ]
    let active = modifiers.filter { flags.contains($0.0) }.map(\.1)
    let printable = { (value: String) in
      !value.isEmpty
        && value.unicodeScalars.allSatisfy {
          !CharacterSet.controlCharacters.contains($0) && !(0xf700...0xf8ff).contains($0.value)
        }
    }
    let typed = flags.intersection([.command, .control]).isEmpty && printable(text) ? text : ""
    let used = active.filter {
      !typed.isEmpty && (($0 == "shift" && text != base) || ($0 == "alt" && !optionAsAlt))
    }
    let point = printable(base) ? base.unicodeScalars.first?.value ?? 0 : 0
    return [
      "key": names[code] ?? "unidentified", "action": repeats ? "repeat" : "press",
      "text": typed, "unshifted_codepoint": Int(point), "mods": active.joined(separator: "+"),
      "consumed_mods": used.joined(separator: "+"), "composing": false,
    ]
  }
}

// Keep the original prefix, pane and connection for the lifetime of a key.
// The focused tab may already have changed by the time Lua returns.
@MainActor final class ForwardedPress {
  weak var host: Host?
  weak var bridge: Bridge?
  weak var localBridge: Bridge?
  let session, block: String
  let prefix: [String]
  let callback: String?
  let optionAsAlt: Bool
  let context: Object
  var delivered = false

  init(_ ws: Workspace, _ pane: Block, _ prefix: [String], _ callback: String?, optionAsAlt: Bool) {
    host = ws.host
    bridge = ws.host.bridge
    localBridge = ws.local.bridge
    session = pane.session
    block = pane.id
    self.prefix = prefix
    self.callback = callback
    self.optionAsAlt = optionAsAlt
    var params: Object = [:]
    if callback != nil { ws.actionContext(&params, session: session, block: block) }
    context = params
  }

  var destination: Host? {
    guard let host, let bridge, host.bridge === bridge, !host.closingBlocks.contains(block),
      host.sessions.contains(where: {
        $0.id == session
          && $0.tabs.contains(where: { $0.blocks.contains(where: { $0.id == block }) })
      })
    else { return nil }
    return host
  }

  func deliver(_ payload: Object) {
    guard let host = destination else { return }
    if payload.text("action") == "release" && !delivered { return }
    delivered = true
    // The local configuration already had its chance to consume the key.
    // Going through client.key here would run the remote configuration too.
    host.call("block.event", [
      "session_id": session, "block_id": block,
      "event": ["type": "key", "payload": payload] as Object,
    ])
    if payload.text("action") != "release" { host.surfaces[block]?.sentTerminalKey() }
  }
}

extension Workspace {
  var terminalOptionKey: TerminalOptionKey {
    prefs[TerminalOptionKey.key].flatMap(TerminalOptionKey.init(rawValue:)) ?? .automatic
  }

  func forwardKey(_ event: NSEvent, prefix: [String], callback: String? = nil) {
    let optionAsAlt = terminalOptionKey.sendsAlt(event.modifierFlags, layout: TerminalOptionKey.layoutID)
    guard let b = block else {
      // A shortcut can create the first session. It has no terminal fallback.
      if let callback {
        var params: Object = [
          "origin": "key", "action": callback,
          "args": ["payload": ForwardedKey.payload(event, optionAsAlt: optionAsAlt), "prefix": prefix,
                   "keybinding": keyName(event)] as Object,
        ]
        actionContext(&params, session: host.session?.id, block: nil)
        local.call("client.action", params)
      }
      return
    }
    let press = ForwardedPress(self, b, prefix, callback, optionAsAlt: optionAsAlt)
    forwardedPresses[event.keyCode] = press
    sendForwardedKey(event, press)
  }
  private func sendForwardedKey(_ event: NSEvent, _ press: ForwardedPress) {
    guard let target = press.destination else { return }
    let key = ForwardedKey.payload(event, optionAsAlt: press.optionAsAlt)
    guard let callback = press.callback, target !== local else {
      // client.key performs callbacks and writes unhandled input atomically
      // on the owning server, including repeats and Kitty key releases.
      var params: Object = [
        "session_id": press.session, "block_id": press.block, "key": key, "prefix": press.prefix,
      ]
      params["servers"] = press.context["servers"]
      let token = UUID().uuidString
      if event.type == .keyDown, let pane = target.surfaces[press.block] {
        if press.callback == nil {
          pane.sentTerminalKey()
        } else {
          // A local Lua callback can consume the chord without typing.
          target.replies[token] = { [weak pane] result in
            if result["handled"] as? Bool == false { pane?.sentTerminalKey() }
          }
        }
      }
      target.bridge?.send("client.key", params, id: token, keyboard: true)
      return
    }
    guard let remote = press.bridge, let bridge = press.localBridge, local.bridge === bridge,
      !press.context.text("server").isEmpty else { return }
    // Local Lua may yield. The reply for a repeat or release can precede
    // the press, and all three can be waiting behind an image paste.
    let input = remote.holdInput(press.block)
    let resolve: (Bool) -> Void = { [weak self] forward in
      input.runInOrder { [weak self] step in
        if forward, let local = press.localBridge, self?.local.bridge === local {
          press.deliver(key)
        }
        step.finish(deliver: press.destination != nil)
      }
    }
    if event.type == .keyUp {
      resolve(true)
      return
    }
    var params = press.context
    params["action"] = callback
    params["origin"] = "key"
    params["args"] = ["payload": key, "prefix": press.prefix, "keybinding": keyName(event)] as Object
    let id = UUID().uuidString
    local.routes[id] = { [weak self] response in
      if let error = response.object("error").text("message").nonempty { self?.show(error) }
      resolve(response.object("payload")["result"] as? Bool == false)
    }
    bridge.send("client.action", params, id: id)
  }

  func repeatForwardedKey(_ event: NSEvent) -> Bool {
    if !event.isARepeat {
      forwardedPresses.removeValue(forKey: event.keyCode)
      return false
    }
    guard let press = forwardedPresses[event.keyCode] else { return false }
    if press.host === host && press.block == block?.id { sendForwardedKey(event, press) }
    return true
  }
  func releaseForwardedKey(_ event: NSEvent) -> Bool {
    nonRepeatingPresses.remove(event.keyCode)
    guard let press = forwardedPresses.removeValue(forKey: event.keyCode) else { return false }
    sendForwardedKey(event, press)
    return true
  }
}
