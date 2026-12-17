import AppKit

extension NSEvent {
  // AppKit sets .function on the arrow and F keys themselves. On a
  // regular key it distinguishes a system shortcut such as Control-Fn-F
  // from a binding for Control-F, even at the same physical position.
  var isFunctionChord: Bool {
    type == .keyDown && modifierFlags.contains(.function) && specialKey == nil
  }
}

// A single logical or physical stroke in the same order as server/key_syntax.go.
// Stored settings, recorder events and server bindings can use different spellings.
struct ShortcutStroke {
  private static let positions: [String: String] = Dictionary(
    uniqueKeysWithValues: ForwardedKey.names.keys.map {
      let key = ForwardedKey.physical($0, flags: [])
      return (key.lowercased(), key)
    })
  private static let order = ["ctrl", "alt", "shift", "cmd"]
  private static let aliases = [
    "control": "ctrl", "option": "alt", "opt": "alt", "command": "cmd", "super": "cmd",
    "meta": "cmd", "win": "cmd", "escape": "esc", "plus": "+", "arrow_left": "left",
    "arrow_right": "right", "arrow_up": "up", "arrow_down": "down", "page_up": "pageup",
    "page_down": "pagedown",
  ]
  let modifiers: [String]
  let base: String
  var name: String { (modifiers + [base]).joined(separator: "+") }

  init?(_ raw: String, forSendKey: Bool = false) {
    var parts = raw.components(separatedBy: "+").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if parts.count >= 2 && parts.suffix(2).allSatisfy(\.isEmpty) {
      parts.replaceSubrange((parts.count - 2)..., with: ["+"])
    }
    var flags = Set<String>()
    var key: String?
    for part in parts {
      let lower = part.lowercased()
      // The Mac Send Key action takes "left" or "[ArrowLeft]". The
      // shortcut editor also understands the server alias "arrow_left".
      if forSendKey && lower.hasPrefix("arrow_") { return nil }
      let normalized = Self.aliases[lower] ?? lower
      if Self.order.contains(normalized) {
        flags.insert(normalized)
      } else {
        guard key == nil, !normalized.isEmpty,
          normalized == ">" || !normalized.contains(">")
        else { return nil }
        key =
          part.hasPrefix("[") && part.hasSuffix("]")
          ? Self.positions[lower] ?? part : normalized
      }
    }
    guard let key else { return nil }
    modifiers = Self.order.filter { flags.contains($0) }
    base = key
  }

  static func normalize(_ key: String) -> String { Self(key)?.name ?? key }

  var spoken: String {
    let labels = [
      "ctrl": "Control", "alt": "Option", "shift": "Shift", "cmd": "Command", "esc": "Escape",
      "pageup": "Page Up", "pagedown": "Page Down", "delete": "Forward Delete",
    ]
    return (modifiers + [base]).map {
      labels[$0]
        ?? ($0.hasPrefix("[") ? $0 : $0.replacingOccurrences(of: "_", with: " ").capitalized)
    }.joined(separator: " ")
  }

  static func spoken(_ key: String) -> String {
    if let single = Self(key) { return single.spoken }
    guard let path = ShortcutSequence.parse(key) else { return key }
    return path.keys.map { Self($0)?.spoken ?? $0 }.joined(
      separator: ", then ")
  }
}

struct ShortcutFilter {
  let query: String
  private let stroke: String?

  init(_ text: String) {
    query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let key = ShortcutStroke(query), !key.modifiers.isEmpty {
      stroke = key.name
    } else {
      stroke = nil
    }
  }

  func matches(_ item: Choice) -> Bool {
    // A key query refers to a current binding. Old shortcut aliases in
    // command descriptions should not resurrect a removed assignment.
    guard stroke == nil else { return false }
    let terms = [item.id, item.title, item.detail, item.keywords].joined(separator: " ")
    return ActionSearch.matches(query.lowercased().split(whereSeparator: \.isWhitespace), in: terms)
  }

  func matches(_ key: String) -> Bool {
    guard !key.isEmpty else { return false }
    if let stroke {
      return key == stroke || key.hasPrefix(stroke + ">")
    }
    return key.localizedCaseInsensitiveContains(query)
      || pretty(key).localizedCaseInsensitiveContains(query)
      || ShortcutStroke.spoken(key).localizedCaseInsensitiveContains(query)
  }
}
