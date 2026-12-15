import AppKit
import UserNotifications

extension Workspace {
  func updateBadge() {
    let count = hosts.flatMap(\.sessions).flatMap(\.tabs).filter { tab in
      !muted.contains(tab.id)
        && (unread.contains(tab.id)
          || tab.blocks.contains { statusEnabled($0.state, "dock_badge") })
    }.count
    NSApp.dockTile.badgeLabel =
      enabled("notifications.activity.dock_badge") && count > 0 ? String(count) : nil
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
    for t in host.sessions.flatMap(\.tabs) where !muted.contains(t.id) {
      for b in t.blocks where statusEnabled(b.state) {
        guard let prior = previous[b.id], prior.state != b.state || prior.message != b.message
        else { continue }
        if block?.id == b.id && window?.isKeyWindow == true { continue }
        if b.state != "working" { unread.insert(t.id) }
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
