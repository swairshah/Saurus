import SwiftUI

// Styles use logical character offsets, so a reply never needs to replace the
// user's snapshot, selection, or subsequent reflow with server-side text.
struct CopyStyles {
  struct Span {
    let range: Range<Int>
    let style: CanvasScreen.Style
  }
  let coverage: ClosedRange<CopyBuffer.Point>
  var rows = [Int: [Span]]()

  func spans(at start: CopyBuffer.Point, length: Int) -> [Span] {
    guard let row = rows[start.row] else { return [] }
    return row.compactMap { span in
      let lo = max(0, span.range.lowerBound - start.col)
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
  // Copy mode is already interactive when this bounded, read-only
  // viewport request goes out. A server without VT formatting stays usable.
  func sampleCopyStyles(_ snapshot: CopyBuffer, blockID: String) {
    let sample = snapshot.sample
    let id = snapshot.snapshotID
    let owner = host
    let connection = owner.connectionGeneration
    guard let bridge = owner.bridge, let args = sample.args else { return }
    let key = UUID().uuidString
    owner.routes[key] = { [weak self, weak owner] msg in
      let payload = msg.object("payload")
      guard self?.copyBuffer?.snapshotID == id, payload["eof"] as? Bool != false,
        payload["id"] == nil, let content = payload["content"] as? String
      else { return }
      Task { @MainActor [weak self, weak owner] in
        let styles = await Task.detached(priority: .userInitiated) { sample.decode(content) }.value
        guard let styles, let self, let owner,
          self.host === owner, owner.connectionGeneration == connection, self.block?.id == blockID,
          self.copyBuffer?.snapshotID == id
        else { return }
        self.copyBuffer?.remember(styles)
      }
    }
    bridge.send("block.method", ["block_id": blockID, "method": "format", "args": args], id: key)
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak owner] in
      owner?.routes.removeValue(forKey: key)
    }
  }
}

extension TerminalSelectionColors {
  private func color(_ ink: CanvasScreen.Style.Ink, isText: Bool, isBold: Bool) -> Color {
    var slot: Int?
    if case .index(let n) = ink { slot = n }
    let rgb = ink.value
    if isText, let forcedPalette, (slot ?? 16) >= 16 {
      slot = forcedPalette.closestIndex([rgb >> 16, (rgb >> 8) & 255, rgb & 255])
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
