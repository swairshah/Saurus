import AppKit
import GhosttyTerminal

extension Workspace {
  func quickLook() {
    if preview.panel?.isKeyWindow == true {
      preview.close()
      return
    }
    guard let pane = block, let surface = host.surfaces[pane.id],
      let text = surface.session.readViewportText()
    else { return }
    let source = PreviewSource(self, host, pane)
    let view = surface.state.attachedPlatformView as? AccessibleTerminal
    let pointer = view?.linkOffset(in: text)
    let hover = pointer == nil ? nil : surface.hoveredLink
    let token = UUID()
    preview.request = token
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let list = VisibleLinks.scan(text)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.preview.request == token else { return }
        source.resolve(list, pointer: pointer, hovered: hover) { [weak self] selection in
          guard let self, self.preview.request == token, self.host === source.host,
            self.block?.id == pane.id
          else { return }
          if selection.links.isEmpty {
            self.show("No files or web links in this pane.")
            return
          }
          self.preview.show(selection, source: source, parent: self.window)
        }
      }
    }
  }
}

extension PreviewSource {
  func preview(_ link: PreviewLink) {
    guard let workspace, connected else { return }
    workspace.preview.show(LinkSelection(links: [link]), source: self, parent: workspace.window)
  }

  static func needsConfirmation(_ path: String) -> Bool {
    let ext = (path as NSString).pathExtension.lowercased()
    return ![
      "jpg", "jpeg", "png", "gif", "webp", "bmp", "tiff", "heic", "pdf", "txt", "md", "log",
      "csv", "json", "wav", "mp3", "m4a", "mov", "mp4",
    ].contains(ext)
  }

  func open(_ link: PreviewLink) {
    guard connected, let workspace, let h = host else { return }
    switch link {
    case .web(let url):
      switch OpenDestination.parse(url.absoluteString, remote: !local, policy: "never") {
      case .forward(let target, let port):
        PortForwards.shared.open(target, host: h, port: port, ws: workspace)
      case .web: workspace.activateLink(url.absoluteString)
      default: workspace.show("Link blocked")
      }
    case .file(let path):
      guard VisibleLinks.safeFile(path) else { return }
      if Self.needsConfirmation(path)
        || (local && FileManager.default.isExecutableFile(atPath: path))
      {
        let alert = NSAlert()
        alert.messageText =
          local ? "Open \(link.title)?" : "Download and open \(link.title) from \(label)?"
        alert.informativeText = path + "\n\nOnly open files you trust. This file type may run code."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: local ? "Open" : "Download and Open")
        guard alert.runModal() == .alertSecondButtonReturn, connected else { return }
      }
      if local {
        if !NSWorkspace.shared.open(link.localURL) {
          workspace.show("Couldn’t open \(link.title).")
        }
      } else {
        workspace.preview.show(
          LinkSelection(links: [link]), source: self, parent: workspace.window, download: true)
      }
    }
  }
}

extension AccessibleTerminal {
  func pointerCell(_ event: NSEvent?) -> TerminalViewportCell? {
    guard let window, let grid = terminalState?.surfaceSize, grid.cellWidthPixels > 0,
      grid.cellHeightPixels > 0
    else { return nil }
    let p = convert(event?.locationInWindow ?? window.mouseLocationOutsideOfEventStream, from: nil)
    guard bounds.contains(p) else { return nil }
    let scale = window.backingScaleFactor
    let x = Int(p.x * scale / CGFloat(grid.cellWidthPixels))
    let y = Int((bounds.height - p.y) * scale / CGFloat(grid.cellHeightPixels))
    guard x >= 0, y >= 0, x < Int(grid.columns), y < Int(grid.rows) else { return nil }
    return TerminalViewportCell(column: x, row: y)
  }

  func linkOffset(in text: String, event: NSEvent? = nil) -> Int? {
    guard let grid = terminalState?.surfaceSize, let cell = pointerCell(event) else { return nil }
    return VisibleLinks.location(
      in: text, row: cell.row, column: cell.column, columns: Int(grid.columns))
  }

