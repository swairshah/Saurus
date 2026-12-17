import Foundation

// Keep transient navigation targets out of the action catalog, shortcut
// editor and Lua bindings. A tab ID is only unique within its own server.
struct CommandResults {
  enum Section: String { case sessions = "Sessions", tabs = "Tabs", commands = "Commands", pane = "Pane" }
  struct Row: Identifiable {
    enum ID: Hashable {
      case command(String)
      case session(String, String)
      case tab(String, String)
      case createSession(String)
      case moveTab
    }
    let id: ID
    let title: String
    var subtitle = ""
    var heading: Section?
    var choice: Choice?
    var host: Host?
    var block: Block?
    var current = false
    var unread = false
    var transfer: SessionPicker.Transfer?
    var height: CGFloat { block == nil ? 28 : 42 }
    var isNewSession: Bool {
      if case .createSession = id { return true }
      return false
    }

    @MainActor func open(in ws: Workspace, query: String = "") {
      if id == .moveTab, let transfer, transfer.isCurrent(in: ws) {
        ws.openSessions(SessionPicker(transfer: transfer, parent: .init(text: query, selection: id)))
        return
      }
      if id == .command("session.switch"), !ws.enabled("developer.experimental.new_quick_switcher") {
        ws.openSessions(SessionPicker(parent: .init(text: query, selection: id)))
        return
      }
      if let choice { choice.run(); return }
      guard let host, host.connected, ws.hosts.contains(where: { $0 === host }) else { return }
      // Resolve the live selection again. A second client may have closed,
      // moved or refocused the destination while the palette was open.
      let sessions = ws.sidebarSessions(on: host)
      switch id {
      case .session(_, let sid):
        guard let session = sessions.first(where: { $0.id == sid }) else { return }
        if let transfer {
          transfer.move(in: ws, to: sid)
        } else if let tab = session.tab {
          ws.visitTab(host, tab)
        } else {
          ws.collapsed.remove(host.id)
          ws.newTab(host, session)
        }
      case .tab(_, let wid):
        guard let tab = sessions.lazy.compactMap({ $0.tabs.first { $0.id == wid } }).first else { return }
        ws.visitTab(host, tab)
      case .createSession(let name):
        guard ws.host === host else { return }
        ws.newSession(host, name)
      case .command, .moveTab: break
      }
    }
  }

  let rows: [Row]
  var pinned: Row? { rows.last?.isNewSession == true && rows.count > 1 ? rows.last : nil }
  var scrolling: ArraySlice<Row> { rows.dropLast(pinned == nil ? 0 : 1) }
  var listHeight: CGFloat {
    if rows.isEmpty { return 48 }
    return scrolling.reduce(CGFloat(pinned == nil ? 10 : 9)) { $0 + $1.height + ($1.heading == nil ? 0 : 34) }
  }

  // Match the order of the window's most common commands before a search.
  private static let priority = [
    "session.switch", "session.rename", "client.tab.rename", "client.host.switch",
    "client.host.add", "client.host.connect", "client.host.disconnect", "client.host.remove",
    "session.new", "session.new.on_host", "client.tab.new", "pane.go_to_directory",
    "client.window.new", "client.tab.previous", "client.tab.next", "client.tab.move.backward",
    "client.tab.move.forward", "client.tab.move_to_new_window", "client.tab.move_to_previous_session",
    "client.tab.move_to_next_session", "client.tab.mute", "client.tab.unread", "client.tab.close",
    "client.tab.close_others", "session.previous", "session.next", "session.refresh",
    "session.collapse_others", "session.close", "session.undo_close", "client.window.close",
  ]

  @MainActor static func commands(_ choices: [Choice], in ws: Workspace) -> [Choice] {
    let multipleHosts = ws.hosts.count > 1
    let tabs = ws.host.session?.tabs ?? []
    let position = tabs.firstIndex { $0.id == ws.tab?.id }
    let applicable = choices.filter { item in
      switch item.id {
      case "client.palette.toggle": return false
      case "client.host.switch", "client.host.remove", "session.new.on_host": return multipleHosts
      case "client.host.connect": return ws.hosts.contains { $0 !== ws.local && !$0.connected }
      case "client.host.disconnect": return ws.hosts.contains { $0 !== ws.local && $0.connected }
      case "client.host.forward_port": return ws.host !== ws.local && ws.host.connected
      case "client.host.close_port_forward": return !PortForwards.shared.items.isEmpty
      case "client.tab.close_others": return tabs.count > 1
      case "client.tab.move.backward": return (position ?? 0) > 0
      case "client.tab.move.forward": return (position ?? tabs.count) + 1 < tabs.count
      default: return true
      }
    }
    let ranked = Dictionary(grouping: applicable, by: \.id)
    let first = priority.compactMap { id -> Choice? in
      guard var item = ranked[id]?.first else { return nil }
      switch id {
      case "client.tab.move.backward": item.title = ws.horizontal ? "Move Tab Left" : "Move Tab Up"
      case "client.tab.move.forward": item.title = ws.horizontal ? "Move Tab Right" : "Move Tab Down"
      default: break
      }
      return item
    }
    let ids = Set(priority)
    return first + applicable.filter { !ids.contains($0.id) }
  }

