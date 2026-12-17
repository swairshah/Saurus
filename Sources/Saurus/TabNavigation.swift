import AppKit

@MainActor
final class ClosedTab {
  weak var host: Host?
  let undoScope: UUID
  let sessionID, sessionLabel, label: String
  var directory: String?
  var paneIDs = Set<String>()
  var terminalIDs = Set<String>()
  var pending = true
  enum Restore { case idle, waiting, sent }
  var restore = Restore.idle
  // The current host owns this hold until the response identifies the
  // restored pane. An explicit selection or a second Undo replaces it.
  weak var input: TerminalLaunchInput?

  init(host: Host, session: Session, tab: Tab?, allowShell: Bool) {
    self.host = host
    undoScope = host.undoScope
    sessionID = session.id
    sessionLabel = session.label
    label = tab?.label ?? ""
    if allowShell, let tab, tab.blocks.count == 1, let block = tab.focused,
      !block.onboarding && !block.plugin, block.cwd.hasPrefix("/")
    {
      directory = block.cwd
    }
  }
}

extension Workspace {
  func sidebarSessions(on h: Host) -> [Session] {
    h.sessions.filter { session in
      isQuick ? h === host && session.id == h.active : session.label != "Quick Terminal"
    }
  }

  // All tab shortcuts use the same order as the sidebar, even when it is hidden.
  var tabOrder: [(Host, Tab)] {
    sidebarHosts.filter(\.connected).flatMap { h in
      sidebarSessions(on: h).flatMap { session in session.tabs.map { (h, $0) } }
    }
  }

  func switchTab(step: Int? = nil, index: Int? = nil) {
    let tabs = tabOrder
    guard !tabs.isEmpty else { return }
    let target: Int
    if let step {
      let current = tabs.firstIndex { $0.0 === host && $0.1.id == tab?.id }
      let start = current ?? (step > 0 ? -1 : 0)
      target = (start + step + tabs.count) % tabs.count
    } else if let index, let position = ClientActions.tabIndex(index, count: tabs.count) {
      target = position
    } else {
      return
    }
    let (destination, next) = tabs[target]
    visitTab(destination, next)
  }

  func visitTab(_ destination: Host, _ next: Tab) {
    if !isQuick, destination !== host || next.id != tab?.id,
      AppPresence.shared.revealTabOnOtherSpace(from: self, host: destination, tab: next)
    {
      return
    }
    collapsed.remove(destination.id)
    if let id = next.focused?.session { collapsed.remove(id) }
    select(destination, next)
  }

  // The server's live undo stack is per control connection. Keep the matching
  // host and directory in this window, in close order, without saving commands,
  // environment, scrollback or credentials to disk.
  func sendClose(_ h: Host, _ scope: CloseScope) {
    guard let bridge = h.bridge else { return }
    var args: Object = ["undoable_for_secs": undoSeconds]
    let method: String
    let allowShell: Bool
    switch scope.target {
    case .session(let id):
      method = "session.destroy"
      args["session_id"] = id
      allowShell = false
    case .tab(let id):
      method = "session.close_window"
      args["window_id"] = id
      args["keep_session"] = keepsEmptySession
      allowShell = true
    case .pane(let id):
      method = "block.close"
      args["block_id"] = id
      args["keep_session"] = keepsEmptySession
      allowShell = true
    }
    let affected = Set(scope.blocks.map(\.id))
    if !keepsEmptySession, allowShell, !affected.isEmpty,
      scope.session.tabs.allSatisfy({ tab in
        !tab.blocks.isEmpty && tab.blocks.allSatisfy {
          affected.contains($0.id) || h.closingBlocks.contains($0.id)
        }
      })
    {
      // Earlier closes in a range are queued before this one, even when
      // the session snapshot still contains those tabs. Only the final
      // request may close the parent, after rechecking the live panes.
      args["session_id"] = scope.session.id
      args["last_tab_blocks"] = Array(affected)
    }
    h.markClosing(affected, pending: true)
    let token = UUID().uuidString
    if undoSeconds == 0 {
      h.routes[token] = { [weak self, weak h] message in
        if let text = message.object("error").text("message").nonempty {
          h?.markClosing(affected, pending: false)
          self?.show(text)
        }
      }
      bridge.send(method, args, id: token)
      return
    }
    let item = ClosedTab(host: h, session: scope.session, tab: scope.tab, allowShell: allowShell)
    item.paneIDs = affected
    item.terminalIDs = Set(scope.blocks.filter { !$0.plugin && !$0.onboarding }.map(\.id))
    recentCloses.append(item)
    if recentCloses.count > 64 { recentCloses.removeFirst() }
    h.routes[token] = { [weak self, weak h] message in
      guard let self else { return }
      item.pending = false
      defer { if item.restore == .waiting, let h { sendReadyRestores(on: h) } }
      if let text = message.object("error").text("message").nonempty {
        h?.markClosing(affected, pending: false)
        recentCloses.removeAll { $0 === item }
        discardReopenInput(item)
        show(text)
        return
      }
      if item.directory != nil, let path = message.object("payload").text("cwd").nonempty,
        path.hasPrefix("/")
      {
        item.directory = path
      }
    }
    bridge.send(method, args, id: token)
  }

