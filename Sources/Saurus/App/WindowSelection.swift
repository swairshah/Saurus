import Foundation

// A server advertises its default session and tab to new attachments. Each
// Mac window keeps its own selection, including while it reconnects.
extension Host {
  // An exit or an external close can leave an empty session behind. Only
  // consider the transition on this connection. A saved empty session or the
  // source of a transferred tab remains a valid destination for a new tab.
  func newlyEmptySessions(previous: [Session]) -> [Session] {
    guard connected, !previous.isEmpty, sessions.contains(where: { $0.tabs.isEmpty }) else { return [] }
    let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let liveTabs = Set(sessions.flatMap { $0.tabs.map(\.id) })
    return sessions.filter { current in
      guard current.tabs.isEmpty, current.label != "Quick Terminal",
        let prior = old[current.id], !prior.tabs.isEmpty, current.revision > prior.revision
      else { return false }
      return prior.tabs.allSatisfy { tab in
        !liveTabs.contains(tab.id) && !tab.blocks.contains { closingBlocks.contains($0.id) }
      }
    }
  }

  func restoreWindow(_ target: WindowTarget) -> Bool {
    guard target.host == id else { return false }
    if let index = sessions.firstIndex(where: { session in
      (target.session == nil || session.label != "Quick Terminal")
        && session.tabs.contains { $0.id == target.tab }
    }) {
      active = sessions[index].id
      sessions[index].active = target.tab
      return true
    }
    guard let session = sessions.first(where: {
      $0.id == target.session && $0.label != "Quick Terminal" && !$0.tabs.isEmpty
    }) else { return false }
    active = session.id
    return true
  }

  @discardableResult
  func reconcileSelection(previous: [Session], defaultSession: String, quick: Bool) -> Bool {
    let prior = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var lostLastTab = false
    for i in sessions.indices {
      sessions[i].keepSelection(prior[sessions[i].id])
    }
    if !quick {
      // A transfer preserves the tab ID, even when the source session closes.
      if let selected = prior[active]?.tab?.id,
        let i = sessions.firstIndex(where: { $0.tabs.contains { $0.id == selected } })
      {
        active = sessions[i].id
        sessions[i].active = selected
      } else if !sessions.contains(where: {
        // An explicit selection of a retained session survives later
        // snapshots. Only losing an actual tab should trigger a handoff.
        $0.id == active && (!$0.tabs.isEmpty || prior[active]?.tabs.isEmpty == true)
      }) {
        lostLastTab = prior[active]?.tab != nil
        let regular = sessions.filter { $0.label != "Quick Terminal" }
        let open = regular.filter { !$0.tabs.isEmpty }
        active = open.first { $0.id == defaultSession }?.id ?? open.first?.id
          ?? regular.first { $0.id == active }?.id ?? regular.first?.id ?? ""
      }
    }
    // A local create, move or undo takes precedence over navigation history.
    let followHistory = lostLastTab && pendingSelection == nil
    applySelection()
    return followHistory
  }

  func cancelSelectionRequest() {
    if workspace?.host === self { workspace?.cancelSessionAction() }
    selectionGeneration &+= 1
    openingGuide = false
    pendingSelection = nil
    terminalLaunch = nil
  }

  // Only follow a create/move issued by this window. A manual switch made
  // while the request is in flight takes priority over its late response.
  func openTab(_ method: String, _ args: Object = [:], completion: (() -> Void)? = nil) {
    cancelSelectionRequest()
    let generation = selectionGeneration
    call(method, args) { [weak self] result in
      if let self, generation == selectionGeneration {
        selectResult(result, session: args.text("session_id"))
        workspace?.refresh()
      }
      completion?()
    }
  }

  func selectResult(_ result: Object, session: String) {
    cancelSelectionRequest()
    followCreatedTab(result, session: session)
  }

  func followCreatedTab(_ result: Object, session: String) {
    let sid = result.text("session_id").nonempty ?? session
    let wid = result.text("window_id").nonempty ?? result.rows("initial_windows").first?.text("window_id")
    guard !sid.isEmpty || wid != nil else { return }
    pendingSelection = (sid, wid)
    applySelection()
  }

  // The response can arrive before or after the snapshot containing its tab.
  private func applySelection() {
    guard let (sid, wid) = pendingSelection,
      let i = sessions.firstIndex(where: { session in
        if let wid { return session.tabs.contains { $0.id == wid } }
        return session.id == sid
      })
    else { return }
    active = sessions[i].id
    if let wid { sessions[i].active = wid }
    openingGuide = false
    pendingSelection = nil
  }
}

extension Workspace {
  var currentWindowTarget: WindowTarget? {
    guard !isQuick, host.connected, let session = host.session, session.label != "Quick Terminal",
      let tab = session.tab else { return nil }
    // SwiftUI uses the entire value as the window identity. Two requests
    // on the same tab must still create two distinct windows.
    return WindowTarget(id: UUID(), host: host.id, tab: tab.id, session: session.id)
  }

  var newWindowTarget: WindowTarget? {
    currentWindowTarget ?? hostPreferences.lastWindow
  }

  // The host snapshot contains a server default, but the most recently used
  // pane belongs to this window and may be on a different connected host.
  func resumeAfterLastTab() -> Bool {
    let targets = navigationTargets
    let live = Set(targets.keys)
    let recent = paneNavigation.choices(forward: false, live: live).first
    let current = block.map { PaneAddress(host: host.id, block: $0.id) }
    let destination = recent.flatMap { targets[$0.pane] }
      ?? current.flatMap { targets[$0] }
      ?? tabOrder.lazy.compactMap { h, tab in
        tab.iconBlocks.lazy.compactMap { targets[PaneAddress(host: h.id, block: $0.id)] }.first
      }.first
    guard let destination else { return false }
    revealHost(destination.host)
    collapsed.remove(destination.host.id)
    collapsed.remove(destination.pane.session)
    select(destination.host, destination.tab, block: destination.pane.id)
    return true
  }
}
