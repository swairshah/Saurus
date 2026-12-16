import SwiftUI

// The live surface remains attached while copy mode works on an immutable
// snapshot. Program output cannot move the user's selection under the cursor.
struct CopyBuffer {
  struct Point: Comparable, Equatable {
    var row: Int
    var col: Int
    static func < (a: Point, b: Point) -> Bool { (a.row, a.col) < (b.row, b.col) }
  }
  let lines: [String]
  var cursor: Point
  var anchor: Point?
  private var selectingWithShift = false
  var mode = "char"
  var count = 0
  var pending = ""
  var lastFind = ""
  var findKey = ""
  var query = ""
  var backward = false
  var page = 24
  var top = 0
  private var desiredColumn: Int?
  init(_ text: String) {
    lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    cursor = Point(row: max(0, lines.count - 1), col: 0)
  }
  func selection(_ row: Int) -> Range<Int>? {
    guard let anchor else { return nil }
    let a = min(anchor, cursor)
    let b = max(anchor, cursor)
    guard (a.row...b.row).contains(row) else { return nil }
    let n = lines[row].count
    if mode == "line" { return 0..<n }
    if mode == "block" { return min(a.col, b.col, n)..<min(max(a.col, b.col) + 1, n) }
    let start = row == a.row ? min(n, a.col) : 0
    return start..<(row == b.row ? min(n, b.col + 1) : n)
  }
  var selected: String {
    guard let anchor else { return lines[cursor.row] }
    let r = min(anchor.row, cursor.row)...max(anchor.row, cursor.row)
    let text = r.map { row -> String in
      let range = selection(row) ?? 0..<0
      return String(lines[row].dropFirst(range.lowerBound).prefix(range.count))
    }.joined(separator: "\n")
    return text + (mode == "line" ? "\n" : "")
  }
  mutating func toggle(_ kind: String) {
    selectingWithShift = false
    if anchor != nil && mode == kind {
      anchor = nil
      return
    }
    if anchor == nil { anchor = cursor }
    mode = kind
  }
  mutating func clamp() {
    cursor.row = min(lines.count - 1, max(0, cursor.row))
    cursor.col = max(0, min(cursor.col, lines[cursor.row].count - 1))
    top = max(0, min(top, cursor.row))
    if cursor.row >= top + page { top = cursor.row - page + 1 }
  }
  mutating func move(_ target: String, _ amount: Int = 1, select: Bool = false) {
    if select && anchor == nil {
      anchor = cursor
      selectingWithShift = true
      mode = "char"
    } else if !select && selectingWithShift {
      anchor = nil
      selectingWithShift = false
    }
    let n = min(max(amount, 1), 100000)
    let row = cursor.row
    switch target {
    case "up", "down", "page_up", "page_down", "half_page_up", "half_page_down",
      "screen_top", "screen_middle", "screen_bottom", "scroll_up", "scroll_down":
      desiredColumn = desiredColumn ?? cursor.col
      cursor.col = desiredColumn ?? cursor.col
    default: desiredColumn = nil
    }
    switch target {
    case "left": cursor.col -= n
    case "right": cursor.col += n
    case "up": cursor.row -= n
    case "down": cursor.row += n
    case "line_start": cursor.col = 0
    case "line_end": cursor.col = lines[row].count
    case "line_first_non_blank": cursor.col = lines[row].prefix(while: { $0.isWhitespace }).count
    case "screen_top": cursor.row = top
    case "screen_middle": cursor.row = top + page / 2
    case "screen_bottom": cursor.row = top + page - 1
    case "history_top": cursor.row = n - 1
    case "history_bottom": cursor.row = lines.count - 1
    case "scroll_down", "scroll_up":
      top = min(max(0, lines.count - page), max(0, top + (target == "scroll_up" ? -n : n)))
      cursor.row = min(top + page - 1, max(cursor.row, top))
    case "page_up", "page_down", "half_page_up", "half_page_down":
      let distance = n * max(1, page / (target.hasPrefix("half") ? 2 : 1))
      let delta = target.hasSuffix("up") ? -distance : distance
      cursor.row += delta
      top = min(max(0, lines.count - page), max(0, top + delta))
    case "paragraph_backward", "paragraph_forward":
      let step = target.hasSuffix("backward") ? -1 : 1
      for _ in 0..<n {
        var inText = !lines[cursor.row].isEmpty
        while lines.indices.contains(cursor.row + step) {
          cursor.row += step
          if !lines[cursor.row].isEmpty { inText = true } else if inText { break }
        }
      }
      cursor.col = 0
    default:
      guard target.contains("word") else { return }
      for _ in 0..<n {
        let start = cursor
        word(target)
        if cursor == start { break }
      }
    }
    clamp()
  }
  private mutating func word(_ target: String) {
    let big = target.hasPrefix("big")
    let direction = target.hasSuffix("backward") ? -1 : 1
    let end = target.hasSuffix("end")
    func kind(_ c: Character) -> Int {
      c.isWhitespace ? 0 : big || c.isLetter || c.isNumber || c == "_" ? 1 : 2
    }
    var chars = Array(lines[cursor.row])
    var prev = chars.isEmpty ? 0 : kind(chars[cursor.col])
    while true {
      if !chars.indices.contains(cursor.col + direction) {
        guard lines.indices.contains(cursor.row + direction) else { return }
        cursor.row += direction
        chars = Array(lines[cursor.row])
        cursor.col = direction > 0 ? 0 : max(0, chars.count - 1)
        prev = 0
        if chars.isEmpty { return }
      } else {
        cursor.col += direction
      }
      let now = kind(chars[cursor.col])
      if now != 0 {
        if direction < 0 || end {
          let next = cursor.col + direction
          if !chars.indices.contains(next) || kind(chars[next]) != now { return }
        } else if prev != now {
          return
        }
      }
      prev = now
    }
  }
  mutating func find(
    _ key: String, _ text: String, _ n: Int, opposite: Bool = false, repeating: Bool = false
  ) {
    guard let char = text.first else { return }
    lastFind = text
    findKey = key
    let sign = (key.contains("shift") != opposite) ? -1 : 1
    let chars = Array(lines[cursor.row])
    var remain = n
    // A till motion stops next to the target. Repeating it must skip that same target.
    let offset = repeating && key.hasSuffix("t") ? 2 : 1
    for i in stride(from: cursor.col + offset * sign, to: sign > 0 ? chars.count : -1, by: sign)
    where chars.indices.contains(i) && chars[i] == char {
      remain -= 1
      if remain == 0 {
        desiredColumn = nil
        cursor.col = i - (key.hasSuffix("t") ? sign : 0)
        return
      }
    }
  }
  mutating func search(opposite: Bool = false) -> Bool {
    guard !query.isEmpty else { return false }
    let reverse = backward != opposite
    let n = lines.count
    for i in 0...n {
      let row = (cursor.row + (reverse ? -i : i) + n) % n
      let line = lines[row]
      let lo = i == 0 && !reverse ? min(line.count, cursor.col + 1) : 0
      let hi = i == 0 && reverse ? cursor.col : line.count
      let start = line.index(line.startIndex, offsetBy: lo)
      let end = line.index(line.startIndex, offsetBy: hi)
      if let hit = line.range(
        of: query, options: reverse ? [.caseInsensitive, .backwards] : [.caseInsensitive],
        range: start..<end)
      {
        cursor = Point(row: row, col: line.distance(from: line.startIndex, to: hit.lowerBound))
        desiredColumn = nil
        clamp()
        return true
      }
    }
    return false
  }

