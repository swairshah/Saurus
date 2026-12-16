import Foundation

// Each shortcut represents an action and its arguments. Settings can therefore
// rebind a single motion without replacing every pane.copy_mode.move binding.
struct CopyShortcut {
  let id: String
  let title: String
  let keys: [String]
  let action: String
  let args: Object

  init(_ id: String, _ title: String, _ keys: [String], _ name: String, _ args: Object = [:]) {
    self.id = "copy/" + id
    self.title = title
    self.keys = keys
    action = "pane.copy_mode." + name
    self.args = args
  }

  static let all: [CopyShortcut] = {
    var result = [CopyShortcut("exit", "Exit Copy Mode", ["esc", "q", "ctrl+c"], "exit")]
    func motion(_ to: String, _ title: String, _ keys: String..., select: String? = nil) {
      result.append(CopyShortcut(to, title, keys, "move", ["to": to]))
      if let select {
        let selectKeys = select.components(separatedBy: " ")
        result.append(
          CopyShortcut(
            "select_" + to, "Select · " + title, selectKeys, "move",
            ["to": to, "select": true]))
      }
    }
    motion("left", "Move Left", "h", "left", select: "shift+left")
    motion("right", "Move Right", "l", "right", select: "shift+right")
    motion("up", "Move Up", "k", "up", select: "shift+up shift+k")
    motion("down", "Move Down", "j", "down", select: "shift+down shift+j")
    motion("word_forward", "Next Word", "w", select: "alt+shift+right")
    motion("word_backward", "Previous Word", "b", select: "alt+shift+left")
    motion("word_end", "End of Word", "e")
    motion("big_word_forward", "Next Space-Delimited Word", "shift+w")
    motion("big_word_backward", "Previous Space-Delimited Word", "shift+b")
    motion("big_word_end", "End of Space-Delimited Word", "shift+e")
    motion("line_start", "Start of Line", "0", "home", select: "shift+cmd+left shift+home")
    motion("line_end", "End of Line", "shift+4", "end", select: "shift+cmd+right shift+end")
    motion("line_first_non_blank", "First Nonblank Character", "shift+6")
    motion("screen_top", "Top of Screen", "shift+h")
    motion("screen_middle", "Middle of Screen", "shift+m")
    motion("screen_bottom", "Bottom of Screen", "shift+l")
    motion("half_page_up", "Half Page Up", "ctrl+u")
    motion("half_page_down", "Half Page Down", "ctrl+d")
    motion("page_up", "Page Up", "ctrl+b", "pageup", select: "shift+pageup")
    motion("page_down", "Page Down", "ctrl+f", "pagedown", select: "shift+pagedown")
    motion("scroll_up", "Scroll Up One Row", "ctrl+y")
    motion("scroll_down", "Scroll Down One Row", "ctrl+e")
    motion("history_top", "Start of Scrollback", "g", select: "shift+cmd+up")
    motion("history_bottom", "End of Scrollback", "shift+g", select: "shift+cmd+down")
    motion("paragraph_backward", "Previous Paragraph", "shift+[")
    motion("paragraph_forward", "Next Paragraph", "shift+]")
    result += [
      CopyShortcut("char", "Select Characters", ["v"], "select", ["mode": "char"]),
      CopyShortcut("line", "Select Lines", ["shift+v"], "select", ["mode": "line"]),
      CopyShortcut("block", "Select a Rectangle", ["ctrl+v"], "select", ["mode": "block"]),
      CopyShortcut("swap", "Swap Selection Ends", ["o"], "swap_ends"),
      CopyShortcut("yank", "Copy Selection and Exit", ["y", "enter", "cmd+c"], "yank"),
      CopyShortcut("line_yank", "Copy to End of Line", ["shift+d"], "copy_to_line_end"),
    ]
    for backwards in [false, true] {
      let dir = backwards ? "backward" : "forward"
      let title = backwards ? "Backward" : "Forward"
      let modifier = backwards ? "shift+" : ""
      let repeatDir = backwards ? "opposite" : "same"
      let suffix = backwards ? " in Reverse" : ""
      result.append(
        CopyShortcut(
          "search_" + dir, "Search " + title, [modifier + "/"],
          "search", ["direction": dir]))
      result.append(
        CopyShortcut(
          "again_" + dir, "Repeat Search" + suffix, [modifier + "n"],
          "search_again", ["direction": repeatDir]))
      for till in [false, true] {
        let label = till ? "Move Until Character " : "Find Character "
        result.append(
          CopyShortcut(
            (till ? "till_" : "find_") + dir, label + title,
            [modifier + (till ? "t" : "f")], "find",
            ["direction": dir, "till": till]))
      }
      result.append(
        CopyShortcut(
          "repeat_" + dir, "Repeat Character Find" + suffix,
          [backwards ? "," : ";"], "find_again", ["direction": repeatDir]))
    }
    for digit in 1...9 {
      result.append(
        CopyShortcut(
          "digit_\(digit)", "Type Count \(digit)", ["\(digit)"],
          "count", ["digit": digit]))
    }
    return result
  }()

  static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
  static let byKey = Dictionary(
    uniqueKeysWithValues: all.flatMap { item in
      item.keys.map { ($0, item) }
    })
  static func matches(_ binding: ShortcutBindings.Binding) -> CopyShortcut? {
    all.first { item in
      guard binding.action == item.action else { return false }
      return item.args.allSatisfy { key, value in
        if let text = value as? String { return binding.args.text(key) == text }
        return (binding.args[key] as? NSNumber ?? 0) == value as? NSNumber
      } && (binding.args["select"] as? Bool == true) == (item.args["select"] as? Bool == true)
    }
  }
}