  func handleLink(_ event: NSEvent, menu: Bool) -> Bool {
    let mods = event.modifierFlags.intersection([.command, .shift, .control, .option])
    guard
      menu
        ? (mods.isEmpty && terminalState?.selectionRegion == nil
          && terminalState?.isMouseCaptured != true)
        : (mods == .command || mods == [.command, .shift]),
      let source = linkSurface?.linkSource?(), let workspace = source.workspace,
      let text = session?.readViewportText(), let pointer = linkOffset(in: text, event: event)
    else { return false }
    let hovered = linkSurface?.hoveredLink
    if let hovered, PreviewLink.explicit(hovered) == nil { return false }
    let matches = VisibleLinks.scan(text).filter { NSLocationInRange(pointer, $0.range) }
    guard !matches.isEmpty || hovered != nil else { return false }
    let token = UUID()
    workspace.preview.request = token
    source.resolve(matches, pointer: pointer, hovered: hovered) {
      [weak self, weak workspace] selection in
      guard let self, let workspace, workspace.preview.request == token,
        self.window != nil, workspace.host === source.host, source.connected
      else { return }
      guard let link = selection.underPointer else {
        if !menu { workspace.show("No file found at this location.") }
        return
      }
      if menu {
        let actions = LinkMenu(link, source: source, clipboard: self.clipboard())
        let popup = actions.build()
        _ = withExtendedLifetime(actions) {
          popup.popUp(
            positioning: nil, at: self.convert(event.locationInWindow, from: nil), in: self)
        }
      } else if mods.contains(.shift) {
        source.preview(link)
      } else {
        source.open(link)
      }
    }
    return true
  }
}

@MainActor final class LinkMenu: NSObject {
  let source: PreviewSource
  let link: PreviewLink
  let clipboard: NSPasteboard
  init(_ link: PreviewLink, source: PreviewSource, clipboard: NSPasteboard) {
    self.link = link
    self.source = source
    self.clipboard = clipboard
  }
  func build() -> NSMenu {
    let menu = NSMenu()
    for (label, action) in [
      ("Open Link", #selector(open)), ("Quick Look", #selector(preview)),
      ("Copy Link", #selector(copyLink)),
    ] {
      let item = menu.addItem(withTitle: label, action: action, keyEquivalent: "")
      item.target = self
    }
    return menu
  }
  @objc private func copyLink() {
    clipboard.clearContents()
    clipboard.setString(link.value, forType: .string)
  }
  @objc private func preview() { source.preview(link) }
  @objc private func open() { source.open(link) }
}

// Mouse-reporting programs already get their input through Ghostty. On the
// active grid send only the completed gesture's coordinates, never clipboard
// text, a client-resolved URL or a stream of trackpad motion events.
@MainActor struct TerminalPointerGesture {
  private let source: PreviewSource
  private let selectionGeneration: UInt64
  private let anchor: TerminalViewportCell
  private let columns, rows: Int
  var dragged = false

  private static func canReport(_ state: TerminalViewState) -> Bool {
    guard !state.isMouseCaptured else { return false }
    guard let scroll = state.scrollbar else { return true }
    return scroll.offset + scroll.len >= scroll.total
  }

  static func endpoints(_ region: TerminalSelectionRegion)
    -> (TerminalViewportCell, TerminalViewportCell)?
  {
    // The public mouse protocol addresses the active grid. A rectangle or a
    // clipped range would describe different text on the other end.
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
      let state = view.terminalState, Self.canReport(state),
      let grid = state.surfaceSize, let anchor = view.pointerCell(event),
      let source = view.linkSurface?.linkSource?(), let host = source.host,
      source.connected, host.watching.contains(source.block)
    else { return nil }
    self.source = source
    selectionGeneration = host.selectionGeneration
    self.anchor = anchor
    columns = Int(grid.columns)
    rows = Int(grid.rows)
  }

  func finish(_ view: AccessibleTerminal, _ event: NSEvent) {
    guard source.connected, let host = source.host, host.selectionGeneration == selectionGeneration,
      host.surfaces[source.block] === view.linkSurface, host.watching.contains(source.block),
      !host.closingBlocks.contains(source.block), let state = view.terminalState,
      Self.canReport(state), let grid = state.surfaceSize,
      Int(grid.columns) == columns, Int(grid.rows) == rows,
      let end = view.pointerCell(event)
    else { return }

    let first, last: TerminalViewportCell
    // A small move inside one cell on mouse-up can leave a one-cell
    // highlight. Without a drag this is still an ordinary link click.
    if !view.linkPress, dragged || event.clickCount > 1, let region = state.selectionRegion {
      guard region.columns == columns, region.rows == rows, let cells = Self.endpoints(region)
      else { return }
      (first, last) = cells
    } else {
      guard anchor == end else { return }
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
}
