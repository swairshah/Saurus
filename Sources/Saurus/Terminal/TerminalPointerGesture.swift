import AppKit
import CryptoKit
import GhosttyTerminal

// Mouse-reporting programs already receive input through Ghostty. For
// selections, report one completed gesture on the originating connection.
@MainActor struct TerminalPointerGesture {
  private let source: PreviewSource
  private let selectionGeneration: UInt64
  private let anchor: TerminalViewportCell
  private let columns, rows, initialTop: Int
  private let alternate: Bool
  private var dragged = false
  private var forwardAnchor, backwardAnchor: TerminalViewportCell?

  // Both terminals can retain different amounts of history. Use the top of
  // the live grid as a common origin instead of an absolute scrollbar row.
  static func topRow(_ scroll: TerminalScrollbar?) -> Int {
    guard let scroll, scroll.total > scroll.len else { return 0 }
    let history = scroll.total - scroll.len
    return scroll.offset < history ? -Int(clamping: history - scroll.offset) : 0
  }

  static func endpoints(_ region: TerminalSelectionRegion)
    -> (TerminalViewportCell, TerminalViewportCell)?
  {
    // Legacy mouse events can only reproduce a linear selection within
    // the viewport. Changing the server's viewport here would move it for
    // every viewer and could send wheel input to a running program.
    guard !region.isClippedAtTop, !region.isClippedAtBottom, !region.isRectangle else { return nil }
    let first = region.topLeft
    let last = region.bottomRight
    if first != last { return (first, last) }
    // A press and release in the same cell is a click. Reverse drags exclude
    // their starting cell, so a drag back one cell selects exactly one glyph.
    if first.column + 1 < region.columns {
      return (TerminalViewportCell(column: first.column + 1, row: first.row), first)
    }
    if first.row + 1 < region.rows {
      return (TerminalViewportCell(column: 0, row: first.row + 1), first)
    }
    return nil
  }

  init?(_ view: AccessibleTerminal, _ event: NSEvent) {
    guard !event.modifierFlags.contains([.command, .shift]),
      let state = view.terminalState, !state.isMouseCaptured,
      let grid = state.surfaceSize, let anchor = view.pointerCell(event),
      let source = view.linkSurface?.linkSource?(), let host = source.host,
      source.connected, host.watching.contains(source.block)
    else { return nil }
    initialTop = Self.topRow(state.scrollbar)
    guard initialTop == 0 || host.supportsSelectionRanges else { return nil }
    alternate = view.linkSurface?.display.alternateScreen == true
    self.source = source
    selectionGeneration = host.selectionGeneration
    self.anchor = anchor
    columns = Int(grid.columns)
    rows = Int(grid.rows)
  }

  // Ghostty rounds a press to a glyph boundary based on the direction of
  // the drag. Save that corner while it is visible, before autoscroll can
  // clip it. Only the first movement in each direction needs a grid read.
  mutating func drag(_ view: AccessibleTerminal, _ event: NSEvent) {
    dragged = true
    guard source.host?.supportsSelectionRanges == true, let state = view.terminalState,
      let cell = view.pointerCell(event)
    else { return }
    let top = Self.topRow(state.scrollbar)
    let dy = top + cell.row - initialTop - anchor.row
    let forward = dy > 0 || (dy == 0 && cell.column > anchor.column)
    guard dy != 0 || cell.column != anchor.column,
      (forward ? forwardAnchor : backwardAnchor) == nil,
      let region = state.selectionRegion, !region.isRectangle,
      !region.isClippedAtTop, !region.isClippedAtBottom
    else { return }
    var corner = forward ? region.topLeft : region.bottomRight
    corner.row += top - initialTop
    if forward { forwardAnchor = corner } else { backwardAnchor = corner }
  }

