import Foundation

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
  func selectSession(
    _ args: Object, id: String = "", activate: Bool, completion: @escaping (Object?) -> Void
  ) {
    cancelSessionAction()
    let action = SessionAction(
      id: id, args: args, hosts: hosts, activate: activate, completion: completion)
    sessionAction = action
    resolveSessionAction()
    guard sessionAction === action else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak action] in
      guard let self, let action, self.sessionAction === action else { return }
      self.expireSessionAction()
    }
  }

  func expireSessionAction() {
    guard let action = sessionAction else { return }
    sessionAction = nil
    let message = action.mounting == nil
      ? "Session is unavailable on connected hosts." : "The selected pane took too long to open."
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
