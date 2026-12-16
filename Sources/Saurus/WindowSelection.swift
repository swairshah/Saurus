// A server advertises its default session and tab to new attachments. Each
// Mac window keeps its own selection, including while it reconnects.
extension Host {
  func reconcileSelection(previous: [Session], defaultSession: String, quick: Bool) {
    let prior = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
      } else if !sessions.contains(where: { $0.id == active }) {
        let preferred = sessions.first { $0.id == defaultSession && $0.label != "Quick Terminal" }
        active = preferred?.id ?? sessions.first { $0.label != "Quick Terminal" }?.id ?? defaultSession
      }
    }
    applySelection()
  }

  func cancelSelectionRequest() {
    selectionGeneration &+= 1
    pendingSelection = nil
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
    pendingSelection = nil
  }
}
