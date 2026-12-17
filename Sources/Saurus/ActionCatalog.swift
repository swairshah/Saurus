import Foundation

// Both CLIs use the action schema to decode KEY=VALUE arguments. Keep the
// schema and the checks on a client.perform request in the same place.
extension ClientActions {
  enum Field {
    case text, integer, number, positive, flag
    case choice([String])

    var schema: Object {
      switch self {
      case .text: return ["type": "string"]
      case .integer: return ["type": "integer"]
      case .number: return ["type": "number"]
      case .positive: return ["type": "number", "exclusiveMinimum": 0]
      case .flag: return ["type": "boolean"]
      case .choice(let values): return ["type": "string", "enum": values]
      }
    }

    func accepts(_ args: Object, _ key: String) -> Bool {
      guard let value = args[key] else { return true }
      switch self {
      case .text: return value is String
      case .integer: return ClientActions.integer(args, key) != nil
      case .number: return ClientActions.number(args, key) != nil
      case .positive: return (ClientActions.number(args, key) ?? 0) > 0
      case .flag:
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
      case .choice(let options):
        guard let string = value as? String else { return false }
        return options.contains(string)
      }
    }
  }

  struct Arguments {
    let fields: [String: Field]
    let required: String?
    let adjustment: Bool

    init(_ fields: [String: Field], require: String? = nil, adjustment: Bool = false) {
      self.fields = fields
      self.required = require
      self.adjustment = adjustment
    }

    func schema(for action: String) -> Object {
      var properties = Object()
      for (key, field) in fields {
        var spec = field.schema
        spec["description"] = help(key, action: action)
        properties[key] = spec
      }
      var result: Object = ["type": "object", "properties": properties]
      if let required { result["required"] = [required] }
      if adjustment { result["minProperties"] = 1 }
      return result
    }

    func accepts(_ args: Object) -> Bool {
      if let required, args[required] == nil { return false }
      if adjustment && !fields.keys.contains(where: { args[$0] != nil }) { return false }
      return fields.allSatisfy { key, type in type.accepts(args, key) }
    }

    static let numeric = Arguments(
      ["value": .number, "increase": .integer, "decrease": .integer, "reset": .flag],
      adjustment: true)
    static let string = Arguments(["value": .text], require: "value")
    static let toggle = Arguments(["value": .flag])

    static func setting(_ item: Preference) -> Self {
      switch item.id {
      case CursorStroke.key: return .numeric
      case "terminal.colors.contrast": return .toggle
      case "terminal.advanced_fonts.character_spacing": return .string
      case "interface.toolbar.layout": return Self(["value": .choice(["above", "left", "right"])])
      case "interface.appearance.style": return Self(["value": .choice(["glass", "classic"])])
      case "interface.window.sidebar_swipe":
        return Self(["value": .choice(["swipe", "option_swipe", "off"])])
      case "interface.active_panes.active_border_animation":
        return Self(["value": .choice(["fade", "move", "off"])])
      default:
        if item.toggle { return .toggle }
        if item.limits != nil { return .numeric }
        if !item.options.isEmpty { return Self(["value": .choice(item.options)]) }
        return .string
      }
    }
  }

