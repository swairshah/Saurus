import Foundation

struct FloatingPlacement {
  static let minimum = CGSize(width: 240, height: 150)
  static let initial: [CGFloat] = [0.225, 0.2, 0.55, 0.6]

  let size: CGSize
  var measured: Bool { size.width > 0 && size.height > 0 }

  func newWindow(cascade: Int) -> [CGFloat] {
    guard measured else { return Self.initial }
    let offset = CGFloat(cascade) * 28
    return bounds(center: CGPoint(x: size.width / 2 + offset, y: size.height / 2 + offset),
                  proposed: size)
  }

  func float(_ pane: CGRect) -> [CGFloat] {
    guard measured else { return Self.initial }
    return bounds(center: CGPoint(x: pane.midX, y: pane.midY), proposed: pane.size)
  }

  private func bounds(center: CGPoint, proposed: CGSize) -> [CGFloat] {
    let width = min(1, max(Self.minimum.width, min(proposed.width, size.width * 0.55)) / size.width)
    let height = min(1, max(Self.minimum.height, min(proposed.height, size.height * 0.6)) / size.height)
    return [
      min(1 - width, max(0, center.x / size.width - width / 2)),
      min(1 - height, max(0, center.y / size.height - height / 2)), width, height,
    ]
  }

  func frame(_ bounds: [CGFloat], move: CGSize = .zero, resize: CGSize = .zero) -> CGRect {
    guard measured, bounds.count == 4 else { return .zero }
    func axis(_ i: Int, length: CGFloat, delta: CGFloat, growth: CGFloat, minimum: CGFloat)
      -> (CGFloat, CGFloat)
    {
      let original = min(length, max(minimum, bounds[i + 2] * length))
      let origin = min(length - original, max(0, bounds[i] * length + delta))
      return (origin, min(length - origin, max(minimum, original + growth)))
    }
    let (x, width) = axis(0, length: size.width, delta: move.width, growth: resize.width,
                          minimum: Self.minimum.width)
    let (y, height) = axis(1, length: size.height, delta: move.height, growth: resize.height,
                           minimum: Self.minimum.height)
    return CGRect(x: x, y: y, width: width, height: height)
  }

  func normalized(_ frame: CGRect) -> [CGFloat]? {
    guard measured, frame.width > 0, frame.height > 0 else { return nil }
    let w = min(1, frame.width / size.width), h = min(1, frame.height / size.height)
    return [max(0, min(1 - w, frame.minX / size.width)),
            max(0, min(1 - h, frame.minY / size.height)), w, h]
  }

  // The floating window's center chooses a tile. Use the nearest edge in
  // that tile's own coordinates so a wide terminal can still dock vertically.
  func dock(_ bounds: [CGFloat], onto parts: [LayoutPart])
    -> (anchor: String, axis: String, side: String)?
  {
    guard bounds.count == 4 else { return nil }
    let area = measured ? size : CGSize(width: 1, height: 1)
    let x = (bounds[0] + bounds[2] / 2) * area.width
    let y = (bounds[1] + bounds[3] / 2) * area.height
    func distance(_ part: LayoutPart) -> CGFloat {
      let r = part.rect
      return hypot(max(0, r.minX - x, x - r.maxX), max(0, r.minY - y, y - r.maxY))
    }
    guard let target = parts.filter({ !$0.split }).min(by: { distance($0) < distance($1) }),
      target.rect.width > 0, target.rect.height > 0 else { return nil }
    let dx = (x - target.rect.midX) / target.rect.width
    let dy = (y - target.rect.midY) / target.rect.height
    let horizontal = abs(dx) >= abs(dy)
    return (target.id, horizontal ? "horizontal" : "vertical",
            (horizontal ? dx : dy) <= 0 ? "before" : "after")
  }
}

extension Workspace {
  // A nil result means this is not a layout action. Local commands are
  // silent at an edge, but a remote client needs an explicit rejection.
  func performPaneLayout(_ name: String, _ args: Object) -> Bool? {
    switch name {
    case "pane.resize": return resizePane(args)
    case "pane.move", "pane.move.left", "pane.move.right", "pane.move.up", "pane.move.down":
      let dir = args.text("direction").nonempty ?? String(name.split(separator: ".").last ?? "")
      return movePane(args.text("block_id").nonempty ?? block?.id ?? "", on: host, toward: dir)
    case "pane.float", "pane.new_floating": break
    default: return nil
    }
    let h = host
    guard h.connected, let id = args.text("block_id").nonempty ?? block?.id,
      !h.closingBlocks.contains(id), let tab = h.tabContaining(id) else { return false }
    let placement = FloatingPlacement(size: paneAreaSize)
    if name == "pane.new_floating" {
      guard let layout = terminalLayout(on: h, directory: directory(of: id, on: h))
      else { return false }
      let count = tab.layers.filter { $0.floating && !$0.minimized }.count
      h.openTerminal("session.new_layer", [
        "block_id": id, "layout": layout, "focus": true, "bounds": placement.newWindow(cascade: count),
      ])
      return true
    }
    guard tab.zoom.isEmpty, let tiled = tab.layers.first(where: { !$0.floating }),
      let source = tab.layers.first(where: { $0.blocks.contains { $0.id == id } }),
      !source.minimized else { return false }
    let parts = LayoutPart.collect(tiled.layout, size: paneAreaSize, gap: paneGap)
    if source.floating {
      let bounds = h.pendingLayerBounds[source.id]?.bounds ?? source.bounds
      guard let dock = placement.dock(bounds, onto: parts) else { return false }
      h.call("session.move_block", [
        "block_id": id, "anchor_block_id": dock.anchor, "direction": dock.axis,
        "side": dock.side, "ratio": 0.5,
      ])
    } else {
      guard tiled.blocks.count > 1, let pane = parts.first(where: { $0.id == id }) else { return false }
      h.call("session.float_block", ["block_id": id, "bounds": placement.float(pane.rect)])
    }
    return true
  }
}
