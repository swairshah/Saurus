import AppKit
import GhosttyTerminal

extension HighlightGeometry {
  // Each cutout occupies only the outer corner of a selected cell. A wrapped
  // line shares an edge with the next line, so rounding every row leaves gaps.
  struct Corner: Equatable {
    let point: CGPoint
    let dx, dy: CGFloat
  }
  static func corners(_ region: TerminalSelectionRegion, cell: CGSize) -> [Corner] {
    let boxes = rects(region, cell: cell)
    var result = [Corner]()
    for rect in boxes where rect.width > 0 && rect.height > 0 {
      for dx: CGFloat in [1, -1] {
        for dy: CGFloat in [1, -1] {
          let x = dx > 0 ? rect.minX : rect.maxX
          let y = dy > 0 ? rect.minY : rect.maxY
          if (dy > 0 && region.isClippedAtTop && y == boxes.first?.minY)
            || (dy < 0 && region.isClippedAtBottom && y == boxes.last?.maxY)
          {
            continue
          }
          let adjacent = CGPoint(x: x + cell.width * dx / 2, y: y - cell.height * dy / 2)
          if boxes.contains(where: { $0.contains(adjacent) }) { continue }
          result.append(Corner(point: CGPoint(x: x, y: y), dx: dx, dy: dy))
        }
      }
    }
    return result
  }
  static func cutouts(_ region: TerminalSelectionRegion, cell: CGSize) -> CGPath {
    let path = CGMutablePath()
    let radius = min(5, cell.width * 0.34, cell.height * 0.2)
    for edge in corners(region, cell: cell) {
      let x = edge.point.x
      let y = edge.point.y
      let sx = radius * edge.dx
      let sy = radius * edge.dy
      path.move(to: edge.point)
      path.addLine(to: CGPoint(x: x + sx, y: y))
      path.addCurve(
        to: CGPoint(x: x, y: y + sy),
        control1: CGPoint(x: x + sx * 0.447715, y: y),
        control2: CGPoint(x: x, y: y + sy * 0.447715))
      path.closeSubpath()
    }
    return path
  }
}

// libghostty keeps ownership of selection, word boundaries and clipboard data.
// Draw just the exposed background corners above its rectangular selection.
@MainActor final class SelectionCorners {
  private let overlay = CAShapeLayer()
  private var previous: TerminalSelectionRegion?
  private var previousCell = CGSize.zero
  private var previousOrigin = CGPoint.zero
  private var scheduled = false
  var background: CGColor? {
    didSet {
      if background == nil { clear() }
      previous = nil
    }
  }
  func update(_ view: AccessibleTerminal) {
    guard background != nil, !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self, weak view] in
      guard let self else { return }
      self.scheduled = false
      if let view { self.draw(view) }
    }
  }
  private func clear() {
    previous = nil
    overlay.removeFromSuperlayer()
  }
  private func draw(_ view: AccessibleTerminal) {
    guard let background, let layer = view.layer, let window = view.window,
      window.isVisible, !view.isHiddenOrHasHiddenAncestor,
      let state = view.terminalState, let metrics = state.surfaceSize,
      let region = state.selectionRegion
    else {
      clear()
      return
    }
    let scale = window.backingScaleFactor
    let cell = CGSize(
      width: CGFloat(metrics.cellWidthPixels) / scale,
      height: CGFloat(metrics.cellHeightPixels) / scale)
    let origin = metrics.centeredFrame(scale: scale).origin
    if previous != region || cell != previousCell || overlay.frame != layer.bounds
      || previousOrigin != origin
      || overlay.superlayer !== layer
    {
      previous = region
      previousCell = cell
      previousOrigin = origin
      let path = HighlightGeometry.cutouts(region, cell: cell)
      var transform = layer.isGeometryFlipped
        ? CGAffineTransform(translationX: origin.x, y: origin.y)
        : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: origin.x, ty: layer.bounds.height - origin.y)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      overlay.fillColor = background
      overlay.contentsScale = scale
      overlay.frame = layer.bounds
      overlay.path = path.copy(using: &transform)
      if overlay.superlayer !== layer { layer.addSublayer(overlay) }
      CATransaction.commit()
    }
    // Scrollback or terminal output can move the selection without a mouse event.
    if !scheduled {
      scheduled = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) { [weak self, weak view] in
        guard let self else { return }
        self.scheduled = false
        if let view { self.draw(view) }
      }
    }
  }
}
