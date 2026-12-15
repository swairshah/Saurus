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
  private static let motions: Set<String> = [
    "left", "right", "up", "down", "word_forward", "word_backward", "word_end",
    "big_word_forward", "big_word_backward", "big_word_end", "line_start", "line_end",
    "line_first_non_blank", "screen_top", "screen_middle", "screen_bottom", "half_page_up",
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
  static func accepts(_ name: String, _ a: Object) -> Bool {
    let dir = a.text("direction")
    switch name {
    case "client.update.set_channel": return ReleaseChannel(rawValue: a.text("channel")) != nil
    case "client.update.set_automation": return UpdateAutomation(rawValue: a.text("level")) != nil
    case "client.url.open": return !a.text("url").isEmpty
    case "session.select": return !a.text("session_id").isEmpty
    case "client.tab.goto":
      guard let i = integer(a, "index") else { return false }
      return i == -1 || i > 0
    case "client.tab.move", "pane.copy_mode.search", "pane.copy_mode.find":
      return ["backward", "forward"].contains(dir)
    case "pane.copy_mode.find_again", "pane.copy_mode.search_again":
      return ["same", "opposite"].contains(dir)
    case "pane.split", "pane.focus", "pane.move", "pane.resize":
      if dir == "auto" { return name == "pane.split" }
      if name == "pane.resize", a["amount"] != nil, (number(a, "amount") ?? 0) <= 0 { return false }
      return ["left", "right", "up", "down"].contains(dir)
    case "pane.send_key": return !a.text("key").isEmpty
    case "pane.copy_mode.move":
      return motions.contains(a.text("to")) && (a["count"] == nil || integer(a, "count") != nil)
    case "pane.copy_mode.select": return ["char", "line", "block"].contains(a.text("mode"))
    case "pane.copy_mode.count": return (0...9).contains(integer(a, "digit") ?? -1)
    case "client.scroll.lines": return integer(a, "count") != nil
    case "client.scroll.pages": return number(a, "count") != nil
    case "client.mode.enter": return !a.text("name").isEmpty
    case "client.setting.terminal.typography.font": return !a.text("value").isEmpty
    case "client.setting.terminal.typography.size": return fontSize(22, a) != nil
    case "client.setting.terminal.cursor.style":
      return a["value"] == nil || ["block", "underline", "bar"].contains(a.text("value"))
    default: return true
    }
  }
  static func fontSize(_ current: Double, _ a: Object) -> Double? {
    var result = a["reset"] as? Bool == true ? 22.0 : number(a, "value")
    for key in ["increase", "decrease"] where a[key] != nil {
      guard let n = integer(a, key), n >= 0 else { return nil }
      result = (result ?? current) + Double(n) * (key == "increase" ? 1 : -1)
    }
    return result.map { min(72, max(7, $0)) }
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
