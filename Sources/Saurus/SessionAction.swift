import Foundation

struct PaneFocusRequest {
  let method: String
  var params: Object

  init?(_ name: String, _ args: Object) {
    guard name.hasPrefix("pane.focus") else { return nil }
    params = ["wrap": args["wrap"] ?? true]
    switch name {
    case "pane.focus_next": method = "session.focus_next_pane"
    case "pane.focus_previous": method = "session.focus_previous_pane"
    case "pane.focus", "pane.focus.left", "pane.focus.right", "pane.focus.up", "pane.focus.down":
      method = "session.focus_direction"
      params["direction"] = args.text("direction").nonempty ?? String(name.dropFirst("pane.focus.".count))
    default: return nil
    }
  }
}

// The client action and the remote host's layout can travel over different
// connections. Keep the caller's place in the server's FIFO until selection
// succeeds, without delaying keystrokes for an already known session.
@MainActor final class SessionAction {
  let id: String
  let session: String
  let window: String?
  let block: String?
  let activate: Bool
  let completion: (Object?) -> Void
  private let connections: [(Host, UInt64)]
  var checkingWindow = false
  var mounting: String?
  struct Focus {
    let host: Host
    let tab: String
    var revision: Int?
  }
  var focus: Focus?

  init(id: String, args: Object, hosts: [Host], activate: Bool, completion: @escaping (Object?) -> Void) {
    self.id = id
    session = args.text("session_id")
    window = args.text("window_id").nonempty
    block = args.text("block_id").nonempty
    self.activate = activate
    self.completion = completion
    connections = hosts.filter { $0.connected || $0.bridge != nil }.map { ($0, $0.connectionGeneration) }
  }

  func includes(_ host: Host) -> Bool {
    host.connected && connections.contains { $0.0 === host && $0.1 == host.connectionGeneration }
  }
}

extension Workspace {
  // A relative client action uses the server's active tab. That tab may
  // differ from this window's selection. Keep the next action queued until
  // the server's resulting focus is visible in the local session snapshot.
  func performClientSelection(
    _ name: String, _ args: Object, id: String = "", completion: @escaping (Object?) -> Void
  ) -> Bool {
    if name == "session.select" {
      selectSession(args, id: id, activate: true, completion: completion)
      return true
    }
    guard var request = PaneFocusRequest(name, args) else { return false }
    let h = host
    let pane = args.text("block_id").nonempty
    let session: String?
    if let pane {
      session = h.sessions.first { $0.tabs.contains { $0.blocks.contains { $0.id == pane } } }?.id
    } else {
      session = args.text("session_id").nonempty ?? h.session?.id
    }
    guard let bridge = h.bridge, h.connected, let session, let tab = h.tab?.id else {
      completion(["code": "not_supported", "message": "No connected pane to focus."])
      return true
    }
    if let pane { request.params["block_id"] = pane } else { request.params["session_id"] = session }
    let action = SessionAction(
      id: id, args: ["session_id": session], hosts: [h], activate: false, completion: completion)
    action.focus = .init(host: h, tab: tab)
    beginSessionAction(action)
    let token = UUID().uuidString
    h.routes[token] = { [weak self, weak action] reply in
      guard let self, let action, sessionAction === action else { return }
      guard let revision = reply.object("payload")["revision"] as? Int else {
        sessionAction = nil
        let error = reply.object("error")
        action.completion(error.isEmpty ? ["code": "internal", "message": "Cannot confirm pane focus."] : error)
        return
      }
      action.focus?.revision = revision
      resolvePaneFocus(action)
    }
    bridge.send(request.method, request.params, id: token)
    return true
  }

  private func resolvePaneFocus(_ action: SessionAction) {
    guard let focus = action.focus else { return }
    guard action.includes(host), host === focus.host, host.tab?.id == focus.tab else {
      cancelSessionAction()
      return
    }
    guard let revision = focus.revision,
      let current = host.sessions.first(where: { $0.id == action.session }),
      current.revision >= revision else { return }
    sessionAction = nil
    action.completion(nil)
  }

  func selectSession(
    _ args: Object, id: String = "", activate: Bool, completion: @escaping (Object?) -> Void
  ) {
    let action = SessionAction(
      id: id, args: args, hosts: hosts, activate: activate, completion: completion)
    beginSessionAction(action)
  }

