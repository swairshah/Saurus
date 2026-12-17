import AppKit
import GhosttyTerminal
import SwiftUI

enum TerminalLink: Equatable {
  case ignore
  case confirm(URL)
  case open(URL)
  static func decision(_ raw: String, policy: String) -> Self {
    guard !raw.isEmpty, raw.utf8.count <= 8192,
      raw.rangeOfCharacter(from: .controlCharacters) == nil,
      let url = URL(string: raw), let scheme = url.scheme?.lowercased(), url.user == nil,
      url.password == nil
    else { return .ignore }
    if ["http", "https"].contains(scheme) {
      return url.host?.isEmpty == false ? .open(url) : .ignore
    }
    if scheme == "mailto" {
      guard url.host == nil, let address = raw.removingPercentEncoding,
        address.rangeOfCharacter(from: .controlCharacters) == nil
      else { return .ignore }
      return .open(url)
    }
    guard
      !["file", "javascript", "data", "blob", "about", "x-apple.systempreferences"].contains(scheme)
    else { return .ignore }
    switch policy {
    case "never": return .ignore
    case "always": return .open(url)
    default: return .confirm(url)
    }
  }
}

extension Workspace {
  func activateLink(_ raw: String) {
    func open(_ url: URL) {
      if let link = SessionLink(url) {
        AppPresence.shared.openSessionLink(link)
      } else {
        NSWorkspace.shared.open(url)
      }
    }
    switch TerminalLink.decision(raw, policy: option("terminal.links.custom_schemes")) {
    case .ignore: show("Link blocked")
    case .open(let url): open(url)
    case .confirm(let url):
      let alert = NSAlert()
      let name = SessionLink(url) != nil ? "Saurus" :
        NSWorkspace.shared.urlForApplication(toOpen: url)?.deletingPathExtension().lastPathComponent
        ?? "another app"
      alert.messageText = "Open this link in \(name)?"
      alert.informativeText = url.absoluteString
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Open Link")
      if alert.runModal() == .alertSecondButtonReturn { open(url) }
    }
  }
}

extension Surface {
  func preferences(_ ws: Workspace) {
    configureClipboard(ws)
    display.configure(ws, self)
    selectionBackground =
      ws.enabled("terminal.selection.corners") ? NSColor(ws.background).cgColor : nil
    if let view = state.attachedPlatformView as? AccessibleTerminal {
      view.selectionCorners.background = selectionBackground
      view.selectionCorners.update(view)
    }
    let ms: Double = ws.enabled("terminal.resizing.smooth") ? 0 : 32
    var config = state.configuration
    config.resizeThrottleMilliseconds = ms
    config.scrollBehavior = ws.enabled("terminal.scrolling.smooth") ? .settlesOnRow : .rowAtATime
    state.configuration = config
    state.onOpenURL = { [weak ws, weak self] raw, _ in
      DispatchQueue.main.async { [weak ws, weak self] in
        guard let source = self?.linkSource?(), source.connected else { return }
        if let link = PreviewLink.explicit(raw) {
          // File URLs belong to the originating pane's host, just as they
          // do on Command-click. Keep the file-type and executable checks.
          source.open(link)
        } else {
          ws?.activateLink(raw)
        }
      }
      return true
    }
    state.onHoverLink = { [weak self] link in self?.hoveredLink = link }
  }
}

enum HighlightGeometry {
  static func rects(_ region: TerminalSelectionRegion, cell: CGSize) -> [CGRect] {
    let first = region.topLeft
    let last = region.bottomRight
    guard region.columns > 0, region.rows > 0, first.row >= 0, last.row >= first.row,
      last.row < region.rows,
      cell.width > 0, cell.height > 0
    else { return [] }
    let x = max(0, first.column)
    let end = min(region.columns, last.column + 1)
    func segment(_ left: Int, _ right: Int, _ top: Int, _ rows: Int) -> CGRect {
      CGRect(
        x: CGFloat(left) * cell.width, y: CGFloat(top) * cell.height,
        width: CGFloat(right - left) * cell.width, height: CGFloat(rows) * cell.height)
    }
    if region.isRectangle || first.row == last.row {
      return [segment(x, end, first.row, last.row - first.row + 1)]
    }
    return [
      segment(x, region.columns, first.row, 1),
      segment(0, region.columns, first.row + 1, last.row - first.row - 1),
      segment(0, end, last.row, 1),
    ].filter { $0.width > 0 && $0.height > 0 }
  }
}

extension AccessibleTerminal {
  func shine() {
    guard let state = terminalState,
      let region = state.selectionRegion, let metrics = state.surfaceSize,
      let container = layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      (UserDefaults.standard.dictionary(forKey: "preferences")?[
        "terminal.selection.play_animation_on_copy"] as? String) != "false"
    else { return }
    let scale = window?.backingScaleFactor ?? 1
    let cell = CGSize(
      width: CGFloat(metrics.cellWidthPixels) / scale,
      height: CGFloat(metrics.cellHeightPixels) / scale)
    let origin = metrics.centeredFrame(scale: scale).origin
    for area in HighlightGeometry.rects(region, cell: cell) {
      let rect = area.offsetBy(dx: origin.x, dy: origin.y)
      let glow = CAGradientLayer()
      let fg = NSColor.white
      glow.colors = [
        fg.withAlphaComponent(0.04).cgColor, fg.withAlphaComponent(0.45).cgColor,
        fg.withAlphaComponent(0.04).cgColor,
      ]
      glow.startPoint = CGPoint(x: 0, y: 0.5)
      glow.endPoint = CGPoint(x: 1, y: 0.5)
      glow.frame =
        container.isGeometryFlipped
        ? rect
        : CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
      glow.cornerRadius = selectionCorners.background == nil ? 0 : 3
      glow.opacity = 0
      let sweep = CABasicAnimation(keyPath: "locations")
      sweep.fromValue = [-0.65, -0.3, 0]
      sweep.toValue = [1, 1.3, 1.65]
      sweep.duration = 0.35
      let opacity = CABasicAnimation(keyPath: "opacity")
      opacity.fromValue = 1
      opacity.toValue = 0
      opacity.duration = 0.4
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      container.addSublayer(glow)
      glow.add(sweep, forKey: "shine")
      glow.add(opacity, forKey: "fade")
      CATransaction.commit()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { glow.removeFromSuperlayer() }
    }
  }
}
