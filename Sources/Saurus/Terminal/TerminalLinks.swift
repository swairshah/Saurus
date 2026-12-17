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
        workspace.openForwards.open(target, host: h, port: port, ws: workspace)
      case .signIn:
        workspace.receiveOpen(url.absoluteString, from: h, fromNetwork: false)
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

extension VisibleLinks {
  // An explicit OSC 8 destination takes precedence over its displayed text.
  // Session links are navigation targets, never Quick Look candidates.
  static func sessionURL(in text: String, pointer: Int, hovered: String?) -> URL? {
    let raw: String
    if let hovered {
      raw = hovered
    } else {
      guard text.range(of: "://session/", options: .caseInsensitive) != nil else { return nil }
      let source = text as NSString
      let range = NSRange(location: 0, length: source.length)
      guard let match = token.matches(in: text, range: range).first(where: {
        NSLocationInRange(pointer, $0.range)
      }) else { return nil }
      raw = unwrapped(source.substring(with: match.range))
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }
    guard let url = URL(string: raw), SessionLink(url) != nil else { return nil }
    return url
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
    let frame = grid.centeredFrame(scale: scale)
    let point = CGPoint(x: p.x, y: bounds.height - p.y)
    guard frame.contains(point) else { return nil }
    let x = Int((point.x - frame.minX) * scale / CGFloat(grid.cellWidthPixels))
    let y = Int((point.y - frame.minY) * scale / CGFloat(grid.cellHeightPixels))
    return TerminalViewportCell(column: x, row: y)
  }

  func linkOffset(in text: String, event: NSEvent? = nil) -> Int? {
    guard let grid = terminalState?.surfaceSize, let cell = pointerCell(event) else { return nil }
    return VisibleLinks.location(
      in: text, row: cell.row, column: cell.column, columns: Int(grid.columns))
  }

  private func sessionURL(in text: String, pointer: Int, hovered: String?, event: NSEvent) -> URL? {
    if let hovered {
      return VisibleLinks.sessionURL(in: text, pointer: pointer, hovered: hovered)
    }
    // The viewport reader separates every physical row. Ghostty's screen
    // reader preserves hard breaks and joins only the soft wraps. Restrict
    // matching to the visible text and reject a stale scrollbar offset.
    let visible = text.replacingOccurrences(of: "\n", with: "")
    guard visible.range(of: "://session/", options: .caseInsensitive) != nil else { return nil }
    guard let state = terminalState,
      let screen = state.surface?.readScreenText(fromRow: Int(state.scrollbar?.offset ?? 0))
    else { return VisibleLinks.sessionURL(in: text, pointer: pointer, hovered: nil) }
    let lines = String(screen.prefix(text.utf16.count))
    guard lines.replacingOccurrences(of: "\n", with: "").hasPrefix(visible),
      let offset = linkOffset(in: lines, event: event),
      let url = VisibleLinks.sessionURL(in: lines, pointer: offset, hovered: nil),
      visible.contains(url.absoluteString)
    else { return nil }
    return url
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
    if let url = sessionURL(in: text, pointer: pointer, hovered: hovered, event: event) {
      func open() {
        guard workspace.host === source.host, source.connected else { return }
        workspace.activateLink(url.absoluteString)
      }
      if menu {
        let actions = LinkMenu(value: url.absoluteString, clipboard: clipboard(), open: open)
        actions.popUp(at: event, in: self)
      } else if mods == .command {
        open()
      }
      return true
    }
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
        actions.popUp(at: event, in: self)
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
  private let value: String
  private let clipboard: NSPasteboard
  private let openAction: () -> Void
  private let previewAction: (() -> Void)?
  init(value: String, clipboard: NSPasteboard, open: @escaping () -> Void,
       preview: (() -> Void)? = nil) {
    self.value = value
    self.clipboard = clipboard
    self.openAction = open
    self.previewAction = preview
  }
  convenience init(_ link: PreviewLink, source: PreviewSource, clipboard: NSPasteboard) {
    self.init(value: link.value, clipboard: clipboard,
      open: { source.open(link) }, preview: { source.preview(link) })
  }
  func popUp(at event: NSEvent, in view: NSView) {
    let menu = build()
    _ = withExtendedLifetime(self) {
      menu.popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
    }
  }
  func build() -> NSMenu {
    let menu = NSMenu()
    func add(_ title: String, _ action: Selector) {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    add("Open Link", #selector(open))
    if previewAction != nil { add("Quick Look", #selector(preview)) }
    add("Copy Link", #selector(copyLink))
    return menu
  }
  @objc private func copyLink() {
    clipboard.clearContents()
    clipboard.setString(value, forType: .string)
  }
  @objc private func preview() { previewAction?() }
  @objc private func open() { openAction() }
}
