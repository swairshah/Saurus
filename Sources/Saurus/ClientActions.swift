import Foundation

// These operations take parameters or need a specific context. Advertising them
// to client.perform should not add empty or destructive calls to the palette.
enum ClientActions {
  static let contextual: [String: String] = [
    "client.close": "Close",
    "client.url.open": "Open URL",
    "session.select": "Go to Session",
    "client.tab.goto": "Go to Tab",
    "client.tab.move": "Move Tab",
    "pane.split": "Split Pane",
    "pane.focus": "Focus Pane",
    "pane.move": "Move Pane",
    "pane.resize": "Resize Pane",
    "pane.send_key": "Send Key",
    "client.key.forward": "Send Key to Server",
    "pane.copy_mode.exit": "Exit Copy Mode",
    "pane.copy_mode.move": "Move Copy Mode Cursor",
    "pane.copy_mode.select": "Select in Copy Mode",
    "pane.copy_mode.swap_ends": "Swap Copy Mode Selection Ends",
    "pane.copy_mode.yank": "Yank Copy Mode Selection",
    "pane.copy_mode.copy_to_line_end": "Yank to End of Line in Copy Mode",
    "pane.copy_mode.search": "Search in Copy Mode",
    "pane.copy_mode.search_again": "Repeat Copy Mode Search",
    "pane.copy_mode.find": "Find Character in Copy Mode",
    "pane.copy_mode.find_again": "Repeat Copy Mode Character Find",
    "pane.copy_mode.count": "Type Copy Mode Count",
    "client.scroll.lines": "Scroll by Lines",
    "client.scroll.pages": "Scroll by Pages",
    "client.mode.enter": "Enter Mode",
    "client.mode.exit": "Exit Mode",
    "client.mode.exit_all": "Exit All Modes",
    "client.list.next": "Highlight Next List Row",
    "client.list.previous": "Highlight Previous List Row",
    "client.setting.terminal.typography.font": "Terminal Font",
    "client.setting.terminal.typography.size": "Terminal Font Size",
    "client.setting.terminal.cursor.style": "Cursor Style",
  ]
  static let motions = [
    "left", "right", "up", "down", "word_forward", "word_backward", "word_end",
    "big_word_forward", "big_word_backward", "big_word_end", "line_start", "line_first_non_blank",
    "line_end", "screen_top", "screen_middle", "screen_bottom", "half_page_up",
    "half_page_down", "page_up", "page_down", "scroll_up", "scroll_down", "history_top",
    "history_bottom", "paragraph_backward", "paragraph_forward",
  ]
  static func number(_ a: Object, _ key: String) -> Double? {
    guard let n = a[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
      n.doubleValue.isFinite
    else { return nil }
    return n.doubleValue
  }
  static func integer(_ a: Object, _ key: String) -> Int? {
    number(a, key).flatMap(Int.init(exactly:))
  }
  static func spacing(_ value: String) -> (amount: Int, unit: String?)? {
    let text = value.trimmingCharacters(in: .whitespaces).lowercased()
    let unit = ["px", "%"].first { text.hasSuffix($0) }
    let digits = text.dropLast(unit?.count ?? 0).trimmingCharacters(in: .whitespaces)
    guard let amount = Int(digits) else { return nil }
    return (amount, unit)
  }
  static func accepts(_ name: String, _ a: Object) -> Bool {
    // Keep the Saurus-only bottom toolbar and the original System alias
    // available to existing callers of these two settings.
    if name == "client.setting.interface.toolbar.layout", a.text("value") == "below" { return true }
    if name == "client.setting.interface.appearance.scheme", a.text("value") == "system" {
      return true
    }
    guard parameters[name]?.accepts(a) != false else { return false }
    switch name {
    case "client.url.open": return !a.text("url").isEmpty
    case "session.select": return !a.text("session_id").isEmpty
    case "client.tab.goto":
      guard let i = integer(a, "index") else { return false }
      return i == -1 || i > 0
    case "pane.copy_mode.count": return (0...9).contains(integer(a, "digit") ?? -1)
    case "client.theme.import": return !a.text("path").isEmpty
    case "client.setting.terminal.advanced_fonts.character_spacing":
      return spacing(a.text("value")) != nil
    case "client.setting.terminal.typography.font": return !a.text("value").isEmpty
    case "client.setting.terminal.typography.size": return fontSize(TerminalTypography.defaultSize, a) != nil
    default: return true
    }
  }
  static func fontSize(_ current: Double, _ a: Object) -> Double? {
    var result = a["reset"] as? Bool == true ? TerminalTypography.defaultSize : number(a, "value")
    for key in ["increase", "decrease"] where a[key] != nil {
      guard let n = integer(a, key) else { return nil }
      let amount = Double(n) * TerminalTypography.sizeStep
      result = (result ?? current) + (key == "increase" ? amount : -amount)
    }
    return result.map(TerminalTypography.size)
  }
  static func tabIndex(_ requested: Int, count: Int) -> Int? {
    if count > 0 && requested == -1 { return count - 1 }
    return requested > 0 && requested <= count ? requested - 1 : nil
  }
  static func pageLines(_ pages: Double, rows: Int) -> Int {
    guard pages.isFinite && rows > 0 else { return 0 }
    return Int(min(1_000_000, max(-1_000_000, (pages * Double(rows)).rounded())))
  }
}

extension Workspace {
  // Registration is stable for Lua and the shortcut editor. Availability
  // depends on the live window and can change after a command was listed.
  func commandAvailable(_ action: String, args: Object? = nil) -> Bool {
    if let command = HostCommand(rawValue: action) {
      return !command.candidates(in: self, target: args?["host"] as? String).isEmpty
    }
    if action.hasPrefix("pane.copy_mode.") {
      switch action {
      case "pane.copy_mode.enter": return copyBuffer == nil && block?.plugin == false
      case "pane.copy_mode.swap_ends": return copyBuffer?.anchor != nil
      case "pane.copy_mode.search_again": return copyBuffer?.query.isEmpty == false
      default: return copyBuffer != nil
      }
    }
    switch action {
    case "client.navigate.forward", "client.navigate.back":
      return !paneNavigation.choices(
        forward: action == "client.navigate.forward", live: Set(navigationTargets.keys)
      ).isEmpty
    case "session.next", "session.previous":
      return sidebarSessions(on: host).count > 1
    case "session.collapse_others":
      return sidebarHosts.contains { h in
        h.connected && sidebarSessions(on: h).contains { h !== host || $0.id != host.session?.id }
      }
    case "client.tab.next", "client.tab.previous":
      let tabs = tabOrder
      return tabs.contains { $0.0 !== host || $0.1.id != tab?.id }
    case "client.tab.goto":
      guard let args, let index = ClientActions.integer(args, "index") else { return false }
      return ClientActions.tabIndex(index, count: tabOrder.count) != nil
    case "client.tab.move_to_previous_session", "client.tab.move_to_next_session":
      return tab != nil && sidebarSessions(on: host).count > 1
    case "client.tab.close_others", "client.tab.move.backward", "client.tab.move.forward",
      "client.tab.move":
      guard let session = host.session, tab != nil else { return false }
      if args == nil, let range = tabSelection, range.matches(host) {
        return session.tabs.count > range.ids.count
      }
      return session.tabs.count > 1
    case "client.list.next", "client.list.previous":
      // A background window can retain its palette. Only the key window
      // owns the highlighted row for client.perform.
      guard window?.isKeyWindow == true else { return false }
      return palette?.listMode != nil || palette?.pathPicker != nil || activityPopup != nil
        || palette?.choices.isEmpty == false
    case "client.notice.dismiss": return !notice.isEmpty
    case "client.find.next", "client.find.previous": return findPanel != nil
    case "client.key.forward": return false // Only the key handler has the original event.
    case "client.key_hints.show": return !sequence.isEmpty
    case "client.mode.exit", "client.mode.exit_all": return !modes.isEmpty
    case "client.host.forward_port": return host !== local && host.connected
    case "client.host.close_port_forward": return !PortForwards.shared.items.isEmpty
    default: return true
    }
  }
}
