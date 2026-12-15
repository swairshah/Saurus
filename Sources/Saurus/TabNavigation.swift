import AppKit

extension Workspace {
  func sidebarSessions(on h: Host) -> [Session] {
    h.sessions.filter { session in
      isQuick ? h === host && session.id == h.active : session.label != "Quick Terminal"
    }
  }

  func switchTab(step: Int? = nil, index: Int? = nil) {
    let tabs = (host.session?.tabs ?? []).map { (host, $0) }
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
    collapsed.remove(destination.id)
    if let id = next.focused?.session { collapsed.remove(id) }
    select(destination, next)
  }

  func closeItem(_ h: Host, tab id: String = "", pane: String = "", session sid: String = "") {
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
    h.call(method, args)
  }

  func reopen() { host.call("client.undo_close") }
}