  mutating func swapEnds() {
    guard let start = anchor else { return }
    anchor = cursor
    cursor = start
    desiredColumn = nil
    clamp()
  }
}

private let motions = [
  "h": "left", "left": "left", "j": "down", "down": "down", "k": "up", "up": "up", "l": "right",
  "right": "right",
  "0": "line_start", "home": "line_start", "shift+6": "line_first_non_blank", "shift+4": "line_end",
  "end": "line_end",
  "w": "word_forward", "b": "word_backward", "e": "word_end", "shift+w": "big_word_forward",
  "shift+b": "big_word_backward", "shift+e": "big_word_end",
  "shift+h": "screen_top", "shift+m": "screen_middle", "shift+l": "screen_bottom",
  "ctrl+u": "half_page_up", "ctrl+d": "half_page_down",
  "ctrl+f": "page_down", "pagedown": "page_down", "ctrl+b": "page_up", "pageup": "page_up",
  "ctrl+y": "scroll_up", "ctrl+e": "scroll_down",
  "g": "history_top", "shift+g": "history_bottom", "shift+[": "paragraph_backward",
  "shift+]": "paragraph_forward",
]
// These take priority over the normal split-pane and prompt shortcuts only
// during copy mode. The names use ShortcutStroke's modifier order.
private let selectionMotions = [
  "shift+left": "left", "shift+right": "right", "shift+up": "up", "shift+down": "down",
  "alt+shift+left": "word_backward", "alt+shift+right": "word_forward",
  "shift+cmd+left": "line_start", "shift+cmd+right": "line_end",
  "shift+home": "line_start", "shift+end": "line_end",
  "shift+pageup": "page_up", "shift+pagedown": "page_down",
  "shift+cmd+up": "history_top", "shift+cmd+down": "history_bottom",
]
extension Workspace {
  func copyCommand(_ name: String, _ a: Object = [:]) {
    if name == "enter" {
      guard let id = block?.id else { return }
      let rows = Int(surface?.surfaceSize?.rows ?? 24)
      host.terminal("format", ["trim": true], block: id) { [weak self] payload in
        guard let self, self.block?.id == id else { return }
        var buf = CopyBuffer(payload.text("content"))
        buf.page = max(1, rows)
        buf.clamp()
        self.copyBuffer = buf
      }
      return
    }
    guard var buf = copyBuffer else { return }
    let n = max(1, a["count"] as? Int ?? buf.count)
    if name != "count" && name != "find" { buf.count = 0 }
    switch name {
    case "exit":
      copyBuffer = nil
      focus()
      return
    case "move":
      buf.move(a.text("to"), n, select: a["select"] as? Bool == true)
    case "select": buf.toggle(a.text("mode").nonempty ?? "char")
    case "swap_ends": buf.swapEnds()
    case "yank", "copy_to_line_end":
      if name == "copy_to_line_end" {
        let start = buf.cursor
        buf.move("line_end")
        buf.anchor = start
        buf.mode = "char"
      }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(buf.selected, forType: .string)
      copyBuffer = nil
      focus()
      return
    case "search":
      buf.backward = a.text("direction") == "backward"
      input(buf.backward ? "Search backward" : "Search forward", value: buf.query, confirm: "Find")
      { [weak self] query in
        self?.copyBuffer?.query = query
        self?.copyCommand("search_again")
      }
    case "search_again":
      if !buf.search(opposite: a.text("direction") == "opposite") { show("No matches") }
    case "find":
      buf.count = min(n, 100000)
      buf.pending =
        (a.text("direction") == "backward" ? "shift+" : "")
        + (a["till"] as? Bool == true ? "t" : "f")
    case "find_again":
      buf.find(buf.findKey, buf.lastFind, n, opposite: a.text("direction") == "opposite", repeating: true)
    case "count": buf.count = min(100000, buf.count * 10 + (a["digit"] as? Int ?? 0))
    default: return
    }
    copyBuffer = buf
  }
  func copyScroll(_ action: String, _ args: Object) -> Bool {
    guard var buf = copyBuffer else { return false }
    switch action {
    case "client.scroll.top": buf.move("history_top")
    case "client.scroll.bottom": buf.move("history_bottom")
    case "client.scroll.page_up": buf.move("page_up")
    case "client.scroll.page_down": buf.move("page_down")
    case "client.scroll.pages", "client.scroll.lines":
      guard let count = ClientActions.number(args, "count") else { return true }
      let delta = ClientActions.pageLines(count, rows: action.hasSuffix("pages") ? buf.page : 1)
      if delta == 0 { return true }
      let oldTop = buf.top
      let oldRow = buf.cursor.row
      buf.move(delta < 0 ? "up" : "down", abs(delta))
      buf.top = min(max(0, buf.lines.count - buf.page), max(0, oldTop + buf.cursor.row - oldRow))
      buf.clamp()
    default: return false
    }
    buf.count = 0
    copyBuffer = buf
    return true
  }
  func copyKey(_ key: String, characters: String, physical: String = "") -> Bool {
    guard var buf = copyBuffer else { return false }
    if key == "escape" || key == "ctrl+c" {
      copyCommand("exit")
      return true
    }
    if !buf.pending.isEmpty {
      buf.find(buf.pending, characters, max(1, buf.count))
      buf.pending = ""
      buf.count = 0
      copyBuffer = buf
      return true
    }
    if case .run(let binding, _) = shortcuts.resolve(
      key, physical: physical, modes: modes, sequence: sequence),
      binding.action.hasPrefix("pane.copy_mode.")
    {
      let name = String(binding.action.dropFirst("pane.copy_mode.".count))
      copyCommand(name == "enter" ? "exit" : name, binding.args)
      return true
    }
    if let n = Int(key), n > 0 || buf.count > 0 {
      copyCommand("count", ["digit": n])
      return true
    }
    if let motion = motions[key] {
      copyCommand("move", ["to": motion])
      return true
    }
    if let motion = selectionMotions[key] {
      copyCommand("move", ["to": motion, "select": true])
      return true
    }
    switch key {
    case "q": copyCommand("exit")
    case "v", "shift+v", "ctrl+v":
      copyCommand("select", ["mode": key == "v" ? "char" : key == "shift+v" ? "line" : "block"])
    case "o": copyCommand("swap_ends")
    case "y", "enter", "cmd+c": copyCommand("yank")
    case "shift+d": copyCommand("copy_to_line_end")
    case "/", "shift+/": copyCommand("search", ["direction": key == "/" ? "forward" : "backward"])
    case "n", "shift+n":
      copyCommand("search_again", ["direction": key == "n" ? "same" : "opposite"])
    case "f", "t", "shift+f", "shift+t":
      copyCommand(
        "find",
        ["direction": key.contains("shift") ? "backward" : "forward", "till": key.hasSuffix("t")])
    case ";", ",": copyCommand("find_again", ["direction": key == ";" ? "same" : "opposite"])
    default:
      if key.hasPrefix("shift+"), let to = motions[String(key.dropFirst(6))] {
        copyCommand("move", ["to": to, "select": true])
      } else if key.contains("cmd+") {
        return false
      }
    }
    return true
  }
}
struct CopyOverlay: View {
  @ObservedObject var ws: Workspace
  let buffer: CopyBuffer
  func row(_ index: Int) -> AttributedString {
    var result = AttributedString(buffer.lines[index] + " ")
    let start = result.startIndex
    if let selection = buffer.selection(index) {
      let a = result.characters.index(start, offsetBy: selection.lowerBound)
      let b = result.characters.index(start, offsetBy: selection.upperBound)
      result[a..<b].backgroundColor = Color.accentColor.opacity(0.55)
    }
    if index == buffer.cursor.row {
      let i = result.characters.index(start, offsetBy: buffer.cursor.col)
      let range = i..<result.characters.index(after: i)
      result[range].backgroundColor = ws.ink
      result[range].foregroundColor = ws.background
    }
    return result
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(buffer.top..<min(buffer.lines.count, buffer.top + buffer.page), id: \.self) { i in
        Text(row(i)).font(.custom(ws.font, size: ws.size)).lineLimit(1).fixedSize()
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10).padding(.top, 4)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
    .foregroundStyle(ws.ink).background(ws.background)
    .overlay(alignment: .topTrailing) {
      HStack(spacing: 8) {
        Image(systemName: "doc.on.doc")
        Text(buffer.anchor != nil ? "Visual " + buffer.mode : "Copy mode")
        Text("\(buffer.cursor.row+1)/\(buffer.lines.count)").monospacedDigit().opacity(0.7)
        if buffer.count > 0 { Text("\(buffer.count)") }
        Text(buffer.pending)
        IconButton("xmark", "Exit Copy Mode") { ws.copyCommand("exit") }
      }.font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 2).background(
        .regularMaterial, in: Capsule()
      ).padding(8)
    }
  }
}
