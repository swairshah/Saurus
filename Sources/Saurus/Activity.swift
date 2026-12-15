import AppKit
import UserNotifications

enum UnreadReason: Equatable {
  case manual
  case program(String)
}

extension Workspace {
  func paneUnread(_ host: Host, _ block: Block) -> Bool {
    unreadPanes[PaneAddress(host: host.id, block: block.id)] != nil
  }

  func tabUnread(_ host: Host, _ tab: Tab) -> Bool {
    unread.contains(tab.id) || tab.blocks.contains { paneUnread(host, $0) }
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
      return count + sidebarSessions(on: h).flatMap(\.tabs).filter { tab in
        guard !muted.contains(tab.id) else { return false }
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
    NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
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
  func notify(_ title: String, _ message: String, _ block: String) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = message
    content.userInfo = ["block": block]
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: block, content: content, trigger: nil))
  }
  func activityChanges(_ old: [Session], _ host: Host) {
    guard !old.isEmpty else { return }
    let previous = Dictionary(
      uniqueKeysWithValues: old.flatMap(\.tabs).flatMap(\.blocks).map { ($0.id, $0) })
    let current = host.sessions.flatMap(\.tabs)
    let live = Set(current.flatMap(\.blocks).map(\.id))
    let removed = Set(old.flatMap(\.tabs).map(\.id)).subtracting(current.map(\.id))
    if !removed.isEmpty {
      unread.subtract(removed)
      muted.subtract(removed)
    }
    if !unreadPanes.isEmpty {
      unreadPanes = unreadPanes.filter { $0.key.host != host.id || live.contains($0.key.block) }
    }
    for t in current where !muted.contains(t.id) {
      for b in t.blocks where statusEnabled(b.state) {
        guard let prior = previous[b.id], prior.state != b.state || prior.message != b.message
        else { continue }
        if self.host === host && block?.id == b.id && window?.isKeyWindow == true { continue }
        if b.state != "working" {
          let address = PaneAddress(host: host.id, block: b.id)
          if unreadPanes[address] != .manual { unreadPanes[address] = .program(b.state) }
        }
        if enabled("notifications.activity.sounds"), statusEnabled(b.state, "sound"),
          let sound = NSSound(
            named: NSSound.Name(statusSounds[statusOption(b.state, "sound_name")] ?? "Pop"))
        {
          sound.volume = Float(metric("notifications.activity.sound_volume") / 100)
          sound.play()
        }
        if enabled("notifications.activity.system_notifications")
          && statusEnabled(b.state, "notifications") && !NSApp.isActive
        {
          notify(b.name, b.message.nonempty ?? b.state.capitalized, b.id)
        }
      }
    }
    updateBadge()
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
