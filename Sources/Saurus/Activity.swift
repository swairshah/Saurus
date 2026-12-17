import AppKit
import UserNotifications

enum UnreadReason: Equatable {
  case manual
  case program(String)
}

extension Block {
  private static let agents: Set<String> = [
    "claude-code", "codex", "pi", "opencode", "gemini", "copilot", "antigravity",
    "amp", "goose", "cursor", "kiro", "crush", "droid",
  ]
  var isAgent: Bool { Self.agents.contains(iconName) }

  // Public servers can report both working and completion before the
  // desktop receives its next snapshot. Repeated final reports for the
  // same task keep the same start marker.
  func completedNewWork(since prior: Block) -> Bool {
    // An empty status with a marker means a confirmed finish followed
    // immediately by a clear. A clear alone has no marker.
    (state.isEmpty || state == "done" || state == "idle")
      && !workStarted.isEmpty && workStarted != prior.workStarted
  }

  func finishes(_ prior: Block) -> Bool {
    if exited {
      return !prior.exited && exitCode == 0 && prior.state != "error" && state != "error"
    }
    if completedNewWork(since: prior) { return true }
    if state == "done" { return prior.state != state }
    if state == "idle" && prior.state == "working" { return true }
    // Some agents exit directly to the shell without a final OSC 7501.
    // The status owner is known even when a fast agent exits between
    // foreground samples. A shell clearing its own report is still running.
    if prior.statusPID > 0 && prior.statusPID == foregroundPID { return false }
    return prior.isAgent && prior.state != "error" && state.isEmpty
      && ["bash", "zsh", "sh", "fish", "nu", "ksh", "dash", "tcsh"].contains(
        (program as NSString).lastPathComponent)
  }
}

extension Workspace {
  func paneUnread(_ host: Host, _ block: Block) -> Bool {
    unreadPanes[PaneAddress(host: host.id, block: block.id)] != nil
  }

  func tabUnread(_ host: Host, _ tab: Tab) -> Bool {
    unread.contains(tab.id) || tab.blocks.contains { paneUnread(host, $0) }
  }

  func paneIndicator(_ host: Host, _ block: Block) -> UnreadReason? {
    let reason = unreadPanes[PaneAddress(host: host.id, block: block.id)]
    if case .program(let state) = reason,
      !enabled("notifications.activity.tab_activity") || !statusEnabled(state, "tabs")
    {
      return nil
    }
    // The mute symbol occupies the trailing slot. Keep live activity visible
    // on the icon even after visiting the pane has cleared its unread mark.
    if reason == nil, isMuted(block.window, on: host), block.needsAttention || block.state == "working",
      enabled("notifications.activity.tab_activity"), statusEnabled(block.state, "tabs")
    {
      return .program(block.state)
    }
    return reason
  }

  func tabIndicator(_ host: Host, _ tab: Tab) -> UnreadReason? {
    let indicators = tab.blocks.compactMap { paneIndicator(host, $0) }
    if indicators.contains(.program("done")) { return .program("done") }
    return unread.contains(tab.id) ? .manual : indicators.first
  }

  func trailingActivity(_ host: Host, _ tab: Tab) -> Block? {
    guard enabled("notifications.activity.tab_activity") && !isMuted(tab.id, on: host) else {
      return nil
    }
    let visible = tab.blocks.filter { pane in
      guard !pane.state.isEmpty, pane.state != "done", statusEnabled(pane.state, "tabs") else {
        return false
      }
      return pane.state != "idle"
        || !completedPanes.contains(PaneAddress(host: host.id, block: pane.id))
    }
    return visible.first { ["blocked", "error"].contains($0.state) }
      ?? visible.first { $0.state == "working" } ?? visible.first
  }

  func markPane(_ h: Host, _ id: String, unread value: Bool? = nil) {
    guard h.hasPane(id) else { return }
    let address = PaneAddress(host: h.id, block: id)
    unreadPanes[address] = (value ?? (unreadPanes[address] == nil)) ? .manual : nil
    updateBadge()
  }

  func markTab(_ h: Host, _ tab: Tab, unread value: Bool? = nil) {
    if value ?? !tabUnread(h, tab) {
      unread.insert(tab.id)
    } else {
      unread.remove(tab.id)
      for block in tab.blocks {
        unreadPanes[PaneAddress(host: h.id, block: block.id)] = nil
      }
    }
    updateBadge()
  }

  func attentionCount(forDock: Bool = false) -> Int {
    hosts.reduce(0) { count, h in
      guard h.connected else { return count }
      return count
        + sidebarSessions(on: h).flatMap(\.tabs).filter { tab in
          guard !isMuted(tab.id, on: h) else { return false }
          if unread.contains(tab.id) { return true }
          return tab.blocks.contains { block in
            switch unreadPanes[PaneAddress(host: h.id, block: block.id)] {
            case .manual: return true
            case .program(let state): return !forDock || statusEnabled(state, "dock_badge")
            case nil:
              return forDock && block.state == "working" && statusEnabled(block.state, "dock_badge")
            }
          }
        }.count
    }
  }

