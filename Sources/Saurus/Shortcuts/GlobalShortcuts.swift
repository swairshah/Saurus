import AppKit
import Carbon.HIToolbox

// Register only the two keys the user explicitly assigns. No keyboard
// monitor or Accessibility permission is needed for a Carbon hot key.
@MainActor
final class GlobalShortcuts {
  static let shared = GlobalShortcuts()
  nonisolated static let actions = ["client.visibility.toggle", "client.quick_terminal.toggle"]
  private var registered: [String: EventHotKeyRef] = [:]
  private var tokens: [String: String] = [:]
  private var handler: EventHandlerRef?
  static func keyCode(_ key: String) -> (UInt32, UInt32)? {
    let chars: [String: UInt32] = [
      "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
      "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
      "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
      "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40,
      ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49,
      "`": 50, "backspace": 51, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126,
      "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    ]
    guard let stroke = ShortcutStroke(key) else { return nil }
    let special = ForwardedKey.names.first { $0.value == stroke.base }?.key
    guard let code = chars[stroke.base] ?? special.map(UInt32.init) else { return nil }
    var mask: UInt32 = 0
    for mod in stroke.modifiers {
      switch mod {
      case "cmd": mask |= UInt32(cmdKey)
      case "alt": mask |= UInt32(optionKey)
      case "ctrl": mask |= UInt32(controlKey)
      case "shift": mask |= UInt32(shiftKey)
      default: return nil
      }
    }
    return mask != 0 ? (code, mask) : nil
  }
  func load(_ shortcuts: [String: String]) {
    for action in Self.actions { _ = apply(action, shortcuts[action]) }
  }
  func apply(_ action: String, _ key: String?) -> Bool {
    guard let index = Self.actions.firstIndex(of: action), tokens[action] != key else {
      return true
    }
    var replacement: EventHotKeyRef?
    if let key {
      guard let (code, flags) = Self.keyCode(key) else { return false }
      if handler == nil {
        var event = EventTypeSpec(
          eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
          GetApplicationEventTarget(),
          { _, event, _ in
            var key = EventHotKeyID()
            guard
              GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
              key.signature == 0x5341_5552
            else { return OSStatus(eventNotHandledErr) }
            let n = key.id
            DispatchQueue.main.async {
              if n == 0 {
                AppPresence.shared.toggle()
              } else if n == 1 {
                AppPresence.shared.quick()
              }
            }
            return noErr
          }, 1, &event, nil, &handler)
        guard status == noErr else { return false }
      }
      let id = EventHotKeyID(signature: 0x5341_5552, id: UInt32(index))
      guard
        RegisterEventHotKey(code, flags, id, GetApplicationEventTarget(), 0, &replacement) == noErr
      else { return false }
    }
    if let old = registered[action] { UnregisterEventHotKey(old) }
    registered[action] = replacement
    tokens[action] = key
    return true
  }
}
