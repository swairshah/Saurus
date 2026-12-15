import AppKit

@MainActor
final class ClosedTab {
  weak var host: Host?
  let generation: UInt64
  let sessionID, sessionLabel, label: String
  var directory: String?
  var paneIDs = Set<String>()
  var pending = true
  var requested = false

  init(host: Host, session: Session, tab: Tab?, allowShell: Bool) {
    self.host = host
    generation = host.connectionGeneration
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
    hosts.filter { h in
      h.connected && (!hiddenHosts.contains(h.id) || h === host) && (!isQuick || h === host)
    }.flatMap { h in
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
  func closeItem(_ h: Host, tab id: String = "", pane: String = "", session sid: String = "") {
    guard let bridge = h.bridge else { return }
    var args: Object = ["undoable_for_secs": undoSeconds]
    let method: String
    if !sid.isEmpty {
      method = "session.destroy"
      args["session_id"] = sid
    } else {
      args["keep_session"] = keepsEmptySession
      method = pane.isEmpty ? "session.close_window" : "block.close"
      args[pane.isEmpty ? "window_id" : "block_id"] = pane.isEmpty ? id : pane
    }
    guard
      let session = h.sessions.first(where: { s in
        s.id == sid || s.tabs.contains { t in t.id == id || t.blocks.contains { $0.id == pane } }
      })
    else { return }
    let tab =
      sid.isEmpty
      ? session.tabs.first { t in t.id == id || t.blocks.contains { $0.id == pane } }
      : session.tab
    let affected = Set(
      !sid.isEmpty
        ? session.tabs.flatMap(\.blocks).map(\.id)
        : !pane.isEmpty ? [pane] : (tab?.blocks.map(\.id) ?? []))
    guard affected.isDisjoint(with: h.closingBlocks) else { return }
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
    let item = ClosedTab(host: h, session: session, tab: tab, allowShell: sid.isEmpty)
    item.paneIDs = affected
    recentCloses.append(item)
    if recentCloses.count > 64 { recentCloses.removeFirst() }
    h.routes[token] = { [weak self, weak h] message in
      guard let self else { return }
      item.pending = false
      if let text = message.object("error").text("message").nonempty {
        h?.markClosing(affected, pending: false)
        recentCloses.removeAll { $0 === item }
        show(text)
        return
      }
      if item.directory != nil, let path = message.object("payload").text("cwd").nonempty,
        path.hasPrefix("/")
      {
        item.directory = path
      }
      if item.requested { restore(item) }
    }
    bridge.send(method, args, id: token)
  }

  func reopen() {
    recentCloses.removeAll { $0.host == nil }
    guard let item = recentCloses.last(where: { !$0.requested }) else {
      if recentCloses.isEmpty { host.call("client.undo_close") }
      return
    }
    item.requested = true
    if !item.pending { restore(item) }
  }

  private func restore(_ item: ClosedTab) {
    guard let h = item.host, let bridge = h.bridge, h.connected, hosts.contains(where: { $0 === h })
    else {
      item.requested = false
      show("Reconnect to the original host to reopen this tab.")
      return
    }
    if item.generation != h.connectionGeneration {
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
          item.requested = false
          show(text)
        }
        return
      }
      restored(item, h, message.object("payload"))
    }
    bridge.send("client.undo_close", [:], id: token)
  }

  private func restored(_ item: ClosedTab, _ h: Host, _ payload: Object) {
    // A server may coalesce close and immediate undo into one snapshot.
    h.markClosing(item.paneIDs, pending: false)
    recentCloses.removeAll { $0 === item }
    host = h
    hiddenHosts.remove(h.id)
    collapsed.remove(h.id)
    let sid = payload.text("session_id").nonempty ?? item.sessionID
    collapsed.remove(sid)
    h.active = sid
    if let i = h.sessions.firstIndex(where: { $0.id == sid }),
      let wid = payload.text("window_id").nonempty
    {
      h.sessions[i].active = wid
    }
    refresh()
    focus()
  }

  // When the server has discarded a terminal, open a fresh shell in its exact
  // directory. Never send a cd command or replay the program that was running.
  private func restartShell(_ item: ClosedTab, _ h: Host) {
    guard let cwd = item.directory, let bridge = h.bridge else {
      recentCloses.removeAll { $0 === item }
      show("The server no longer has that pane or session.")
      return
    }
    let options = ["cwd": cwd, "shell": option("terminal.shell.command")]
    let layout: Object = [
      "block": ["flavor": "com.superlogical.terminal.shell", "options": options]
    ]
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
        item.requested = false
        show(error)
        return
      }
      restored(item, h, message.object("payload"))
      show("Opened a new shell in \(cwd).")
    }
    bridge.send(exists ? "session.new_window" : "session.create", args, id: token)
  }
}
