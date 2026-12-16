import SwiftUI

// A range is anchored to the focused tab on one server connection. Store the
// original IDs so a server update cannot silently add tabs to a close action.
struct TabSelection: Equatable {
  let host, session, anchor: String
  let generation: UInt64
  let ids: [String]

  @MainActor init?(_ h: Host, through endpoint: String) {
    guard h.connected, let s = h.session, let active = h.tab?.id,
      let start = s.tabs.firstIndex(where: { $0.id == active }),
      let end = s.tabs.firstIndex(where: { $0.id == endpoint }), start != end
    else { return nil }
    host = h.id
    session = s.id
    generation = h.connectionGeneration
    anchor = active
    ids = s.tabs[min(start, end)...max(start, end)].map(\.id)
  }

  @MainActor func matches(_ h: Host) -> Bool {
    guard h.connected, h.id == host, h.connectionGeneration == generation, h.tab?.id == anchor,
      let s = h.session, s.id == session,
      let i = s.tabs.firstIndex(where: { $0.id == ids.first })
    else { return false }
    return s.tabs.dropFirst(i).prefix(ids.count).map(\.id) == ids
  }
}

extension Workspace {
  func extendSelection(_ h: Host, through t: Tab) {
    guard h === host, let range = TabSelection(h, through: t.id) else {
      select(h, t)
      return
    }
    if !horizontal && (activity || !filter.isEmpty) {
      let visible =
        SidebarHosts(self).sections.first { $0.host === h }?.sessions
        .first { $0.id == range.session }?.tabs.map(\.id) ?? []
      guard Set(range.ids).isSubset(of: visible) else {
        select(h, t)
        return
      }
    }
    tabSelection = range
  }

  func rangeIncluding(_ h: Host, _ id: String) -> TabSelection? {
    guard h === host, let range = tabSelection, range.ids.contains(id) else { return nil }
    return range
  }

  func closeTabs(_ h: Host, including id: String) {
    guard let range = rangeIncluding(h, id) else {
      closeItem(h, tab: id)
      return
    }
    guard range.matches(h) else { return }
    // Close the active tab last so a single undo restores the focused shell.
    let ids = range.ids.filter { $0 != range.anchor } + [range.anchor]
    requestClose(h, ids.map(CloseTarget.tab))
  }

  func isMuted(_ id: String, on h: Host) -> Bool {
    mutedByHost[h.id]?.contains(id) == true
  }

  func muteTabs(_ ids: [String], on target: Host? = nil, muted value: Bool) {
    let h = target ?? host
    var targets = Set(ids)
    if value { targets.formIntersection(h.sessions.flatMap(\.tabs).map(\.id)) }
    updateMute(targets, on: h, muted: value, windows: AppPresence.shared.relatedWindows(self))
  }

  // A user action applies to every window. Cleanup after a close is local
  // until each window processes its own exit events. Only persist the
  // changed IDs, since another window may already have seen other closes.
  func updateMute(_ ids: Set<String>, on h: Host, muted value: Bool, windows: [Workspace]) {
    guard !ids.isEmpty else { return }
    func updated(_ prior: Set<String>?) -> Set<String>? {
      let old = prior ?? []
      let next = value ? old.union(ids) : old.subtracting(ids)
      return next.isEmpty ? nil : next
    }
    for ws in windows {
      let next = updated(ws.mutedByHost[h.id])
      if next != ws.mutedByHost[h.id] {
        ws.mutedByHost[h.id] = next
        ws.updateBadge()
      }
    }
    var saved = hostPreferences.mutedTabs
    let next = updated(saved[h.id])
    if saved[h.id] != next {
      saved[h.id] = next
      hostPreferences.saveMutedTabs(saved)
    }
  }

  func moveRange(_ range: TabSelection, to destination: String, before: String? = nil) {
    guard range == tabSelection, range.matches(host),
      let target = sidebarSessions(on: host).first(where: { $0.id == destination }),
      before.map({ id in !range.ids.contains(id) && target.tabs.contains { $0.id == id } }) ?? true
    else { return }
    let transfer = destination != range.session
    if transfer {
      collapsed.remove(destination)
      tabSelection = nil
    }
    for id in range.ids {
      var args: Object = ["session_id": range.session, "window_id": id]
      if let before { args["before_window_id"] = before }
      if transfer {
        args["to_session_id"] = destination
        args["focus"] = id == range.anchor
      }
      host.call(transfer ? "session.transfer_window" : "session.move_window", args)
    }
  }

  func performTabSelection(_ command: String) -> Bool {
    guard let range = tabSelection, range.matches(host), let session = host.session else {
      return false
    }
    switch command {
    case "client.tab.mute":
      muteTabs(range.ids, muted: !range.ids.allSatisfy(muted.contains))
    case "client.tab.close":
      closeTabs(host, including: range.anchor)
    case "client.tab.close_others":
      requestClose(host, session.tabs.filter { !range.ids.contains($0.id) }.map { .tab($0.id) })
    case "client.tab.move.forward", "client.tab.move.backward":
      guard let index = session.tabs.firstIndex(where: { $0.id == range.ids.first }) else { break }
      let after = index + range.ids.count
      if command.hasSuffix(".forward"), after < session.tabs.count {
        let before = after + 1 < session.tabs.count ? session.tabs[after + 1].id : nil
        moveRange(range, to: session.id, before: before)
      } else if command.hasSuffix(".backward"), index > 0 {
        moveRange(range, to: session.id, before: session.tabs[index - 1].id)
      }
    case "client.tab.move_to_next_session", "client.tab.move_to_previous_session":
      let sessions = sidebarSessions(on: host)
      if sessions.count > 1, let i = sessions.firstIndex(where: { $0.id == range.session }) {
        let step = command.contains("next") ? 1 : -1
        moveRange(range, to: sessions[(i + step + sessions.count) % sessions.count].id)
      }
    default: return false
    }
    return true
  }
}

struct SelectedTabsMenu: View {
  @ObservedObject var ws: Workspace
  let range: TabSelection

  var body: some View {
    let muted = range.ids.allSatisfy(ws.muted.contains)
    Menu("Move \(range.ids.count) Tabs to Session") {
      ForEach(ws.sidebarSessions(on: ws.host).filter { $0.id != range.session }) { session in
        Button(session.label) { ws.moveRange(range, to: session.id) }
      }
    }.disabled(ws.sidebarSessions(on: ws.host).count < 2)
    Button((muted ? "Unmute " : "Mute ") + "\(range.ids.count) Tabs") {
      if range == ws.tabSelection { ws.muteTabs(range.ids, muted: !muted) }
    }
    Divider()
    Button("Close \(range.ids.count) Tabs") {
      if range == ws.tabSelection { ws.closeTabs(ws.host, including: range.anchor) }
    }
  }
}
