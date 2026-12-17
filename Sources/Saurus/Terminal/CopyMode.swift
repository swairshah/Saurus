import SwiftUI

// The live surface remains attached while copy mode works on an immutable
// snapshot. Program output cannot move the user's selection under the cursor.
struct CopyBuffer {
  struct Point: Comparable, Sendable {
    var row: Int
    var col: Int
    static func < (a: Point, b: Point) -> Bool { (a.row, a.col) < (b.row, b.col) }
  }
  // Keep the source and the start of each visual row in logical coordinates.
  // A pane can resize while its live PTY has already moved on to newer output.
  let source: [String]
  private(set) var lines = [String]()
  private(set) var columns: Int
  private var starts = [Point]()
  let snapshotID = UUID()
  private(set) var styledPages = [CopyStyles]()
  struct Viewport: Equatable {
    let id: UUID
    let top, columns, page: Int
  }
  var viewport: Viewport { Viewport(id: snapshotID, top: top, columns: columns, page: page) }
  var formattedHistory: VTRead.History?
  var pendingStyles = [String: ClosedRange<Point>]()

  var sample: CopySample { sample(neighbors: false) }

  // Fetch the neighboring page in either direction in the same round trip.
  // Keep large grids at their original viewport size and cap speculative work.
  func sample(neighbors: Bool) -> CopySample {
    let visible = top..<min(lines.count, top + page)
    let budget = min(512, 65_536 / max(1, columns))
    let extra = neighbors ? min(page, max(0, budget - visible.count) / 2) : 0
    let range = max(0, top - extra)..<min(lines.count, visible.upperBound + extra)
    let active = visible.upperBound == lines.count && range == visible
    return CopySample(
      lines: Array(lines[range]), starts: Array(starts[range]), columns: columns,
      screenOffset: active ? nil : range.lowerBound, rowsBelow: lines.count - range.upperBound)
  }
  func spans(_ row: Int) -> [CopyStyles.Span] {
    let start = starts[row]
    let length = lines[row].count
    let end = Point(row: start.row, col: start.col + max(0, length - 1))
    // A wider pane may put the tail of one page and the start of the
    // next on the same line. Draw those two fragments together.
    if let page = styledPages.first(where: {
      $0.coverage.contains(start) && $0.coverage.contains(end)
    }) {
      return page.spans(at: start, length: length)
    }
    // After reflow, the same logical characters may be present in both
    // replies. Clip their shared prefix, including any unstyled characters.
    var result = [CopyStyles.Span]()
    var covered = 0
    for page in styledPages.sorted(by: { $0.coverage.lowerBound < $1.coverage.lowerBound })
      where page.coverage.overlaps(start...end)
    {
      result += page.spans(at: start, length: length, skipping: covered)
      let last = page.coverage.upperBound
      if last >= end { break }
      covered = max(covered, last.col - start.col + 1)
    }
    return result
  }
  mutating func remember(_ page: CopyStyles) {
    styledPages.removeAll {
      page.coverage.contains($0.coverage.lowerBound) && page.coverage.contains($0.coverage.upperBound)
    }
    if styledPages.count >= 4 { styledPages.removeFirst() }
    styledPages.append(page)
  }
  func needsStyles(_ region: ClosedRange<Point>) -> Bool {
    let known = styledPages.map(\.coverage) + pendingStyles.values
    var next = region.lowerBound
    for range in known.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if range.lowerBound > next { break }
      if range.upperBound >= region.upperBound { return false }
      next = max(next, range.upperBound)
    }
    return true
  }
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
  private var insertionPoint: Point?
  init(_ text: String, columns: Int = 0) {
    source = Self.logicalLines(text)
    self.columns = columns
    cursor = Point(row: 0, col: 0)
    wrap()
    cursor.row = lines.count - 1
  }
  // Hard line breaks are ASCII bytes even in Unicode terminal output.
  // Splitting before decoding avoids walking every grapheme in scrollback.
  private static func logicalLines(_ text: String) -> [String] {
    var text = text
    return text.withUTF8 { bytes in
      var lines = [String]()
      var start = 0
      for i in bytes.indices where bytes[i] == 10 {
        let end = i > start && bytes[i - 1] == 13 ? i - 1 : i
        lines.append(String(decoding: bytes[start..<end], as: UTF8.self))
        start = i + 1
      }
      lines.append(String(decoding: bytes[start...], as: UTF8.self))
      return lines
    }
  }
  private mutating func wrap() {
    lines.removeAll(keepingCapacity: true)
    starts.removeAll(keepingCapacity: true)
    for (row, line) in source.enumerated() {
      starts.append(Point(row: row, col: 0))
      guard columns > 0, line.utf8.count > columns else {
        lines.append(line)
        continue
      }
      var storage = line
      storage.withUTF8 { bytes in
        var start = 0
        var i = 0
        var col = 0
        var cells = 0
        while i < bytes.count {
          // An ASCII base can still start a cluster ("e" + acute, "1" +
          // keycap). Check the following byte before skipping segmentation.
          let width: Int
          let length: Int
          if bytes[i] < 128 && (i + 1 == bytes.count || bytes[i + 1] < 128) {
            width = 1
            length = 1
          } else {
            let c = line[line.utf8.index(line.startIndex, offsetBy: i)]
            width = TerminalCells.width(c)
            length = c.utf8.count
          }
          if cells > 0 && cells + width > columns {
            lines.append(String(decoding: bytes[start..<i], as: UTF8.self))
            starts.append(Point(row: row, col: col))
            start = i
            cells = 0
          }
          cells += width
          col += 1
          i += length
        }
        lines.append(String(decoding: bytes[start...], as: UTF8.self))
      }
    }
  }
  private func logical(_ point: Point) -> Point {
    let start = starts[point.row]
    return Point(row: start.row, col: start.col + point.col)
  }
  private func visual(_ point: Point) -> Point {
    var lo = 0
    var hi = starts.count
    while hi - lo > 1 {
      let mid = (lo + hi) / 2
      if starts[mid] <= point { lo = mid } else { hi = mid }
    }
    return Point(row: lo, col: point.col - starts[lo].col)
  }
  mutating func resize(columns: Int, rows: Int) {
    guard columns > 0, rows > 0 else { return }
    if self.columns != columns {
      formattedHistory = nil
      let first = starts[top]
      let caret = logical(cursor)
      let origin = anchor.map(logical)
      self.columns = columns
      wrap()
      top = visual(first).row
      cursor = visual(caret)
      anchor = origin.map(visual)
      desiredColumn = nil
    }
    page = rows
    top = min(top, max(0, lines.count - page))
    clamp()
  }
  func column(_ point: Point) -> Int {
    let line = lines[point.row]
    return line.prefix(point.col).reduce(0) { $0 + TerminalCells.width($1) }
      + max(0, point.col - line.count)
  }
  // A prompt's insertion cell is often just beyond its last glyph. Keep
  // this position separate from the snapshot so copying and searching
  // never see spaces that were only present on the terminal grid.
  mutating func placeAtPrompt(row: Int, cell: Int) {
    let line = lines[row]
    cursor = Point(row: row, col: TerminalCells.index(line, at: cell))
    if cursor.col == line.count {
      cursor.col += max(0, cell - column(cursor))
      insertionPoint = logical(cursor)
    }
    clamp()
  }

  // Ghostty publishes scrollbar changes after drawing. While switching
  // between a full-screen program and the shell the reported offset can
  // still belong to the other screen. Only consult live rows if necessary.
  func viewportTop(offset: Int?, total: Int?, visible: () -> String?) -> Int {
    let last = max(0, lines.count - page)
    guard last > 0 else { return 0 }
    let expected = min(last, max(0, offset ?? last))
    guard total != lines.count, let text = visible() else { return expected }
    let rows = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard rows.count == page else { return expected }
    func matches(_ row: Int) -> Bool {
      lines[row..<(row + page)].elementsEqual(rows)
    }
    if matches(expected) { return expected }
    if matches(last) { return last }
    return (0..<last).first(where: matches) ?? expected
  }

  private func cellRange(_ p: Point) -> Range<Int> {
    let x = column(p)
    let c = lines[p.row].dropFirst(p.col).first
    return x..<(x + (c.map(TerminalCells.width) ?? 1))
  }
  // Background geometry uses the terminal grid. Short and empty rows in
  // a rectangle are still selected visually, without padding the clipboard.
  func selectedCells(_ row: Int) -> Range<Int>? {
    guard let anchor else { return nil }
    let a = min(anchor, cursor)
    let b = max(anchor, cursor)
    guard (a.row...b.row).contains(row) else { return nil }
    if mode == "line" { return 0..<columns }
    if mode == "block" {
      let x = cellRange(a)
      let y = cellRange(b)
      return min(x.lowerBound, y.lowerBound)..<max(x.upperBound, y.upperBound)
    }
    let start = row == a.row ? column(a) : 0
    let end = row == b.row ? cellRange(b).upperBound : columns
    return start..<max(start, end)
  }
  func selection(_ row: Int) -> Range<Int>? {
    guard let anchor else { return nil }
    let a = min(anchor, cursor)
    let b = max(anchor, cursor)
    guard (a.row...b.row).contains(row) else { return nil }
    let n = lines[row].count
    if mode == "line" { return 0..<n }
    if mode == "block", let cells = selectedCells(row) {
      let left = TerminalCells.index(lines[row], at: cells.lowerBound)
      let right = TerminalCells.index(lines[row], at: cells.upperBound - 1)
      return left..<min(right + 1, n)
    }
    let start = row == a.row ? min(n, a.col) : 0
    return start..<(row == b.row ? min(n, b.col + 1) : n)
  }
  var selected: String {
    guard let anchor else { return lines[cursor.row] }
    let r = min(anchor.row, cursor.row)...max(anchor.row, cursor.row)
    var text = ""
    for row in r {
      if row > r.lowerBound && (mode == "block" || starts[row].col == 0) { text += "\n" }
      let range = selection(row) ?? 0..<0
      text += lines[row].dropFirst(range.lowerBound).prefix(range.count)
    }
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
    let length = lines[cursor.row].count
    var last = length - 1
    if cursor.col >= length, let insertionPoint, starts[cursor.row].row == insertionPoint.row,
      cursor.row + 1 == lines.count || starts[cursor.row + 1].row != insertionPoint.row
    {
      let end = Point(row: cursor.row, col: length)
      let room = max(0, columns - column(end))
      last = min(insertionPoint.col - starts[cursor.row].col, length + room - 1)
    }
    cursor.col = max(0, min(cursor.col, last))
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
      desiredColumn = desiredColumn ?? column(cursor)
    default: desiredColumn = nil
    }
    switch target {
    case "left": cursor.col -= n
    case "right": cursor.col += n
    case "up": cursor.row -= n
    case "down": cursor.row += n
    case "line_start": cursor.col = 0
    case "line_end": cursor.col = max(0, lines[row].count - 1)
    case "line_first_non_blank": cursor.col = lines[row].prefix(while: { $0.isWhitespace }).count
    case "screen_top": cursor.row = top
    case "screen_middle": cursor.row = top + page / 2
    case "screen_bottom": cursor.row = top + page - 1
    case "history_top": cursor = Point(row: n - 1, col: 0)
    case "history_bottom": cursor = Point(row: lines.count - 1, col: 0)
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
    if let desiredColumn {
      cursor.row = min(lines.count - 1, max(0, cursor.row))
      cursor.col = TerminalCells.index(lines[cursor.row], at: desiredColumn)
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
    cursor.col = min(cursor.col, chars.count)
    var prev = chars.indices.contains(cursor.col) ? kind(chars[cursor.col]) : 0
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
  private struct SearchPreview {
    let origin, firstRow: Point
    let desiredColumn: Int?
    let backward: Bool
    var matches: CopyMatches?
  }
  private var preview: SearchPreview?
  var previewMatches: CopyMatches? { preview?.matches }
  private var acceptedMatches: CopyMatches?

  mutating func beginSearch(backward: Bool) {
    preview = SearchPreview(
      origin: logical(cursor), firstRow: starts[top], desiredColumn: desiredColumn,
      backward: backward)
  }

  mutating func previewSearch(_ matches: CopyMatches?, at offset: Int = 0) {
    guard let search = preview else { return }
    preview?.matches = matches
    let hit = matches?.destination(from: search.origin, backward: search.backward, offset: offset)
    cursor = visual(hit ?? search.origin)
    desiredColumn = hit == nil ? search.desiredColumn : nil
    top = min(visual(search.firstRow).row, max(0, lines.count - page))
    clamp()
  }

  func searchRanges(_ row: Int) -> [Range<Int>] {
    preview?.matches?.ranges(from: starts[row], length: lines[row].count) ?? []
  }

  mutating func finishSearch(accept: Bool) {
    guard let search = preview else { return }
    if accept, let matches = search.matches, matches.count > 0 {
      // The field's arrows browse highlights. Return applies the copy
      // motion from the original cursor, even after browsing other hits.
      previewSearch(matches)
      acceptedMatches = matches
      query = matches.query
      backward = search.backward
    } else {
      previewSearch(nil)
    }
    preview = nil
  }

  mutating func search(opposite: Bool = false, count: Int = 1) -> Bool {
    guard !query.isEmpty else { return false }
    if acceptedMatches?.query != query { acceptedMatches = CopyMatches(query, in: source) }
    guard let hit = acceptedMatches?.destination(
      from: logical(cursor), backward: backward != opposite, offset: max(1, count) - 1)
    else { return false }
    cursor = visual(hit)
    desiredColumn = nil
    clamp()
    return true
  }

  mutating func swapEnds() {
    guard let start = anchor else { return }
    anchor = cursor
    cursor = start
    desiredColumn = nil
    clamp()
  }
}

extension Surface {
  // Ghostty already owns the active screen and its history, including text
  // received since the last server replay. This read leaves the PTY alone.
  @MainActor func copySnapshot() -> CopyBuffer? {
    guard let grid = state.surfaceSize, grid.rows > 0, grid.columns > 0,
      let text = state.surface?.readScreenText() ?? session.readViewportText()
    else { return nil }
    var buf = CopyBuffer(text, columns: Int(grid.columns))
    buf.page = Int(grid.rows)
    let bar = state.scrollbar
    buf.top = buf.viewportTop(offset: bar.map { Int($0.offset) }, total: bar.map { Int($0.total) }) {
      session.readViewportText()
    }
    if buf.top + buf.page < buf.lines.count {
      buf.cursor = .init(row: buf.top, col: 0)
    } else if let view = state.attachedPlatformView, let window = view.window,
      grid.cellWidthPixels > 0, grid.cellHeightPixels > 0
    {
      let rect = view.firstRect(
        forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
      let cell = view.convert(window.convertFromScreen(rect), from: nil)
      let frame = grid.centeredFrame(scale: window.backingScaleFactor)
      let x = (cell.minX - frame.minX) * window.backingScaleFactor / CGFloat(grid.cellWidthPixels)
      let y =
        (view.bounds.height - cell.maxY - frame.minY) * window.backingScaleFactor
        / CGFloat(grid.cellHeightPixels)
      if x >= 0 && y >= 0 && y < CGFloat(grid.rows) {
        let row = min(buf.lines.count - 1, buf.top + Int(y.rounded()))
        // Ghostty's insertion point is at the horizontal cell center.
        buf.placeAtPrompt(row: row, cell: min(buf.columns - 1, Int(x)))
      }
    }
    buf.clamp()
    return buf
  }
}

extension Workspace {
  func beginCopyMode() -> Bool {
    guard copyBuffer == nil, let target = block, !target.plugin,
      let snapshot = host.surfaces[target.id]?.copySnapshot()
    else { return false }
    copyBuffer = snapshot
    sampleCopyStyles()
    return true
  }

  func copyCommand(_ name: String, _ a: Object = [:]) {
    if name == "enter" {
      if commandAvailable("pane.copy_mode.enter"), !beginCopyMode() {
        show("Waiting for the terminal to appear")
      }
      return
    }
    guard var buf = copyBuffer else { return }
    let n = max(1, a["count"] as? Int ?? buf.count)
    if name != "count" && name != "find" { buf.count = 0 }
    switch name {
    case "exit":
      if sequence.mode == "copy" { endSequence() }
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
      copyBuffer = buf
      openFind(backward: a.text("direction") == "backward")
      return
    case "search_again":
      if !buf.search(opposite: a.text("direction") == "opposite", count: n) { show("No matches") }
    case "find":
      buf.count = min(n, 100000)
      buf.pending =
        (a.text("direction") == "backward" ? "shift+" : "")
        + (a["till"] as? Bool == true ? "t" : "f")
    case "find_again":
      buf.find(
        buf.findKey, buf.lastFind, n, opposite: a.text("direction") == "opposite", repeating: true)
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
    if !buf.pending.isEmpty {
      if key != "escape" && key != "ctrl+c" {
        buf.find(buf.pending, characters, max(1, buf.count))
      }
      buf.pending = ""
      buf.count = 0
      copyBuffer = buf
      return true
    }
    // Resolve the copy/ table before global actions. Multi-key prefixes and
    // non-copy actions continue through the shared AppKit dispatcher.
    let match = shortcuts.resolve(
      key, physical: physical, modes: modes + [("copy", false)], sequence: sequence)
    switch match {
    case .run(let binding, _):
      if binding.action.hasPrefix("pane.copy_mode.") {
        if key == "0", buf.count > 0, binding.order < 0 {
          copyCommand("count", ["digit": 0])
        } else {
          let name = String(binding.action.dropFirst("pane.copy_mode.".count))
          copyCommand(name == "enter" ? "exit" : name, binding.args)
        }
        return true
      }
      return false
    case .prefix: return false
    case .blocked, .cancel, .unbound: return true
    case .leave: copyCommand("exit")
    case .pass: return !key.contains("cmd+")
    }
    return true
  }
}
struct CopyOverlay: View {
  @ObservedObject var ws: Workspace
  let buffer: CopyBuffer
  var slack: CGFloat = 0
  @Environment(\.displayScale) private var scale
  @Environment(\.appearsActive) private var active

  var modeTitle: String {
    guard buffer.anchor != nil else { return "COPY" }
    switch buffer.mode {
    case "line": return "V-LINE"
    case "block": return "V-BLOCK"
    default: return "VISUAL"
    }
  }

  var position: String {
    "\(buffer.cursor.row + 1):\(buffer.column(buffer.cursor) + 1)"
  }

  func row(_ index: Int, _ colors: TerminalSnapshotStyle, solidCursor: Bool = true) -> AttributedString {
    let line = buffer.lines[index]
    let padding = index == buffer.cursor.row ? max(1, buffer.cursor.col - line.count + 1) : 1
    var result = AttributedString(line + String(repeating: " ", count: padding))
    let start = result.startIndex
    let selection = buffer.selection(index)
    if let selection {
      let a = result.characters.index(start, offsetBy: selection.lowerBound)
      let b = result.characters.index(start, offsetBy: selection.upperBound)
      result[a..<b].foregroundColor = colors.text
      result[a..<b].backgroundColor = colors.fill
    }
    for span in buffer.spans(index) {
      colors.apply(span, selection: selection, to: &result)
    }
    for hit in buffer.searchRanges(index) {
      let a = result.characters.index(start, offsetBy: hit.lowerBound)
      let b = result.characters.index(a, offsetBy: hit.count)
      result[a..<b].backgroundColor = colors.cursor.mix(with: colors.background, by: 0.55)
      result[a..<b].foregroundColor = colors.foreground
    }
    if solidCursor && index == buffer.cursor.row {
      let i = result.characters.index(start, offsetBy: buffer.cursor.col)
      let range = i..<result.characters.index(after: i)
      result[range].backgroundColor = colors.cursor
      result[range].foregroundColor = colors.cursorText
    }
    return result
  }
  var body: some View {
    let colors = TerminalSnapshotStyle(ws)
    let grid = ws.surface?.surfaceSize
    let size = ws.surface?.fontSize.map { CGFloat($0) } ?? ws.size
    let font = ws.typeface.preview(size: size)
    let cell = grid.map { CGFloat($0.cellWidthPixels) / scale }
      ?? ws.terminalSpacing.preview(font: font, scale: scale).width
    let height = grid.map { CGFloat($0.cellHeightPixels) / scale }
      ?? ceil(font.ascender - font.descender + font.leading)
    let smoothing = ws.enabled("terminal.advanced_fonts.smoothing")
    let ligatures = ws.enabled("terminal.advanced_fonts.ligatures")
    let padding = ws.panePadding
    let horizontal = CGFloat(padding.horizontal)
    let anchor = ws.option("developer.experimental.terminal_anchor") == "bottom" ? slack : 0
    let solid = active && !ws.search
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(buffer.top..<min(buffer.lines.count, buffer.top + buffer.page), id: \.self) { i in
        CopyGlyphLine(
          text: row(i, colors, solidCursor: solid), font: font,
          foreground: colors.foreground, cell: cell, smoothing: smoothing, ligatures: ligatures)
          .frame(height: height)
          .overlay(alignment: .leading) {
            if !solid && i == buffer.cursor.row {
              let width = buffer.lines[i].dropFirst(buffer.cursor.col).first.map(TerminalCells.width) ?? 1
              Rectangle().strokeBorder(colors.cursor, lineWidth: 1)
                .frame(width: cell * CGFloat(width))
                .offset(x: cell * CGFloat(buffer.column(buffer.cursor)))
            }
          }
          .padding(.horizontal, horizontal)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(alignment: .leading) {
            if let cells = buffer.selectedCells(i) {
              let start = cells.lowerBound == 0 ? 0 : horizontal + cell * CGFloat(cells.lowerBound)
              let edge = cells.upperBound >= buffer.columns
              let width = horizontal + cell * CGFloat(cells.upperBound) - start
              colors.fill.frame(width: edge ? nil : max(0, width)).padding(.leading, start)
            }
          }
      }
      Spacer(minLength: 0)
    }
    .padding(.top, CGFloat(padding.top) + anchor).padding(.bottom, CGFloat(padding.bottom))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
    .foregroundStyle(colors.foreground).background(colors.background)
    .task(id: buffer.viewport) {
      guard ws.copyBuffer?.viewport == buffer.viewport else { return }
      ws.sampleCopyStyles()
    }
    .overlay(alignment: .bottomTrailing) {
      Button { ws.copyCommand("exit") } label: {
        HStack(spacing: 8) {
          Text(modeTitle)
          if buffer.count > 0 { Text("\(buffer.count)") }
          if !buffer.pending.isEmpty { Text(pretty(buffer.pending)) }
          Text(position).monospacedDigit().opacity(0.65)
        }
        .font(.system(size: 11, weight: .bold)).lineLimit(1)
        .foregroundStyle(ws.ink).padding(.horizontal, 10).frame(height: 26)
        .background(ws.raisedSurface, in: Capsule())
      }
      .buttonStyle(.plain).help("Exit Copy Mode")
      .accessibilityLabel("Exit Copy Mode").accessibilityValue("\(modeTitle) \(position)")
      .padding(8)
    }
  }
}