  static let parameters: [String: Arguments] = {
    let direction = Field.choice(["left", "right", "up", "down"])
    let search = Field.choice(["forward", "backward"])
    let again = Arguments(["direction": .choice(["same", "opposite"])], require: "direction")
    var specs: [String: Arguments] = [
      "client.url.open": Arguments(["url": .text], require: "url"),
      "client.update.set_automation": Arguments(
        ["level": .choice(["notify", "download", "install"])], require: "level"),
      "client.update.set_channel": Arguments(
        ["channel": .choice(["stable", "preview", "snapshot"])], require: "channel"),
      "session.select": Arguments(
        ["session_id": .text, "window_id": .text], require: "session_id"),
      "client.tab.goto": Arguments(["index": .integer], require: "index"),
      "client.tab.move": Arguments(
        ["direction": .choice(["backward", "forward"])], require: "direction"),
      "client.tab.mute": Arguments(["muted": .flag, "window_id": .text]),
      "client.tab.unread": Arguments(["unread": .flag, "window_id": .text, "block_id": .text]),
      "pane.split": Arguments(
        ["direction": .choice(["right", "down", "left", "up", "auto"])], require: "direction"),
      "pane.focus": Arguments(["direction": direction, "wrap": .flag], require: "direction"),
      "pane.move": Arguments(["direction": direction], require: "direction"),
      "pane.resize": Arguments(
        ["direction": direction, "amount": .positive], require: "direction"),
      "pane.copy_mode.move": Arguments(
        ["to": .choice(motions), "count": .integer, "select": .flag], require: "to"),
      "pane.copy_mode.select": Arguments(
        ["mode": .choice(["char", "line", "block"])], require: "mode"),
      "pane.copy_mode.search": Arguments(["direction": search], require: "direction"),
      "pane.copy_mode.find": Arguments(["direction": search, "till": .flag], require: "direction"),
      "pane.copy_mode.find_again": again,
      "pane.copy_mode.search_again": again,
      "pane.copy_mode.count": Arguments(["digit": .integer], require: "digit"),
      "pane.send_key": Arguments(["key": .text], require: "key"),
      "client.scroll.lines": Arguments(["count": .integer], require: "count"),
      "client.scroll.pages": Arguments(["count": .number], require: "count"),
      "client.mode.enter": Arguments(["name": .text, "once": .flag], require: "name"),
      "client.theme.change": Arguments(["name": .text]),
      "client.theme.import": Arguments(["path": .text], require: "path"),
      "client.appearance.switch_mode": Arguments(
        ["mode": .choice(["light", "dark", "toggle"])], require: "mode"),
      "client.setting.themes.light.palette": .string,
      "client.setting.themes.dark.palette": .string,
      "client.setting.terminal.typography.font": .string,
      "client.setting.terminal.typography.size": .numeric,
      "client.setting.terminal.cursor.style": Arguments([
        "value": .choice(["block", "bar", "underline"])
      ]),
    ]
    for action in ["session.collapse", "session.expand", "session.collapse_others"] {
      specs[action] = Arguments(["session_id": .text])
    }
    for action in ["client.host.connect", "client.host.disconnect"] {
      specs[action] = Arguments(["host": .text])
    }
    for state in programStates {
      specs["client.setting.notifications.activity.status_" + state] = Arguments([
        "value": .flag, "dock_badge": .flag, "notifications": .flag, "sound": .flag, "tabs": .flag,
        "sound_name": .choice([
          "attention", "warning", "error", "success", "ready", "loading", "tap",
        ]),
      ])
    }
    for item in preferences { specs[item.action] = .setting(item) }
    return specs
  }()

  static let repeatable: Set<String> = [
    "session.next", "session.previous", "client.tab.next", "client.tab.previous",
    "client.tab.move", "client.tab.move.backward", "client.tab.move.forward",
    "client.tab.move_to_previous_session", "client.tab.move_to_next_session",
    "pane.focus", "pane.focus.left", "pane.focus.right", "pane.focus.up", "pane.focus.down",
    "pane.focus_next", "pane.focus_previous", "client.navigate.back", "client.navigate.forward",
    "pane.move", "pane.move.left", "pane.move.right", "pane.move.up", "pane.move.down",
    "pane.resize",
    "pane.copy_mode.move", "pane.copy_mode.search_again", "pane.copy_mode.find_again",
    "pane.send_key", "client.key.forward", "client.prompt.previous", "client.prompt.next",
    "client.scroll.page_up", "client.scroll.page_down", "client.scroll.lines",
    "client.scroll.pages",
    "client.list.next", "client.list.previous", "client.find.next", "client.find.previous",
    "client.font.increase", "client.font.decrease",
  ]

