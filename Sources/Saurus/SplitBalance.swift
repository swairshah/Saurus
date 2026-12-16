import Foundation

// Count consecutive splits on the same axis. A stack of rows still occupies
// one column, regardless of how many panes are inside it (and vice versa).
struct SplitBalance {
  struct Divider {
    let id, block: String
    let current, even: Double
    var isEven: Bool { abs(current - even) < 0.01 }
  }

  private(set) var dividers = [Divider]()

  init(_ root: Object) {
    _ = measure(root)
  }

  private mutating func measure(_ node: Object) -> (axis: String, count: Int, block: String)? {
    if let block = node.text("block_id").nonempty { return ("", 1, block) }
    guard let id = node.text("split_id").nonempty, let axis = node.text("direction").nonempty,
      let left = measure(node.object("before")), let right = measure(node.object("after"))
    else { return nil }
    let a = left.axis == axis ? left.count : 1
    let b = right.axis == axis ? right.count : 1
    dividers.append(Divider(
      id: id, block: left.block, current: node["ratio"] as? Double ?? 0.5,
      even: Double(a) / Double(a + b)))
    return (axis, a + b, left.block)
  }

  // A divider away from its previous even position was placed deliberately.
  // Only an explicit Balance Splits overrides it. A slow server may still be
  // reporting the previous ratio while our last resize is in flight.
  func changes(since old: SplitBalance? = nil, pending: [String: Double] = [:])
    -> (moves: [Divider], overridesRatio: Bool)
  {
    var prior = [String: Divider]()
    for divider in old?.dividers ?? [] { prior[divider.id] = divider }
    var overridesRatio = false
    let moves = dividers.filter { divider in
      if let existing = prior[divider.id], !existing.isEven, pending[divider.id] == nil {
        return false
      }
      let current = pending[divider.id] ?? divider.current
      guard abs(current - divider.even) > 0.000001 else { return false }
      if old != nil, prior[divider.id] == nil, abs(divider.current - 0.5) > 0.000001 {
        overridesRatio = true
      }
      return true
    }
    return (moves, overridesRatio)
  }
}

extension Host {
  func applySplitBalance(_ moves: [SplitBalance.Divider]) {
    guard let bridge else { return }
    for move in moves {
      if dividerMoves.ratios[move.id] != nil {
        resizeDivider(move.id, block: move.block, ratio: move.even)
        continue
      }
      let token = UUID().uuidString
      pendingSplitRatios[move.id] = move.even
      routes[token] = { [weak self] reply in
        guard let self, self.pendingSplitRatios[move.id] == move.even,
          let error = reply.object("error").text("message").nonempty else { return }
        self.pendingSplitRatios[move.id] = nil
        // The next split or close can retire a divider before its resize
        // reaches the server. It no longer needs an adjustment.
        if self.connected && self.hasPane(move.block)
          && !error.contains("no matching split") && !error.contains("no matching border")
        {
          self.workspace?.show(error)
        }
      }
      bridge.send("session.resize_pane",
        ["block_id": move.block, "split_id": move.id, "ratio": move.even], id: token)
    }
  }
}

extension Workspace {
  func autobalance(_ h: Host, priorTabs: [String: Tab]) {
    guard h.connected, h === host, let session = h.session,
      enabled("interface.splits_focus.autobalance")
    else {
      h.pendingSplitRatios.removeAll()
      return
    }
    var waiting = Set<String>()
    var overridden = false
    let pending = h.pendingSplitRatios
    for tab in session.tabs {
      guard let previous = priorTabs[tab.id] else { continue }
      for layer in tab.layers {
        guard let old = previous.layers.first(where: { $0.id == layer.id }) else { continue }
        let changed = layer.blocks.count != old.blocks.count
        guard changed || !pending.isEmpty else { continue }
        let layout = SplitBalance(layer.layout)
        if !pending.isEmpty {
          for divider in layout.dividers {
            if let ratio = pending[divider.id], abs(ratio - divider.current) > 0.000001 {
              waiting.insert(divider.id)
            }
          }
        }
        guard changed,
          AppPresence.shared.balancesSplits(self, host: h.id, session: session.id) else { continue }
        let plan = layout.changes(since: SplitBalance(old.layout), pending: pending)
        let automatic = plan.moves.filter { h.dividerMoves.ratios[$0.id] == nil }
        h.applySplitBalance(automatic)
        waiting.formUnion(automatic.map(\.id))
        overridden = overridden || plan.overridesRatio
      }
    }
    if !pending.isEmpty { h.pendingSplitRatios = h.pendingSplitRatios.filter { waiting.contains($0.key) } }
    if overridden {
      show("To keep your split ratio, turn off Autobalance splits in Settings → Interface → Splits & Focus.")
    }
  }
}
