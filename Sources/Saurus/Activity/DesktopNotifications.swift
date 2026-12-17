import AppKit
import UserNotifications

@MainActor
struct DesktopNotifications {
  var active: () -> Bool = { NSApp.isActive }
  var deliver: (UNNotificationRequest) -> Void = { UNUserNotificationCenter.current().add($0) }

  func post(_ title: String, _ body: String, for target: PaneAddress, replaceStatus: Bool = false) {
    guard !active() else { return }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.userInfo = ["host": target.host, "block": target.block]
    // Activity updates replace the previous status. Independent messages
    // from the same terminal should each reach Notification Center.
    let id =
      replaceStatus
      ? "status:\(target.host.utf8.count):\(target.host):\(target.block)" : UUID().uuidString
    deliver(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  // A notification can outlive a tab move. Resolve it against the current
  // layout and raise just the window that already has this tab, if any.
  static func open(_ id: String, host hostID: String?, in windows: [Workspace]) {
    guard !id.isEmpty else { return }
    var matches = [PaneDestination]()
    for ws in windows {
      for h in ws.hosts where h.connected && (hostID == nil || hostID == h.id) {
        guard !h.closingBlocks.contains(id),
          let tab = h.sessions.lazy.flatMap(\.tabs).first(where: {
            $0.blocks.contains { $0.id == id }
          })
        else { continue }
        let target = PaneDestination(ws: ws, host: h, tab: tab, block: id)
        if !ws.isQuick || target.showing { matches.append(target) }
      }
    }
    // Older notifications only identify the block. Never guess between hosts.
    guard Set(matches.map { $0.host.id }).count == 1 else { return }
    PaneDestination.preferred(matches)?.open()
  }
}

@MainActor
struct PaneDestination {
  let ws: Workspace
  let host: Host
  let tab: Tab
  let block: String
  var showing: Bool { ws.host === host && ws.tab?.id == tab.id }

  static func preferred(_ matches: [Self]) -> Self? {
    matches.first(where: { $0.showing && $0.ws.window?.isKeyWindow == true })
      ?? matches.first(where: { $0.showing })
      ?? matches.first(where: { $0.ws.window?.isKeyWindow == true }) ?? matches.first
  }

  func open() {
    if let layer = tab.layers.first(where: {
      $0.minimized && $0.blocks.contains { $0.id == block }
    }) {
      host.call("session.set_layer_state", ["layer_id": layer.id, "state": "normal", "focus": true])
    }
    ws.select(host, tab, block: block)
    if let window = ws.window {
      if window.isMiniaturized { window.deminiaturize(nil) }
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
    }
  }
}

extension Workspace {
  func receiveTerminalNotification(_ data: Object, from h: Host) {
    let event = data.object("event")
    let report = event.object("payload")
    guard h.supportsTerminalNotifications, event.text("type") == "block_event",
      report.text("name") == "desktop_notification",
      report.text("creator_name") == "com.superlogical.terminal",
      let sid = data.text("session_id").nonempty, let id = report.text("block_id").nonempty,
      let session = h.sessions.first(where: { $0.id == sid }),
      let pane = session.tabs.lazy.flatMap(\.blocks).first(where: { $0.id == id }),
      pane.creator == "com.superlogical.terminal",
      AppPresence.shared.presentsActivity(self, for: h.id)
    else { return }
    let message = report.object("payload")
    terminalNotification(message.text("title"), message.text("body"), for: pane, on: h)
  }

  func terminalNotification(_ title: String, _ body: String, for pane: Block, on h: Host) {
    guard enabled("notifications.macos.terminal_notifications"), !isMuted(pane.window, on: h),
      h.connected, !pane.exited, h.hasPane(pane.id), !title.isEmpty || !body.isEmpty
    else { return }
    notifications.post(
      title.nonempty ?? displayTitle(pane).name, body, for: PaneAddress(host: h.id, block: pane.id))
  }
}
