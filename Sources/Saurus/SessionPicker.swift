import Foundation

// Keep a transfer tied to the original terminal. A second client can move a
// tab or replace a session between opening this list and pressing Return.
struct SessionPicker {
  struct Transfer {
    let host: Host
    let generation: UInt64
    let sessionID, tabID: String
    let range: TabSelection?

    @MainActor init?(_ ws: Workspace) {
      let host = ws.host
      guard !ws.isQuick, host.connected, let session = host.session, let tab = session.tab,
        ws.sidebarSessions(on: host).contains(where: { $0.id != session.id })
      else { return nil }
      self.host = host
      generation = host.connectionGeneration
      sessionID = session.id
      tabID = tab.id
      range = ws.rangeIncluding(host, tab.id)
    }

    @MainActor func isCurrent(in ws: Workspace) -> Bool {
      guard ws.host === host, host.connected, host.connectionGeneration == generation,
        host.session?.id == sessionID, host.tab?.id == tabID,
        let pane = host.tab?.focused, host.hasPane(pane.id),
        ws.hosts.contains(where: { $0 === host }), range == ws.tabSelection
      else { return false }
      return range?.matches(host) ?? true
    }

    @MainActor func move(in ws: Workspace, to destination: String) {
      guard isCurrent(in: ws), destination != sessionID else { return }
      if let range {
        ws.moveRange(range, to: destination)
      } else {
        ws.transferTab(tabID, on: host, to: destination)
      }
    }
  }

  struct Parent {
    let text: String
    let selection: CommandResults.Row.ID
  }

  var transfer: Transfer?
  var parent: Parent?
  var prompt: String { transfer == nil ? "Filter or create…" : "Select Session…" }
  var prefix: String? {
    if transfer != nil { return "Move Tab to Session" }
    return parent == nil ? nil : "Session"
  }

  @MainActor func rows(in ws: Workspace, query: String) -> [CommandResults.Row] {
    typealias Row = CommandResults.Row
    if let transfer, !transfer.isCurrent(in: ws) { return [] }
    let hosts = transfer.map { [$0.host] } ?? ws.sidebarHosts.filter(\.connected)
    let label = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let tokens = label.lowercased().split(whereSeparator: \.isWhitespace)
    let needle = tokens.joined(separator: " ")
    var matches = [(row: Row, rank: Int)]()
    for host in hosts {
      let machine = transfer == nil && ws.hosts.count > 1 ? host.label : ""
      for session in ws.sidebarSessions(on: host) where session.id != transfer?.sessionID {
        let rank: Int
        if tokens.isEmpty {
          rank = 0
        } else if ActionSearch.matches(tokens, in: session.label) {
          rank = ActionSearch.rank(session.label, needle: needle, tokens: tokens)
        } else if ActionSearch.matches(tokens, in: session.label + " " + machine) {
          rank = 4
        } else if let cost = ActionSearch.fuzzyCost(needle, in: session.label) {
          rank = 5 + cost
        } else {
          continue
        }
        let row = Row(
          id: .session(host.id, session.id), title: session.label, subtitle: machine,
          host: host, current: transfer == nil && ws.host === host && host.session?.id == session.id,
          unread: transfer == nil && session.tabs.contains { ws.tabUnread(host, $0) },
          transfer: transfer)
        matches.append((row, rank))
      }
    }
    if !tokens.isEmpty {
      matches.sort {
        if $0.rank != $1.rank { return $0.rank < $1.rank }
        return $0.row.title.localizedStandardCompare($1.row.title) == .orderedAscending
      }
    }
    var rows = matches.map(\.row)
    if transfer == nil && ws.host.connected && !ws.isQuick {
      let name = rows.isEmpty ? label : ""
      rows.append(Row(
        id: .createSession(name), title: name.isEmpty ? "New Session" : "New Session “\(name)”",
        host: ws.host))
    }
    return rows
  }
}

extension Workspace {
  func openCommands(restoring parent: SessionPicker.Parent? = nil) {
    palette = Palette(
      title: "Search commands, sessions, and tabs…", text: parent?.text ?? "",
      choices: CommandResults.commands(choices(), in: self), editsShortcuts: true,
      listMode: .palette, commandSelection: parent?.selection)
  }

  func openSessions(_ picker: SessionPicker = SessionPicker()) {
    palette = Palette(title: picker.prompt, listMode: picker.transfer == nil ? .switcher : .palette,
                      sessionPicker: picker)
  }
}