  func finish(_ view: AccessibleTerminal, _ event: NSEvent) {
    guard source.connected, let host = source.host, host.selectionGeneration == selectionGeneration,
      host.surfaces[source.block] === view.linkSurface, host.watching.contains(source.block),
      !host.closingBlocks.contains(source.block), let state = view.terminalState,
      !state.isMouseCaptured, view.linkSurface?.display.alternateScreen == alternate,
      let grid = state.surfaceSize, Int(grid.columns) == columns, Int(grid.rows) == rows
    else { return }
    let top = Self.topRow(state.scrollbar)

    let first, last: TerminalViewportCell
    // A small move inside one cell on mouse-up can leave a one-cell
    // highlight. Without a drag this is still an ordinary link click.
    if !view.linkPress, dragged || event.clickCount > 1, let region = state.selectionRegion {
      guard region.columns == columns, region.rows == rows else { return }
      if host.supportsSelectionRanges {
        let corner = region.isClippedAtBottom ? backwardAnchor : forwardAnchor
        guard let range = SelectionRange(region, top: top, anchor: corner ?? anchor, initialTop: initialTop),
          let text = state.surface?.readSelection()
        else { return }
        report(host, range, text: text)
        return
      }
      guard top == 0, initialTop == 0, let cells = Self.endpoints(region) else { return }
      (first, last) = cells
    } else {
      guard let end = view.pointerCell(event), anchor == end, initialTop == top else { return }
      if host.supportsSelectionRanges {
        let firstCell = anchor.row * columns
        let cells = firstCell...(firstCell + columns - 1)
        guard let row = state.surface?.readCells(cells, columns: columns, viewport: true) else { return }
        report(host, SelectionRange(link: anchor, top: top), text: row.text)
        return
      }
      guard top == 0 else { return }
      (first, last) = (anchor, end)
    }
    for (action, cell) in [("press", first), ("release", last)] {
      // Shift keeps the press out of the PTY if the remote program turned
      // on mouse reporting between the last frame and this request.
      let payload: Object = [
        "action": action, "button": "left", "mods": "shift", "x": cell.column, "y": cell.row,
      ]
      host.call("block.event", [
        "session_id": source.session, "block_id": source.block,
        "event": ["type": "mouse", "payload": payload] as Object,
      ])
    }
  }

  private func report(_ host: Host, _ range: SelectionRange, text: String) {
    // Verify the result against the terminal, without reading the clipboard
    // or sending the client's text or URL back to the host.
    var bytes = Data(text.utf8)
    while let last = bytes.last, last == 32 || last == 9 || last == 10 || last == 13 {
      bytes.removeLast()
    }
    guard !bytes.isEmpty else { return }
    var args: Object = [
      "session_id": source.session, "block_id": source.block,
      "columns": columns, "rows": rows, "alternate": alternate,
      "sha256": Data(SHA256.hash(data: bytes)).base64EncodedString(),
      "from": ["x": range.start.column, "y": range.start.row],
      "kind": range.end == nil ? "link" : "selection",
    ]
    if let end = range.end {
      args["to"] = ["x": end.column, "y": end.row]
      args["rectangle"] = range.rectangle
    }
    host.call("saurus.selection", args)
  }
}

// Ghostty clips an offscreen corner to the viewport edge. For a drag that
// crosses the viewport, the original press supplies the missing endpoint.
struct SelectionRange {
  let start: TerminalViewportCell
  let end: TerminalViewportCell?
  let rectangle: Bool

  init(link: TerminalViewportCell, top: Int) {
    start = TerminalViewportCell(column: link.column, row: top + link.row)
    end = nil
    rectangle = false
  }

  init?(_ region: TerminalSelectionRegion, top: Int, anchor: TerminalViewportCell, initialTop: Int) {
    guard !(region.isClippedAtTop && region.isClippedAtBottom) else { return nil }
    var first = region.topLeft
    var last = region.bottomRight
    first.row += top
    last.row += top
    let original = initialTop + anchor.row
    if region.isClippedAtTop {
      guard original < top else { return nil }
      first.row = original
      if !region.isRectangle { first.column = anchor.column }
    } else if region.isClippedAtBottom {
      guard original >= top + region.rows else { return nil }
      last.row = original
      if !region.isRectangle { last.column = anchor.column }
    }
    start = first
    end = last
    rectangle = region.isRectangle
  }
}
