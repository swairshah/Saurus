import Foundation

// Keep transient navigation targets out of the action catalog, shortcut
// editor and Lua bindings. A tab ID is only unique within its own server.
struct CommandResults {
  struct Location {
    let text: String
    let selection: Row.ID
  }

  struct SettingPicker {
    let item: Preference
    let parent: Location
    let values: [String]

    init?(_ item: Preference, parent: Location) {
      self.item = item
      self.parent = parent
      if item.id == "interface.tabs.count", let limits = item.limits {
        values = limits.map(String.init)
      } else if !item.options.isEmpty {
        values = item.options
      } else {
        return nil
      }
    }

    @MainActor func rows(in ws: Workspace, query: String) -> [Row] {
      let search = ActionSearch.Query(query)
      let current = ws.option(item.id)
      return values.compactMap { value -> (Row, ActionSearch.Query.Score)? in
        let title = item.choiceTitle(value)
        guard let score = search.score(title, context: value) else { return nil }
        return (Row(id: .setting(item.action, value), title: title, current: value == current), score)
      }.sorted { $0.1 < $1.1 }.map(\.0)
    }
  }

  enum Section: String { case sessions = "Sessions", tabs = "Tabs", commands = "Commands", pane = "Pane" }
  struct Row: Identifiable {
    enum ID: Hashable {
      case command(String)
      case session(String, String)
      case tab(String, String)
      case createSession(String)
      case moveTab
      case setting(String, String)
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
    var searchContext: String {
      if let choice {
        return [choice.title, choice.subtitle, choice.detail, choice.keywords].joined(separator: " ")
      }
      switch id {
      case .moveTab: return "transfer window"
      case .setting("client.setting.interface.appearance.scheme", "auto"): return "system appearance"
      default: return ""
      }
    }
    var height: CGFloat { block == nil ? 28 : 42 }
    var isNewSession: Bool {
      if case .createSession = id { return true }
      return false
    }

    @MainActor func open(in ws: Workspace, query: String = "") {
      let location = Location(text: query, selection: id)
      if id == .moveTab, let transfer, transfer.isCurrent(in: ws) {
        ws.openSessions(SessionPicker(transfer: transfer, parent: location))
        return
      }
      if id == .command("session.switch"), !ws.enabled("developer.experimental.new_quick_switcher") {
        ws.openSessions(SessionPicker(parent: location))
        return
      }
      if case .command(let action) = id, let item = CommandResults.settings[action],
        let picker = SettingPicker(item, parent: location) {
        ws.palette = Palette(title: "Choose…", listMode: .palette, settingPicker: picker)
        return
      }
      if case .setting(let action, let value) = id {
        if let item = CommandResults.settings[action] { ws.change(item, ["value": value]) }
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
      case .command, .moveTab, .setting: break
      }
    }
  }

  static let settings = Dictionary(uniqueKeysWithValues: preferences.map { ($0.action, $0) })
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
    if let picker = model.settingPicker {
      rows = picker.rows(in: ws, query: query)
      return
    }
    if let picker = model.sessionPicker {
      rows = picker.rows(in: ws, query: query)
      return
    }
    let search = ActionSearch.Query(query)
    let commands = Self.commandRows(model.choices, in: ws)
    if search.isEmpty {
      rows = commands
      return
    }

