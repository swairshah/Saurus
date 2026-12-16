import AppKit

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
  static func payload(_ event: NSEvent) -> Object {
    payload(
      code: event.keyCode, flags: event.modifierFlags, text: event.characters ?? "",
      base: base(event), repeats: event.isARepeat)
  }
  static func payload(
    code: UInt16, flags: NSEvent.ModifierFlags, text: String,
    base: String, repeats: Bool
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
    let used = active.filter { ($0 == "shift" || $0 == "alt") && !typed.isEmpty && text != base }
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
  let context: Object
  var delivered = false

  init(_ ws: Workspace, _ pane: Block, _ prefix: [String], _ callback: String?) {
    host = ws.host
    bridge = ws.host.bridge
    localBridge = ws.local.bridge
    session = pane.session
    block = pane.id
    self.prefix = prefix
    self.callback = callback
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
}

// Local Lua may yield during a remote call. Replies can then arrive out of
// order, and key-up often arrives before the response to key-down.
@MainActor final class PendingRemoteKey {
  let press: ForwardedPress
  let payload: Object
  var forward: Bool?
  init(_ press: ForwardedPress, _ payload: Object) {
    self.press = press
    self.payload = payload
  }

  func deliver() {
    guard forward == true, let host = press.destination else { return }
    if payload.text("action") == "release" && !press.delivered { return }
    press.delivered = true
    // The local configuration already had its chance to consume the key.
    // Going through client.key here would run the remote configuration too.
    host.call("block.event", [
      "session_id": press.session, "block_id": press.block,
      "event": ["type": "key", "payload": payload] as Object,
    ])
  }
}

extension Workspace {
  func forwardKey(_ event: NSEvent, prefix: [String], callback: String? = nil) {
    guard let b = block else {
      // A shortcut can create the first session. It has no terminal fallback.
      if let callback {
        var params: Object = [
          "origin": "key", "action": callback,
          "args": ["payload": ForwardedKey.payload(event), "prefix": prefix,
                   "keybinding": keyName(event)] as Object,
        ]
        actionContext(&params, session: host.session?.id, block: nil)
        local.call("client.action", params)
      }
      return
    }
    let press = ForwardedPress(self, b, prefix, callback)
    forwardedPresses[event.keyCode] = press
    sendForwardedKey(event, press)
  }
  private func sendForwardedKey(_ event: NSEvent, _ press: ForwardedPress) {
    guard let target = press.destination else { return }
    var key = ForwardedKey.payload(event)
    if event.type == .keyUp { key["action"] = "release" }
    guard let callback = press.callback, target !== local else {
      // client.key performs callbacks and writes unhandled input atomically
      // on the owning server, including repeats and Kitty key releases.
      var params: Object = [
        "session_id": press.session, "block_id": press.block, "key": key, "prefix": press.prefix,
      ]
      params["servers"] = press.context["servers"]
      target.bridge?.send("client.key", params, id: UUID().uuidString, keyboard: true)
      return
    }
    guard let remote = press.bridge, let bridge = press.localBridge, local.bridge === bridge,
      !press.context.text("server").isEmpty else { return }
    let item = PendingRemoteKey(press, key)
    remote.pendingRemoteKeys[press.block, default: []].append(item)
    remote.holdInput(press.block)
    if event.type == .keyUp {
      item.forward = true
      flushRemoteKeys(press)
      return
    }
    var params = press.context
    params["action"] = callback
    params["origin"] = "key"
    params["args"] = ["payload": key, "prefix": press.prefix, "keybinding": keyName(event)] as Object
    let id = UUID().uuidString
    local.routes[id] = { [weak self] response in
      guard let self else { return }
      if let error = response.object("error").text("message").nonempty { self.show(error) }
      item.forward = response.object("payload")["result"] as? Bool == false
      self.flushRemoteKeys(press)
    }
    bridge.send("client.action", params, id: id)
  }

  private func flushRemoteKeys(_ press: ForwardedPress) {
    guard let remote = press.bridge else { return }
    let block = press.block
    while let item = remote.pendingRemoteKeys[block]?.first, item.forward != nil {
      remote.pendingRemoteKeys[block]?.removeFirst()
      if let bridge = item.press.localBridge, local.bridge === bridge { item.deliver() }
      remote.resumeInput(block, deliver: item.press.destination != nil)
    }
    if remote.pendingRemoteKeys[block]?.isEmpty == true { remote.pendingRemoteKeys[block] = nil }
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
