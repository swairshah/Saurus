import AppKit
import Testing
import UserNotifications

@testable import Saurus

private let terminalNotices = "notifications.macos.terminal_notifications"

private func noticeFrame(
  session: String = "work", pane: String = "job", creator: String = "com.superlogical.terminal",
  name: String = "desktop_notification", title: String = "", body: String = "Ready; ✓"
) -> Object {
  let report: Object = [
    "block_id": pane, "creator_name": creator, "name": name,
    "payload": ["title": title, "body": body, "host": "spoof", "block": "shell"],
  ]
  let data: Object = ["session_id": session, "event": ["type": "block_event", "payload": report]]
  return ["type": "event", "payload": ["type": "session_event", "payload": data]]
}

@Test @MainActor func terminalNoticePolicyAndProvenance() throws {
  let ws = activityFixture()
  let h = ws.local
  let job: Object = [
    "session_id": "work", "window_id": "tools", "block_id": "job",
    "creator_name": "com.superlogical.terminal", "label": "Runner",
  ]
  let win: Object = ["window_id": "tools", "layers": [["layer_id": "base", "blocks": [job]]]]
  h.sessions = [Session(["session_id": "work", "windows": [win]])]
  var requests = [UNNotificationRequest]()
  ws.notifications.deliver = { requests.append($0) }
  ws.notifications.active = { false }
  ws.prefs[terminalNotices] = "true"
  ws.receive(noticeFrame(), h)
  h.supportsTerminalNotifications = true
  ws.prefs[terminalNotices] = "false"
  ws.receive(noticeFrame(), h)
  ws.prefs[terminalNotices] = "true"
  ws.mutedByHost[ws.local.id, default: []].insert("tools")
  ws.receive(noticeFrame(), h)
  ws.mutedByHost[ws.local.id, default: []].remove("tools")
  ws.notifications.active = { true }
  ws.receive(noticeFrame(), h)
  ws.notifications.active = { false }
  h.connected = false
  ws.receive(noticeFrame(), h)
  h.connected = true
  h.closingBlocks.insert("job")
  ws.receive(noticeFrame(), h)
  h.closingBlocks.remove("job")
  ws.receive(noticeFrame(name: "progress_report"), h)
  ws.receive(noticeFrame(name: "selection_copied"), h)
  ws.receive(noticeFrame(session: "old"), h)
  ws.receive(noticeFrame(pane: "other"), h)
  ws.receive(noticeFrame(creator: "plugin"), h)
  ws.receive(noticeFrame(body: ""), h)
  #expect(requests.isEmpty)
  ws.receive(noticeFrame(), h)
  ws.receive(noticeFrame(title: "Build"), h)
  #expect(requests.map(\.content.title) == ["Runner", "Build"])
  #expect(Set(requests.map(\.identifier)).count == 2)
  let message = try #require(requests.first?.content)
  #expect(message.body == "Ready; ✓")
  #expect(message.userInfo["block"] as? String == "job")
  #expect(message.userInfo["host"] as? String == h.id)
}

@Test @MainActor func notificationClickSelectsOneWindowAndHost() throws {
  let first = activityFixture()
  let second = activityFixture()
  func remote(_ ws: Workspace) -> Saurus.Host {
    let h = Host("lab", "Lab", "unix:///tmp/lab")
    h.connected = true
    h.sessions = [activitySession()]
    ws.hosts.append(h)
    return h
  }
  let a = remote(first)
  let b = remote(second)
  let windows = [first, second]
  second.select(b, try #require(b.tab), block: "shell")
  second.markPane(b, "build", unread: true)
  DesktopNotifications.open("build", host: nil, in: windows)
  DesktopNotifications.open("build", host: "missing", in: windows)
  #expect(second.block?.id == "shell")
  DesktopNotifications.open("build", host: b.id, in: windows)
  #expect(first.host === first.local && first.block?.id == "shell")
  #expect(second.host === b && second.block?.id == "build")
  #expect(second.unreadPanes.isEmpty)
  a.connected = false
  b.closingBlocks.insert("quiet")
  DesktopNotifications.open("quiet", host: b.id, in: windows)
  #expect(second.block?.id == "build")
  DesktopNotifications.open("quiet", host: nil, in: [first])
  #expect(first.host === first.local && first.block?.id == "quiet")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_NOTICE_LAB"] != nil))
@MainActor func desktopTerminalNotifications() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let host = Host("lab", "Lab", try #require(env["SAURUS_NOTICE_LAB"]))
  let ws = Workspace(helperURL: helper)
  ws.hosts = [host]
  ws.host = host
  ws.prefs = [terminalNotices: "true"]
  var requests = [UNNotificationRequest]()
  ws.notifications.active = { false }
  ws.notifications.deliver = { requests.append($0) }
  ws.connect(host)
  defer { ws.stop() }
  func waitFor(_ title: String, _ satisfied: () -> Bool) async throws {
    for _ in 0..<200 {
      if satisfied() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "\(title) \(host.status) \(requests.map(\.content.body))", code: 1)
  }
  func tab(_ label: String) -> Saurus.Tab? { host.sessions.first { $0.label == label }?.tabs.first }
  try await waitFor("waiting for two terminals") {
    host.connected && tab("main") != nil && tab("notices") != nil
  }
  let main = try #require(tab("main"))
  let background = try #require(tab("notices"))
  let id = try #require(background.focused?.id)
  ws.select(host, main)
  #expect(host.supportsTerminalNotifications && !host.watching.contains(id))
  host.terminal("write", ["data": "Hidden\r"], block: id)
  try await waitFor("background notifications") { requests.count >= 2 }
  #expect(ws.tab?.id == main.id && !host.watching.contains(id))
  let content = try #require(requests.last?.content)
  #expect(content.title == "Build" && content.body == "Finished;ok")
  let blockID = try #require(content.userInfo["block"] as? String)
  let hostID = try #require(content.userInfo["host"] as? String)
  #expect(blockID == id && hostID == host.id)
  DesktopNotifications.open(blockID, host: hostID, in: [ws])
  #expect(ws.block?.id == id && host.watching.contains(id))
  host.terminal("write", ["data": "Visible\r"], block: id)
  try await waitFor("visible notifications") { requests.count >= 4 }
  ws.select(host, main)
  ws.select(host, background)
  try await Task.sleep(for: .milliseconds(200))
  #expect(requests.map(\.content.body) == ["Hidden", "Finished;ok", "Visible", "Finished;ok"])
}