  static func category(_ name: String) -> String {
    switch name {
    case "client.close": return "Window"
    case "client.key.forward", "client.quick_look": return "Pane"
    case "client.key_hints.show": return "Keys"
    default: break
    }
    switch name.hasPrefix("client.")
      ? name.split(separator: ".").dropFirst().first : name.split(separator: ".").first
    {
    case "setting": return "Settings"
    case "pane", "navigate", "prompt", "scroll": return "Pane"
    case "session": return "Session"
    case "host": return "Host"
    case "tab": return "Tab"
    case "find": return "Find"
    case "window": return "Window"
    case "list", "mode": return "Keys"
    case "font", "sidebar", "tab_style", "toolbar", "pane_header", "theme", "appearance", "config",
      "canvas":
      return "View"
    default: return "App"
    }
  }

  static func descriptor(_ name: String, _ title: String) -> Object {
    var row: Object = ["name": name, "title": title, "kind": "client", "category": category(name)]
    if let entry = ActionSearch.byName[name] {
      if let label = entry.title { row["title"] = label }
      row["keywords"] = entry.keywords
      row["description"] = entry.help
    }
    if let spec = parameters[name] { row["args"] = spec.schema(for: name) }
    if repeatable.contains(name) { row["repeats"] = true }
    return row
  }
}

extension ClientActions.Arguments {
  // Keep the CLI's contextual help alongside the actual argument types.
  // Neither client nor server validation depends on these descriptions.
  func help(_ key: String, action: String) -> String? {
    switch key {
    case "session_id":
      return action == "session.select"
        ? "Server ID of the session to open." : "Session ID. Defaults to the current session."
    case "window_id":
      return action == "session.select"
        ? "Optional tab ID within this session." : "Tab ID. Defaults to the selected tab."
    case "block_id": return "Block ID of the pane whose unread state should change."
    case "muted": return "Set the mute state explicitly or omit this field to toggle it."
    case "unread": return "Set the unread state explicitly or omit this field to toggle it."
    case "host": return "Saved host label or ID. Leave out to choose from a list."
    case "index": return "One-based tab position in the sidebar. Use -1 for the final tab."
    case "amount": return "Move the split divider by this percentage. Defaults to 5."
    case "wrap": return "At a pane edge, continue from the other side. Enabled by default."
    case "key": return "Key binding to send, such as ctrl+u."
    case "select": return "Start selecting text at the current cursor before moving."
    case "till": return "Stop just before reaching the character."
    case "digit": return "A digit from 0 to 9 to add to the pending repeat count."
    case "count":
      switch action {
      case "client.scroll.lines": return "Number of rows. A negative count scrolls toward older text."
      case "client.scroll.pages": return "Number of pages. Use -0.5 to go back half a page."
      default: return "Repeat the motion this many times. Defaults to the pending count or one."
      }
    case "name":
      return action == "client.mode.enter"
        ? "Name of a shortcut mode from the Lua configuration."
        : "Theme name, ID or partial match. Omit to open the theme picker."
    case "once": return "Leave the mode after the next matching shortcut."
    case "url": return "Complete URL including its scheme."
    case "path": return "Local path to a Ghostty theme or iTerm color file."
    case "mode" where action == "client.appearance.switch_mode":
      return "Choose light or dark, or switch to the opposite appearance."
    case "level": return "Notify, download or install when a new release is available."
    case "channel": return "Release channel to use when checking for updates."
    case "dock_badge": return "Count this state toward the Dock badge."
    case "tabs": return "Show this state in the tab list."
    case "notifications": return "Allow macOS notifications for this state."
    case "sound": return "Play an alert for this state."
    case "sound_name": return "Alert sound to use for this state."
    case "reset": return "Set to true to restore the default."
    case "increase": return "Number of steps to add to the current value."
    case "decrease": return "Number of steps to subtract from the current value."
    case "value":
      if fields["sound_name"] != nil {
        return "Enable or disable all channels for this state. An empty request toggles them."
      }
      switch fields[key] {
      case .flag: return "Set to true or false. Omit to toggle."
      case .choice: return "Select one option. Omit to cycle to the next one."
      case .number: return "Set a numeric value within the range allowed by Settings."
      default: return "Text to use for this setting."
      }
    default: return nil
    }
  }
}