  func reopen() {
    recentCloses.removeAll { $0.host == nil }
    guard let item = recentCloses.last(where: { $0.restore == .idle }), let h = item.host else {
      if recentCloses.isEmpty { host.openTab("client.undo_close") }
      return
    }
    host.cancelSelectionRequest()
    item.input = host.holdTerminalInput()
    item.restore = .waiting
    sendReadyRestores(on: h)
  }

  var waitingToReopen: Bool {
    guard let input = host.terminalLaunch else { return false }
    return recentCloses.contains { $0.input === input }
  }

  private func discardReopenInput(_ item: ClosedTab) {
    if let input = item.input, host.terminalLaunch === input { host.terminalLaunch = nil }
    item.input = nil
  }

  // Close acknowledgements normally arrive oldest first. The server pops
  // its undo stack newest first, even for shortcuts pressed before any reply.
  private func sendReadyRestores(on h: Host) {
    for item in recentCloses.reversed() where item.host === h && item.restore == .waiting {
      guard !item.pending else { return }
      item.restore = .sent
      restore(item)
    }
  }

  private func failedRestore(_ item: ClosedTab) {
    item.restore = .idle
    discardReopenInput(item)
  }

  private func restore(_ item: ClosedTab) {
    guard let h = item.host, let bridge = h.bridge, h.connected, hosts.contains(where: { $0 === h })
    else {
      failedRestore(item)
      show("Reconnect to the original host to reopen this tab.")
      return
    }
    if item.undoScope != h.undoScope {
      restartShell(item, h)
      return
    }
    let token = UUID().uuidString
    h.routes[token] = { [weak self, weak h] message in
      guard let self, let h else { return }
      let error = message.object("error")
      if !error.isEmpty {
        let text = error.text("message")
        if error.text("code") == "not_found" || text.localizedCaseInsensitiveContains("nothing to")
        {
          restartShell(item, h)
        } else {
          failedRestore(item)
          show(text)
        }
        return
      }
      restored(item, h, message.object("payload"))
    }
    // The bridge can inspect these terminals with the restored layout. Only
    // the server's Undo reply identifies the pane that should receive input.
    var hints: Object = [:]
    if h.usesPublicBridge, !item.terminalIDs.isEmpty {
      hints = ["restore_session": item.sessionID, "restore_terminals": Array(item.terminalIDs)]
    }
    bridge.send("client.undo_close", hints, id: token)
  }

  private func restored(_ item: ClosedTab, _ h: Host, _ payload: Object, newShell: Bool = false) {
    // A server may coalesce close and immediate undo into one snapshot.
    h.markClosing(item.paneIDs, pending: false)
    recentCloses.removeAll { $0 === item }
    // Even a superseded undo restores the process. Only the latest selection
    // may take focus or deliver its buffered events.
    guard let input = item.input, host.terminalLaunch === input else { return }
    host.terminalLaunch = nil
    h.cancelSelectionRequest()
    host = h
    revealHost(h)
    collapsed.remove(h.id)
    let sid = payload.text("session_id").nonempty ?? item.sessionID
    collapsed.remove(sid)
    input.confirm(payload)
    if window != nil, let pane = input.pane, newShell || item.terminalIDs.contains(pane) {
      h.holdTerminalInput(for: pane, using: input)
    }
    h.followCreatedTab(payload, session: sid)
    refresh()
    focus()
  }

  // When the server has discarded a terminal, open a fresh shell in its exact
  // directory. Never send a cd command or replay the program that was running.
  private func restartShell(_ item: ClosedTab, _ h: Host) {
    guard let cwd = item.directory, let bridge = h.bridge else {
      recentCloses.removeAll { $0 === item }
      discardReopenInput(item)
      show("The server no longer has that pane or session.")
      return
    }
    guard let layout = terminalLayout(on: h, directory: cwd) else {
      failedRestore(item)
      return
    }
    let window: Object = ["layout": layout, "window_label": item.label, "focus": true]
    let exists = h.sessions.contains { $0.id == item.sessionID }
    let args: Object =
      exists
      ? window.merging(["session_id": item.sessionID]) { _, b in b }
      : [
        "label": item.sessionLabel,
        "initial_windows": [["layout": layout, "window_label": item.label]],
      ]
    let token = UUID().uuidString
    h.routes[token] = { [weak self, weak h] message in
      guard let self, let h else { return }
      if let error = message.object("error").text("message").nonempty {
        failedRestore(item)
        show(error)
        return
      }
      restored(item, h, message.object("payload"), newShell: true)
      show("Opened a new shell in \(cwd).")
    }
    bridge.send(exists ? "session.new_window" : "session.create", args, id: token)
  }
}
