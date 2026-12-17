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
  let rowsBelow: Int
  var region: VTRegion { VTRegion(rows: lines.count, above: screenOffset, below: rowsBelow) }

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
    let budget = min(VTRead.limit, max(32 * 1024, lines.count * columns * 8))
    return ["area": area, "format": "vt", "trim": true, "max_bytes": budget]
  }

  func decode(_ vt: String) -> CopyStyles? {
    func unpadded(_ text: String) -> Substring {
      var value = text[...]
      while value.last == " " { value.removeLast() }
      return value
    }
    guard vt.utf8.count <= VTRead.limit else { return nil }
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
    guard let snapshot = copyBuffer, let blockID = block?.id, host.bridge != nil,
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
    let cached = snapshot.formattedHistory
    let finish: (CopyStyles?, VTRead.History?) -> Void = { [weak self, weak owner] styles, history in
      guard let self, let owner, self.host === owner, owner.connectionGeneration == connection,
        self.block?.id == blockID, var current = self.copyBuffer, current.snapshotID == viewport.id,
        current.pendingStyles.removeValue(forKey: key) != nil
      else { return }
      if let styles {
        current.remember(styles)
        if current.columns == sample.columns, let history {
          current.formattedHistory = history
        }
      } else if cached != nil {
        current.formattedHistory = nil
      }
      self.copyBuffer = current
      if current.viewport != viewport {
        self.sampleCopyStyles()
      } else if styles == nil && cached != nil {
        // The stored result may have expired. Reissue this area once.
        self.sampleCopyStyles(neighbors: neighbors)
      } else if styles == nil && expanded {
        // A trimmed replay can have different absolute row numbers on the
        // server. Retry just the visible rows, relative to the live screen
        // at the bottom. Never substitute server text for the frozen copy.
        self.sampleCopyStyles(neighbors: false)
      }
    }
    let read = VTRead(
      host: owner, block: blockID, region: sample.region,
      current: { [weak self, weak owner] in
        guard let self, let owner else { return false }
        return self.host === owner && owner.connectionGeneration == connection
          && self.block?.id == blockID && self.copyBuffer?.snapshotID == viewport.id
          && self.copyBuffer?.pendingStyles[key] != nil
      }
    ) { content, history in
      guard let content else { return finish(nil, nil) }
      Task { @MainActor in
        let styles = await Task.detached(priority: .userInitiated) { sample.decode(content) }.value
        finish(styles, history)
      }
    }
    read.start(args, key: key, reusing: cached)
  }
}

extension TerminalSnapshotStyle {
  func apply(
    _ span: CopyStyles.Span, selection: Range<Int>?, to row: inout AttributedString
  ) {
    let style = span.style
    let (ink, paper) = cell(style)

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