  func updateBadge() {
    let count = enabled("notifications.activity.dock_badge") ? attentionCount(forDock: true) : 0
    NSApp?.dockTile.badgeLabel = count > 0 ? String(count) : nil
  }
  func requestNotifications() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) {
      [weak self] allowed, error in
      if !allowed {
        DispatchQueue.main.async {
          self?.show(error?.localizedDescription ?? "Notifications are off in System Settings.")
        }
      }
    }
  }
  func acknowledgeCurrentActivity() {
    guard let block else { return }
    let address = PaneAddress(host: host.id, block: block.id)
    if case .program = unreadPanes[address] {
      unreadPanes[address] = nil
      updateBadge()
    }
  }

  func activityChanges(_ old: [Session], _ host: Host, successfulExits: Set<String> = []) {
    let current = host.sessions.flatMap(\.tabs)
    let live = Set(current.flatMap(\.blocks).map(\.id))
    host.unseenOutput.formIntersection(live)
    let oldTabs = old.flatMap(\.tabs)
    let removed = Set(oldTabs.map(\.id)).subtracting(current.map(\.id))
    let silentTabs = mutedByHost[host.id] ?? []
    if !removed.isEmpty {
      unread.subtract(removed)
    }
    if !silentTabs.isEmpty && !isQuick {
      let stale = silentTabs.subtracting(current.map(\.id))
      updateMute(stale, on: host, muted: false, windows: [self])
    }
    if unreadPanes.keys.contains(where: { $0.host == host.id && !live.contains($0.block) }) {
      unreadPanes = unreadPanes.filter { $0.key.host != host.id || live.contains($0.key.block) }
    }
    defer {
      completedPanes = completedPanes.filter { $0.host != host.id || live.contains($0.block) }
      updateBadge()
    }
    // A reconnect is a baseline, never a batch of new notifications.
    let baseline = !host.connected || old.isEmpty
    let previous = Dictionary(uniqueKeysWithValues: oldTabs.flatMap(\.blocks).map { ($0.id, $0) })
    for tab in current {
      for pane in tab.blocks {
        let address = PaneAddress(host: host.id, block: pane.id)
        // The first agent report after a layout-only frame is still the
        // initial state. An already finished job must not ring on launch.
        guard !baseline, let prior = previous[pane.id], !prior.metadataPending else {
          if pane.state == "done" || pane.exited {
            completedPanes.insert(address)
          } else {
            completedPanes.remove(address)
          }
          continue
        }
        let changed = pane.state != prior.state
        if pane.completedNewWork(since: prior)
          || (changed && ["working", "error", "blocked"].contains(pane.state))
          || (pane.isAgent && !prior.isAgent && pane.state != "done")
          || (prior.exited && !pane.exited)
        {
          completedPanes.remove(address)
          if case .program = unreadPanes[address] { unreadPanes[address] = nil }
        }
        let state: String
        if pane.finishes(prior) {
          guard completedPanes.insert(address).inserted else { continue }
          state = "done"
        } else {
          guard pane.state != "done", changed || prior.message != pane.message else { continue }
          state = pane.state
        }
        reportActivity(state, pane, host, visible: true)
      }
    }
    // Public servers can send child_exited and remove its window within
    // one refresh. Only a confirmed successful exit is a completion.
    for id in successfulExits where !baseline && !live.contains(id) {
      guard let prior = previous[id], !prior.exited, !silentTabs.contains(prior.window),
        prior.state != "error", !completedPanes.contains(PaneAddress(host: host.id, block: id))
      else { continue }
      reportActivity("done", prior, host, visible: false)
    }
  }

  private func reportActivity(_ state: String, _ pane: Block, _ host: Host, visible: Bool) {
    guard statusEnabled(state) else { return }
    let focused = self.host === host && block?.id == pane.id && window?.isKeyWindow == true
    if visible && !focused && state != "working" {
      let address = PaneAddress(host: host.id, block: pane.id)
      if unreadPanes[address] != .manual { unreadPanes[address] = .program(state) }
    }
    guard !isMuted(pane.window, on: host), AppPresence.shared.presentsActivity(self, for: host.id)
    else { return }
    if (!focused || state == "done") && enabled("notifications.activity.sounds")
      && statusEnabled(state, "sound") && metric("notifications.activity.sound_volume") > 0
    {
      playStatusSound(state)
    }
    if visible && !focused && enabled("notifications.activity.system_notifications")
      && statusEnabled(state, "notifications")
    {
      notifications.post(
        pane.name, pane.message.nonempty ?? state.capitalized,
        for: PaneAddress(host: host.id, block: pane.id), replaceStatus: true)
    }
  }
  func openBlock(_ id: String) {
    for h in hosts {
      for tab in h.sessions.flatMap(\.tabs) where tab.blocks.contains(where: { $0.id == id }) {
        select(h, tab, block: id)
        window?.makeKeyAndOrderFront(nil)
        return
      }
    }
  }
}