    typealias Match = (row: Row, score: ActionSearch.Query.Score)
    var groups = [(section: Section, matches: [Match])]()
    var sessions = [Match]()
    var tabs = [Match]()
    for host in ws.sidebarHosts where host.connected {
      let machine = ws.hosts.count > 1 ? host.label : ""
      for session in ws.sidebarSessions(on: host) {
        let context = machine.isEmpty ? session.label : session.label + " · " + machine
        let selected = ws.host === host && host.session?.id == session.id
        let active = session.tabs.filter { tab in
          tab.blocks.contains { !host.closingBlocks.contains($0.id) }
        }
        let sessionScore = search.score(session.label, context: machine)
        if let sessionScore {
          let row = Row(
            id: .session(host.id, session.id), title: session.label, subtitle: machine,
            host: host, current: selected, unread: active.contains { ws.tabUnread(host, $0) })
          sessions.append((row, sessionScore))
        }
        for tab in active {
          guard let block = tab.focused else { continue }
          let title = ws.displayTitle(tab)
          // Include children of matching sessions even for an abbreviated
          // session name. A direct title match still wins within the group.
          let match = search.score(title.name, context: [title.path, context, block.program, block.cwd]
            .joined(separator: " "))
          guard let score = match ?? sessionScore else { continue }
          let row = Row(
            id: .tab(host.id, tab.id), title: title.text, subtitle: context, host: host, block: block,
            current: selected && ws.tab?.id == tab.id, unread: ws.tabUnread(host, tab))
          tabs.append((row, score))
        }
      }
    }
    sessions.sort {
      $0.score == $1.score ? $0.row.title.localizedStandardCompare($1.row.title) == .orderedAscending
        : $0.score < $1.score
    }
    tabs.sort {
      $0.score == $1.score ? $0.row.subtitle.localizedStandardCompare($1.row.subtitle) == .orderedAscending
        : $0.score < $1.score
    }
    if !sessions.isEmpty { groups.append((.sessions, sessions)) }
    if !tabs.isEmpty { groups.append((.tabs, tabs)) }

    var general = [Match]()
    var pane = [Match]()
    for row in commands {
      let choice = row.choice
      guard let score = search.score(row.title, context: row.searchContext) else { continue }
      if choice?.detail == "Pane" && choice?.id != "pane.go_to_directory" {
        pane.append((row, score))
      } else {
        general.append((row, score))
      }
    }
    if !general.isEmpty { groups.append((.commands, general.sorted { $0.score < $1.score })) }
    if !pane.isEmpty { groups.append((.pane, pane.sorted { $0.score < $1.score })) }
    // Keep related results together. Don't let a partial session name
    // intercept Return for a command or tab whose title matches exactly.
    groups.sort { $0.matches[0].score.tier < $1.matches[0].score.tier }
    var results = [Row]()
    for group in groups {
      let start = results.count
      results.append(contentsOf: group.matches.map(\.row))
      results[start].heading = group.section
    }
    rows = results
  }

  @MainActor private static func commandRows(_ choices: [Choice], in ws: Workspace) -> [Row] {
    let unread = ws.attentionCount() > 0
    var rows = [Row]()
    for choice in choices {
      var title = choice.title
      func option(_ value: String, _ label: String) {
        guard let item = settings[choice.id] else { return }
        rows.append(Row(id: .setting(item.action, value), title: label, current: ws.option(item.id) == value))
      }
      switch choice.id {
      case ToolbarLayout.setting.action:
        for (position, name) in [
          ("above", "Tabs Above"), ("below", "Tabs Below"),
          ("left", "Tabs on the Left"), ("right", "Tabs on the Right"),
        ] {
          option(position, name)
        }
      case "client.setting.interface.appearance.scheme":
        for mode in AppearanceMode.allCases {
          option(mode.rawValue, (mode == .system ? "Auto" : mode.title) + " Color Scheme")
        }
      case "client.setting.interface.tab_behavior.fill":
        title = ws.enabled("interface.tab_behavior.fill") ? "Use Compact Tabs" : "Fill Available Space with Tabs"
      case "client.setting.interface.splits_focus.autobalance":
        title = (ws.enabled("interface.splits_focus.autobalance") ? "Disable" : "Enable") + " Autobalance Splits"
      case "client.setting.general.client.label": title = "Change Client Label"
      case "client.setting.terminal.advanced_fonts.bold_italic": title = "Change Bold and Italic Style"
      case "client.setting.interface.tabs.count": title = "Change Tab Icon Count"
      case "client.setting.interface.tabs.color": title = "Change Tab Icon Color"
      case "client.setting.interface.tab_closing.last_tab": title = "Change Closing Last Tab"
      case "client.setting.notifications.activity.tab_activity":
        title = ws.enabled("notifications.activity.tab_activity") ? "Hide Activity in Tabs" : "Show Activity in Tabs"
      default: break
      }
      rows.append(Row(id: .command(choice.id), title: title, choice: choice,
                      unread: choice.id == "session.switch" && unread))
      if choice.id == "client.tab.move_to_new_window", let transfer = SessionPicker.Transfer(ws) {
        rows.append(Row(id: .moveTab, title: "Move Tab to Session…", transfer: transfer))
      }
    }
    return rows
  }
}
