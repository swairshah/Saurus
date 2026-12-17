import Foundation
import Observation

// Resolve the split tree in window points. A split ratio divides the space
// left after its divider, so nested panes cannot just scale the server rect.
struct LayoutPart: Identifiable {
  let id: String
  let rect: CGRect
  let horizontal: Bool
  let ratio: Double
  let extent: CGFloat
  let limits: ClosedRange<Double>
  var split: Bool { extent > 0 }

  // Use the same divider gaps, outstanding moves and balance rules as
  // LayerView. The proposed tree is only for measuring the new terminal.
  static func newPane(
    in root: Object, anchor: String, axis: String, side: String, ratio: Double,
    size: CGSize, gap: CGFloat, pending: [String: Double], balance: Bool
  ) -> CGSize? {
    guard !anchor.isEmpty, size.width > 0, size.height > 0 else { return nil }
    let new = "pending-pane"
    func inserting(_ node: Object) -> Object {
      if node.text("block_id") == anchor {
        let leaf = ["block_id": new]
        return [
          "split_id": "pending-divider", "direction": axis, "ratio": ratio == 0 ? 0.5 : ratio,
          "before": side == "before" ? leaf : node,
          "after": side == "after" ? leaf : node,
        ]
      }
      guard !node.text("split_id").isEmpty else { return node }
      var result = node
      result["before"] = inserting(node.object("before"))
      result["after"] = inserting(node.object("after"))
      return result
    }
    let tree = inserting(root)
    var ratios = pending
    if balance {
      let plan = SplitBalance(tree).changes(since: SplitBalance(root), pending: pending)
      for move in plan.moves where pending[move.id] == nil { ratios[move.id] = move.even }
    }
    return collect(tree, size: size, gap: gap, pending: ratios).first { $0.id == new }?.rect.size
  }

  var center: CGFloat {
    let length = horizontal ? rect.width : rect.height
    return (horizontal ? rect.minX : rect.minY) + ratio * extent + (length - extent) / 2
  }

  static func collect(
    _ root: Object, size: CGSize = .zero, gap: CGFloat = 0,
    pending: [String: Double] = [:], bounds: [CGFloat] = []
  ) -> [LayoutPart] {
    var parts = [LayoutPart]()
    let measured = size.width > 0 && size.height > 0
    let area: CGRect
    if measured {
      area = CGRect(origin: .zero, size: size)
    } else if bounds.count == 4 {
      area = CGRect(x: bounds[0], y: bounds[1], width: bounds[2], height: bounds[3])
    } else {
      area = CGRect(x: 0, y: 0, width: 1, height: 1)
    }
    let gap = measured ? gap : 0
    func visit(_ node: Object, _ frame: CGRect) -> CGSize {
      guard let id = node.text("split_id").nonempty else {
        if let block = node.text("block_id").nonempty {
          parts.append(LayoutPart(id: block, rect: frame, horizontal: false, ratio: 0,
                                  extent: 0, limits: 0...1))
        }
        return CGSize(width: 165, height: 120)
      }
      let x = node.text("direction") == "horizontal"
      let length = x ? frame.width : frame.height
      let extent = max(length - gap, length * 0.5, 0.000001)
      let ratio = min(1, max(0, pending[id] ?? (node["ratio"] as? Double) ?? 0.5))
      let (before, _) = frame.divided(atDistance: ratio * extent, from: x ? .minXEdge : .minYEdge)
      var (after, _) = frame.divided(atDistance: (1 - ratio) * extent, from: x ? .maxXEdge : .maxYEdge)
      // Normalized server rectangles scale each extent independently,
      // then advance the second origin by the first extent.
      if !measured {
        if x { after.origin.x = before.maxX } else { after.origin.y = before.maxY }
      }
      let a = visit(node.object("before"), before)
      let b = visit(node.object("after"), after)
      let lo = x ? a.width : a.height
      let hi = x ? b.width : b.height
      // If the window is already too small, don't jump to an impossible
      // minimum or reverse the direction the user requested.
      let lower = Double(lo / extent), upper = 1 - Double(hi / extent)
      let limits = measured ? (lower <= upper ? lower...upper : ratio...ratio) : 0.01...0.99
      parts.append(LayoutPart(id: id, rect: frame, horizontal: x, ratio: ratio,
                              extent: extent, limits: limits))
      return x ? CGSize(width: lo + gap + hi, height: max(a.height, b.height))
               : CGSize(width: max(a.width, b.width), height: lo + gap + hi)
    }
    _ = visit(root, area)
    return parts
  }

