import Foundation

// A single gesture sends one move per tab. Intermediate snapshots can
// temporarily split a range. Keep the most recent local order until the
// last move's revision arrives, without buffering terminal or pane changes.
final class PendingTabOrder {
  var desired: [String]
  var received: [String]
  var remaining = 0
  var revision = 0
  var failed = false

  init(_ ids: [String]) {
    desired = ids
    received = ids
  }
}

extension Session {
  fileprivate mutating func applyTabOrder(_ ids: [String]) -> Bool {
    guard ids.count == tabs.count else { return false }
    var byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let ordered = ids.compactMap { byID.removeValue(forKey: $0) }
    guard ordered.count == tabs.count else { return false }
    if let selected = tab { active = selected.id }
    tabs = ordered
    return true
  }
}

extension Host {
  func reconcileTabOrders() {
    for (id, order) in pendingTabOrders {
      guard let i = sessions.firstIndex(where: { $0.id == id }),
        order.remaining > 0 || sessions[i].revision < order.revision
      else {
        pendingTabOrders[id] = nil
        continue
      }
      order.received = sessions[i].tabs.map(\.id)
      // A close, insertion or transfer takes precedence over our preview.
      if !sessions[i].applyTabOrder(order.desired) { pendingTabOrders[id] = nil }
    }
  }
}

extension Workspace {
  @discardableResult
  func reorderTabs(_ ids: [String], in session: String, before: String?, on h: Host) -> Bool {
    guard h.connected, let bridge = h.bridge,
      let i = h.sessions.firstIndex(where: { $0.id == session })
    else { return false }
    let current = h.sessions[i].tabs.map(\.id)
    let moving = Set(ids)
    guard !moving.isEmpty, moving.count == ids.count else { return false }
    var desired = current.filter { !moving.contains($0) }
    let index = desired.firstIndex { $0 == before } ?? desired.count
    guard before == nil || index < desired.count else { return false }
    desired.insert(contentsOf: ids, at: index)
    guard desired != current, h.sessions[i].applyTabOrder(desired) else { return false }
    let order = h.pendingTabOrders[session] ?? PendingTabOrder(current)
    order.desired = desired
    order.remaining += ids.count
    h.pendingTabOrders[session] = order
    objectWillChange.send()
    for id in ids {
      let token = UUID().uuidString
      h.routes[token] = { [weak self, weak h] response in
        guard let self, let h, h.pendingTabOrders[session] === order else { return }
        if let revision = response.object("payload")["revision"] as? Int, response["error"] == nil {
          order.revision = max(order.revision, revision)
        } else {
          if !order.failed, let error = response.object("error").text("message").nonempty {
            self.show(error)
          }
          order.failed = true
        }
        order.remaining -= 1
        guard order.remaining == 0, let i = h.sessions.firstIndex(where: { $0.id == session }),
          order.failed || h.sessions[i].revision >= order.revision
        else { return }
        // The state can arrive before its response, including an unrelated
        // reorder by another client. Always yield to that authoritative order.
        h.pendingTabOrders[session] = nil
        if order.received != order.desired, h.sessions[i].applyTabOrder(order.received) {
          self.refresh()
        }
        if order.failed {
          h.call("saurus.state") { [weak self, weak h] state in
            if let self, let h { self.receive(state, h) }
          }
        }
      }
      let move = SidebarReorder.Move(id: id, session: session, destination: session, before: before)
      bridge.send(move.method, move.parameters(selected: nil), id: token)
    }
    return true
  }
}