  @MainActor init(_ ws: Workspace, model: Palette, query: String) {
    if let picker = model.sessionPicker {
      rows = picker.rows(in: ws, query: query)
      return
    }
    let tokens = query.lowercased().split(whereSeparator: \.isWhitespace)
    var results = [Row]()
    func append(_ group: [Row], _ heading: Section) {
      guard !group.isEmpty else { return }
      let start = results.count
      results.append(contentsOf: group)
      if !tokens.isEmpty { results[start].heading = heading }
    }
    if !tokens.isEmpty {
      var sessions = [Row]()
      var tabs = [Row]()
      for host in ws.sidebarHosts where host.connected {
        let machine = ws.hosts.count > 1 ? host.label : ""
        for session in ws.sidebarSessions(on: host) {
          let context = machine.isEmpty ? session.label : session.label + " · " + machine
          let selected = ws.host === host && host.session?.id == session.id
          let active = session.tabs.filter { tab in
            tab.blocks.contains { !host.closingBlocks.contains($0.id) }
          }
          if ActionSearch.matches(tokens, in: context) {
            sessions.append(Row(
              id: .session(host.id, session.id), title: session.label, subtitle: machine,
              host: host, current: selected, unread: active.contains { ws.tabUnread(host, $0) }))
          }
          for tab in active {
            guard let block = tab.focused else { continue }
            let title = ws.displayTitle(tab).text
            guard ActionSearch.matches(tokens, in: [title, context, block.program, block.cwd].joined(separator: " "))
            else { continue }
            tabs.append(Row(
              id: .tab(host.id, tab.id), title: title, subtitle: context, host: host, block: block,
              current: selected && ws.tab?.id == tab.id, unread: ws.tabUnread(host, tab)))
          }
        }
      }
      let needle = tokens.joined(separator: " ")
      func rank(_ row: Row) -> Int { ActionSearch.rank(row.title, needle: needle, tokens: tokens) }
      sessions.sort {
        let a = rank($0), b = rank($1)
        return a == b ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : a < b
      }
      tabs.sort {
        let a = rank($0), b = rank($1)
        return a == b ? $0.subtitle.localizedStandardCompare($1.subtitle) == .orderedAscending : a < b
      }
      append(sessions, .sessions)
      append(tabs, .tabs)
    }
    let matches = model.visibleChoices(query)
    let unread = ws.attentionCount() > 0
    func command(_ choice: Choice) -> Row {
      Row(id: .command(choice.id), title: choice.title, choice: choice,
          unread: choice.id == "session.switch" && unread)
    }
    func withTransfer(_ commands: [Row]) -> [Row] {
      let title = "Move Tab to Session…"
      guard ActionSearch.matches(tokens, in: title + " transfer window"),
        let transfer = SessionPicker.Transfer(ws) else { return commands }
      var result = commands
      let index: Int
      if tokens.isEmpty {
        index = result.firstIndex { $0.id == .command("client.tab.move_to_new_window") }
          .map { $0 + 1 } ?? result.endIndex
      } else {
        let needle = tokens.joined(separator: " ")
        let rank = ActionSearch.rank(title, needle: needle, tokens: tokens)
        index = result.firstIndex { ActionSearch.rank($0.title, needle: needle, tokens: tokens) > rank }
          ?? result.endIndex
      }
      result.insert(Row(id: .moveTab, title: title, transfer: transfer), at: index)
      return result
    }
    if tokens.isEmpty {
      append(withTransfer(matches.map(command)), .commands)
    } else {
      func pane(_ choice: Choice) -> Bool {
        choice.detail == "Pane" && choice.id != "pane.go_to_directory"
      }
      let general = withTransfer(matches.filter { !pane($0) }.map(command))
      let contextual = matches.filter(pane).map(command)
      if let first = matches.first, pane(first) {
        append(contextual, .pane)
        append(general, .commands)
      } else {
        append(general, .commands)
        append(contextual, .pane)
      }
    }
    rows = results
  }
}