  // Dividers are in postorder. Prefer the one touching the requested side
  // of the pane. Only a resize can use the opposite edge at a window border.
  static func divider(
    in parts: [LayoutPart], block: String, toward direction: String, fallback: Bool
  ) -> LayoutPart? {
    guard let leaf = parts.first(where: { !$0.split && $0.id == block }) else { return nil }
    let x = direction == "left" || direction == "right"
    let increasing = direction == "right" || direction == "down"
    let point = CGPoint(x: leaf.rect.midX, y: leaf.rect.midY)
    var opposite: LayoutPart?
    for part in parts where part.split && part.horizontal == x && part.rect.contains(point) {
      if (part.center > (x ? point.x : point.y)) == increasing { return part }
      if opposite == nil { opposite = part }
    }
    return fallback ? opposite : nil
  }

  func resized(by delta: Double) -> Double {
    if delta > 0 { return max(ratio, min(ratio + delta, limits.upperBound)) }
    return min(ratio, max(ratio + delta, limits.lowerBound))
  }
}

extension Tab {
  // Resolve a local shortcut against the displayed split tree before the
  // next keyDown. Session-scoped API requests still use the server's tab.
  func paneTarget(
    from key: String, action: String, direction: String, wrap: Bool, pending: [String: Double] = [:],
    pendingBounds: [String: [CGFloat]] = [:]
  ) -> String? {
    let sequential = action == "pane.focus_next" || action == "pane.focus_previous"
    let panes = layers.filter { !$0.minimized }.flatMap { layer in
      LayoutPart.collect(layer.layout, pending: pending, bounds: pendingBounds[layer.id] ?? layer.bounds)
    }.filter { !$0.split }
    guard let i = panes.firstIndex(where: { $0.id == key }) else { return nil }
    if sequential {
      let next = i + (action == "pane.focus_next" ? 1 : -1)
      guard wrap || panes.indices.contains(next) else { return key }
      return panes[(next + panes.count) % panes.count].id
    }
    guard ["left", "right", "up", "down"].contains(direction) else { return nil }
    let horizontal = direction == "left" || direction == "right"
    let forward = direction == "right" || direction == "down"
    func nearest(_ source: CGRect) -> String? {
      var best = CGFloat.infinity
      var target: String?
      for pane in panes where pane.id != key {
        let rect = pane.rect
        if horizontal {
          guard forward ? rect.minX >= source.maxX : rect.maxX <= source.minX else { continue }
        } else {
          guard forward ? rect.minY >= source.maxY : rect.maxY <= source.minY else { continue }
        }
        let x = rect.minX - source.minX, y = rect.minY - source.minY
        let distance = x * x + y * y
        if distance <= best {
          target = pane.id
          best = distance
        }
      }
      return target
    }
    let source = panes[i].rect
    if let target = nearest(source) { return target }
    guard wrap else { return key }
    let delta: CGFloat = forward ? -1 : 1
    return nearest(source.offsetBy(dx: horizontal ? delta : 0, dy: horizontal ? 0 : delta)) ?? key
  }
}

extension Workspace {
  // Compact panes meet at the divider. Its drag target overlays both panes.
  var paneGap: CGFloat { compactPanes ? 0 : 8 }

