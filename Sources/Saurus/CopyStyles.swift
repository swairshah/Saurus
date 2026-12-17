import SwiftUI
import TerminalStream

// Styles use logical character offsets, so a reply never needs to replace the
// user's snapshot, selection, or subsequent reflow with server-side text.
struct CopyStyles {
  struct Span {
    let range: Range<Int>
    let style: CanvasScreen.Style
  }
  let coverage: ClosedRange<CopyBuffer.Point>
  var rows = [Int: [Span]]()

  func spans(at start: CopyBuffer.Point, length: Int, skipping: Int = 0) -> [Span] {
    guard let row = rows[start.row] else { return [] }
    return row.compactMap { span in
      let lo = max(skipping, span.range.lowerBound - start.col)
      let hi = min(length, span.range.upperBound - start.col)
      return lo < hi ? Span(range: lo..<hi, style: span.style) : nil
    }
  }
}

struct CopySample {
  let lines: [String]
  let starts: [CopyBuffer.Point]
  let columns: Int
  let screenOffset: Int?
  static let limit = 512 * 1024

  var coverage: ClosedRange<CopyBuffer.Point> {
    let last = starts[starts.count - 1]
    let end = last.col + max(0, lines[lines.count - 1].count - 1)
    return starts[0]...CopyBuffer.Point(row: last.row, col: end)
  }

  var args: Object? {
    guard !lines.isEmpty, lines.count <= 512, (1...1024).contains(columns) else { return nil }
    let tag = screenOffset == nil ? "active" : "screen"
    let offset = screenOffset ?? 0
    let area: Object = [
      "from": ["tag": tag, "x": 0, "y": offset] as Object,
      "to": ["tag": tag, "x": columns - 1, "y": offset + lines.count - 1] as Object,
    ]
    return ["area": area, "format": "vt", "trim": true, "max_bytes": Self.limit]
  }

  func decode(_ vt: String) -> CopyStyles? {
    func unpadded(_ text: String) -> Substring {
      var value = text[...]
      while value.last == " " { value.removeLast() }
      return value
    }
    guard vt.utf8.count <= Self.limit else { return nil }
    var grid = CanvasScreen()
    grid.columns = columns
    grid.rows = lines.count
    grid.read(vt)
    var result = CopyStyles(coverage: coverage)
    let grouped = Dictionary(grouping: grid.runs, by: \.y)
    for (index, line) in lines.enumerated() {
      let runs = grouped[index] ?? []
      let text = runs.map(\.text).joined()
      // The two formatters may trim different amounts of trailing padding.
      // Discard a frame that moved while the request was in flight.
      guard text == line || unpadded(text) == unpadded(line) else { return nil }
      let start = starts[index]
      let limit = start.col + line.count
      var col = start.col
      for run in runs {
        let end = col + run.text.count
        if run.style != CanvasScreen.Style(), col < limit {
          result.rows[start.row, default: []].append(
            .init(range: col..<min(end, limit), style: run.style))
        }
        col = end
      }
      guard col - start.col == text.count else { return nil }
    }
    return result
  }
}