  private func beginSessionAction(_ action: SessionAction) {
    cancelSessionAction()
    sessionAction = action
    if action.focus == nil { resolveSessionAction() }
    guard sessionAction === action else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak action] in
      guard let self, let action, self.sessionAction === action else { return }
      self.expireSessionAction()
    }
  }

  func expireSessionAction() {
    guard let action = sessionAction else { return }
    sessionAction = nil
    let message: String
    if action.focus != nil {
      message = "Pane focus took too long to update."
    } else if action.mounting != nil {
      message = "The selected pane took too long to open."
    } else {
      message = "Session is unavailable on connected hosts."
    }
    action.completion(["code": "internal", "message": message])
  }

  func cancelSessionAction() {
    guard let action = sessionAction else { return }
    sessionAction = nil
    guard !action.id.isEmpty else { return }
    action.completion(["code": "conflict", "message": "Another selection replaced this request."])
  }

  func completeMountedSessionAction(on h: Host) {
    guard let action = sessionAction, let pane = action.mounting, host === h,
      action.includes(h), block?.id == pane, h.surfaces[pane]?.ready == true else { return }
    sessionAction = nil
    action.completion(nil)
  }

  @discardableResult
  func resolveSessionAction(fallbackOn confirmed: Host? = nil, liveWindows: Set<String> = []) -> Bool {
    guard let action = sessionAction, action.mounting == nil else { return false }
    if action.focus != nil {
      resolvePaneFocus(action)
      return false // The normal refresh still needs to display the new focus.
    }
    for h in hosts where action.includes(h) {
      guard let session = h.sessions.first(where: { $0.id == action.session }) else { continue }
      if session.tabs.isEmpty, action.window == nil, action.block == nil, !isQuick,
        session.label != "Quick Terminal"
      {
        // Selecting a retained session has no PTY to mount. Present the
        // New Tab action and finish the request without waiting for input.
        sessionAction = nil
        selectEmptySession(h, session)
        action.completion(nil)
        return true
      }
      let destination: Tab?
      if let window = action.window, confirmed !== h {
        destination = session.tabs.first { $0.id == window }
        if destination == nil {
          checkMissingWindow(action, on: h)
          return false
        }
      } else if let block = action.block {
        destination = session.tabs.first { $0.blocks.contains { $0.id == block } }
      } else {
        destination = session.tab
      }
      guard let destination, confirmed !== h || liveWindows.contains(destination.id),
        let target = action.block ?? destination.focused?.id,
        destination.blocks.contains(where: { $0.id == target }), !h.closingBlocks.contains(target)
      else { return false }
      sessionAction = nil
      revealHost(h)
      collapsed.remove(h.id)
      collapsed.remove(session.id)
      select(h, destination, block: target)
      if action.activate { h.activateSelectedPane() }
      // Keep scripted input in the server's FIFO until the initial resize
      // has been queued. A second select must not discard the first key.
      if !action.id.isEmpty, window != nil, h.watching.contains(target),
        h.surfaces[target]?.ready == false
      {
        action.mounting = target
        sessionAction = action
        h.holdTerminalInput(for: target)
        return true
      }
      action.completion(nil)
      return true
    }
    return false
  }

  // Rex falls back to the active tab if the requested tab no longer
  // exists. Confirm that on the server first. A local miss can also mean
  // the snapshot containing a new tab hasn't reached this window yet.
  private func checkMissingWindow(_ action: SessionAction, on h: Host) {
    guard !action.checkingWindow, let bridge = h.bridge else { return }
    action.checkingWindow = true
    let token = UUID().uuidString
    h.routes[token] = { [weak self, weak action, weak h] message in
      guard let self, let action, self.sessionAction === action, let h, action.includes(h) else { return }
      let view = message.object("payload")
      let live = Set(view.rows("windows").map { $0.text("window_id") })
      guard view.text("session_id") == action.session,
        let requested = action.window, !live.contains(requested) else { return }
      self.resolveSessionAction(fallbackOn: h, liveWindows: live)
    }
    bridge.send("session.view", ["session_id": action.session], id: token)
  }
}