  func resizePane(_ args: Object) -> Bool {
    let h = host
    guard h.bridge != nil, h.connected,
      let id = args.text("block_id").nonempty ?? block?.id,
      !h.closingBlocks.contains(id), let tab = h.tabContaining(id), tab.tiledZoom.isEmpty,
      let layer = tab.layers.first(where: { $0.blocks.contains { $0.id == id } }),
      !layer.floating else { return false }
    let direction = args.text("direction")
    let parts = LayoutPart.collect(
      layer.layout, size: paneAreaSize, gap: paneGap, pending: h.requestedRatios)
    guard let part = LayoutPart.divider(in: parts, block: id, toward: direction, fallback: true)
    else { return false }
    let amount = (ClientActions.number(args, "amount") ?? 5) / 100
    let ratio = part.resized(by: direction == "left" || direction == "up" ? -amount : amount)
    guard ratio != part.ratio else { return true }
    h.resizeDivider(part.id, block: id, ratio: ratio)
    return true
  }
}

// Render the newest pointer or key position locally. Keep at most one
// request in flight per divider. The response and the snapshot reflecting
// its revision can arrive in either order.
@MainActor @Observable final class DividerMoves {
  private struct Move {
    let token = UUID().uuidString
    let block: String
    let sent: Double
    var revision: Int?
  }
  @ObservationIgnored private var requests = [String: Move]()
  private(set) var ratios = [String: Double]()

  func reset() {
    requests.removeAll()
    ratios.removeAll()
  }

  func propose(_ id: String, block: String, ratio: Double) -> String? {
    ratios[id] = ratio
    if let move = requests[id], move.revision == nil { return nil }
    let move = Move(block: block, sent: ratio)
    requests[id] = move
    return move.token
  }

  func acknowledge(_ id: String, token: String, reply: Object, on host: Host) {
    guard let move = requests[id], move.token == token else { return }
    if let error = reply.object("error").text("message").nonempty {
      discard(id)
      if host.hasPane(move.block) { host.workspace?.show(error) }
    } else if let latest = ratios[id], latest != move.sent {
      discard(id)
      host.resizeDivider(id, block: move.block, ratio: latest)
    } else if let revision = reply.object("payload")["revision"] as? Int {
      requests[id]?.revision = revision
      reconcile(host.sessions)
    } else {
      discard(id)
    }
  }

  func reconcile(_ sessions: [Session]) {
    guard !requests.isEmpty else { return }
    var live = Set<String>()
    for session in sessions {
      for layer in session.tabs.flatMap(\.layers) {
        for divider in SplitBalance(layer.layout).dividers {
          guard let move = requests[divider.id], layer.blocks.contains(where: { $0.id == move.block })
          else { continue }
          if let revision = move.revision, session.revision == 0 || session.revision >= revision { continue }
          live.insert(divider.id)
        }
      }
    }
    for id in requests.keys where !live.contains(id) { discard(id) }
  }

  private func discard(_ id: String) {
    requests[id] = nil
    ratios[id] = nil
  }
}

extension Host {
  var requestedRatios: [String: Double] {
    pendingSplitRatios.merging(dividerMoves.ratios) { _, manual in manual }
  }

  func resizeDivider(_ id: String, block: String, ratio: Double) {
    guard let bridge, connected, hasPane(block) else { return }
    pendingSplitRatios[id] = nil
    guard let token = dividerMoves.propose(id, block: block, ratio: ratio) else { return }
    routes[token] = { [weak self] reply in
      guard let self else { return }
      self.dividerMoves.acknowledge(id, token: token, reply: reply, on: self)
    }
    bridge.send("session.resize_pane", ["block_id": block, "split_id": id, "ratio": ratio], id: token)
  }

  func tabContaining(_ id: String) -> Tab? {
    if let tab, tab.blocks.contains(where: { $0.id == id }) { return tab }
    return sessions.lazy.flatMap(\.tabs).first { $0.blocks.contains { $0.id == id } }
  }
}
