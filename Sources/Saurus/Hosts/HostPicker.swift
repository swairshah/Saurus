import Foundation

enum HostCommand: String {
  case switchHost = "client.host.switch"
  case newSession = "session.new.on_host"
  case connect = "client.host.connect"
  case disconnect = "client.host.disconnect"
  case remove = "client.host.remove"

  @MainActor func candidates(in ws: Workspace, target: String? = nil) -> [Host] {
    let hosts = ws.hosts
    let eligible: [Host]
    switch self {
    case .switchHost, .newSession:
      guard !ws.isQuick, hosts.count > 1 else { return [] }
      eligible = hosts.filter(\.connected)
      if self == .switchHost && !eligible.contains(where: { $0 !== ws.host }) { return [] }
    case .connect: eligible = hosts.filter { $0 !== ws.local && !$0.connected }
    case .disconnect: eligible = hosts.filter { $0 !== ws.local && $0.connected }
    case .remove: eligible = hosts.filter { $0 !== ws.local }
    }
    guard let target else { return eligible }
    // Resolve against all saved hosts before checking eligibility. An
    // offline namesake must never redirect a disconnect to a different Mac.
    let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return [] }
    let match: Host
    if let identified = hosts.first(where: { $0.id == name }) {
      match = identified
    } else {
      let named = hosts.filter { $0.label == name }
      guard named.count == 1, let only = named.first else { return [] }
      match = only
    }
    return eligible.filter { $0 === match }
  }

  @MainActor func apply(_ host: Host, in ws: Workspace) {
    guard candidates(in: ws).contains(where: { $0 === host }) else { return }
    switch self {
    case .connect:
      ws.reconnectHost(host)
      guard ws.hostPreferences.accepted(host.approvalToken),
        ws.hosts.contains(where: { $0 === host }) else { return }
      ws.revealHost(host)
      ws.host = host
      ws.refresh()
    case .disconnect: ws.disconnectHost(host)
    case .remove: ws.confirmRemoveHost(host)
    case .newSession: ws.newSession(host)
    case .switchHost:
      ws.revealHost(host)
      ws.collapsed.remove(host.id)
      if let tab = host.tab {
        ws.visitTab(host, tab)
      } else {
        ws.host = host
        ws.refresh()
      }
    }
  }
}

struct HostPicker {
  let command: HostCommand
  let parent: CommandResults.Location?

  var prefix: String {
    let title = ActionSearch.byName[command.rawValue]?.title ?? "Host"
    return title.hasSuffix("…") ? String(title.dropLast()) : title
  }

  @MainActor func rows(in ws: Workspace, query: String) -> [CommandResults.Row] {
    let search = ActionSearch.Query(query)
    return command.candidates(in: ws).compactMap { host -> (CommandResults.Row, ActionSearch.Query.Score)? in
      guard let score = search.score(host.label, context: "") else { return nil }
      let row = CommandResults.Row(
        id: .host(command, host.id, host.connectionGeneration), title: host.label,
        subtitle: host.status, host: host, current: command == .switchHost && host === ws.host)
      return (row, score)
    }.sorted { $0.1 < $1.1 }.map(\.0)
  }
}

extension Workspace {
  func chooseHost(_ command: HostCommand, target: String? = nil, parent: CommandResults.Location? = nil) {
    let choices = command.candidates(in: self, target: target)
    guard let first = choices.first else {
      show(target == nil ? "No available hosts." : "Host unavailable.")
      return
    }
    if target != nil {
      command.apply(first, in: self)
    } else {
      palette = Palette(
        title: "Choose Host…", listMode: .palette,
        hostPicker: HostPicker(command: command, parent: parent))
    }
  }
}