extension Workspace {
  // Keep room for a jump before the opening frame arrives. When both
  // requests are busy, their completions pick up only the latest viewport.
  func sampleCopyStyles(neighbors: Bool = true) {
    guard let snapshot = copyBuffer, let blockID = block?.id, let bridge = host.bridge,
      snapshot.pendingStyles.count < 2, snapshot.needsStyles(snapshot.sample.coverage)
    else { return }
    let sample = snapshot.sample(neighbors: neighbors)
    guard let args = sample.args else { return }
    let viewport = snapshot.viewport
    let expanded = sample.lines.count > viewport.page
    let owner = host
    let connection = owner.connectionGeneration
    let key = UUID().uuidString
    copyBuffer?.pendingStyles[key] = sample.coverage
    let finish: (CopyStyles?) -> Void = { [weak self, weak owner] styles in
      guard let self, let owner, self.host === owner, owner.connectionGeneration == connection,
        self.block?.id == blockID, var current = self.copyBuffer, current.snapshotID == viewport.id,
        current.pendingStyles.removeValue(forKey: key) != nil
      else { return }
      if let styles { current.remember(styles) }
      self.copyBuffer = current
      if current.viewport != viewport {
        self.sampleCopyStyles()
      } else if styles == nil && expanded {
        // A trimmed replay can have different absolute row numbers on the
        // server. Retry just the visible rows, relative to the live screen
        // at the bottom. Never substitute server text for the frozen copy.
        self.sampleCopyStyles(neighbors: false)
      }
    }
    owner.routes[key] = { [weak self] msg in
      guard self?.copyBuffer?.snapshotID == viewport.id else { return }
      let payload = msg.object("payload")
      guard payload["eof"] as? Bool != false, payload["id"] == nil,
        let content = payload["content"] as? String
      else { finish(nil); return }
      Task { @MainActor in
        let styles = await Task.detached(priority: .userInitiated) { sample.decode(content) }.value
        finish(styles)
      }
    }
    bridge.send("block.method", ["block_id": blockID, "method": "format", "args": args], id: key)
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak owner] in
      if owner?.routes.removeValue(forKey: key) != nil { finish(nil) }
    }
  }
}

extension TerminalSelectionColors {
  private func color(_ ink: CanvasScreen.Style.Ink, isText: Bool, isBold: Bool) -> Color {
    var slot: Int?
    if case .index(let n) = ink { slot = n }
    let rgb = ink.value
    if isText, let forcedPalette, (slot ?? 16) >= 16 {
      slot = forcedPalette.closestIndex(red: rgb >> 16, green: (rgb >> 8) & 255, blue: rgb & 255)
    }
    if var slot {
      if bright, isText, isBold, slot < 8 { slot += 8 }
      if let hex = palette[slot] { return Color(terminalHex: hex, wide: wide) }
    }
    return Color(terminalHex: String(rgb, radix: 16), wide: wide)
  }

  func apply(
    _ span: CopyStyles.Span, selection: Range<Int>?, to row: inout AttributedString
  ) {
    let style = span.style
    var ink = style.ink.map { color($0, isText: true, isBold: style.bold) } ?? foreground
    var paper = style.paper.map { color($0, isText: false, isBold: false) } ?? background
    if style.inverse { swap(&ink, &paper) }
    if style.dim { ink = ink.mix(with: paper, by: 0.5) }

    func role(_ name: String, fallback: Color) -> Color {
      switch name {
      case "cell_foreground": return ink
      case "cell_background": return paper
      default: return fallback
      }
    }
    func indices(_ range: Range<Int>) -> Range<AttributedString.Index> {
      let start = row.characters.index(row.startIndex, offsetBy: range.lowerBound)
      return start..<row.characters.index(start, offsetBy: range.count)
    }
    let range = indices(span.range)
    row[range].foregroundColor = ink
    row[range].backgroundColor = paper
    var intent: InlinePresentationIntent = []
    if let name = styles.customName(bold: style.bold, italic: style.italic) {
      row[range].font = Font.custom(name, fixedSize: pointSize)
      row[range][CopyFontName.self] = name
    } else {
      if style.bold && styles.bold { intent.insert(.stronglyEmphasized) }
      if style.italic && styles.italic { intent.insert(.emphasized) }
    }
    if style.strike { intent.insert(.strikethrough) }
    if !intent.isEmpty { row[range].inlinePresentationIntent = intent }
    if style.underline { row[range].underlineStyle = Text.LineStyle(pattern: .solid) }
    if let selection, selection.overlaps(span.range) {
      let selected = indices(selection.clamped(to: span.range))
      row[selected].foregroundColor = role(selectionText, fallback: text)
      row[selected].backgroundColor = role(selectionFill, fallback: fill)
    }
  }
}
