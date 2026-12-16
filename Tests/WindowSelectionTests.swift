import AppKit
import Testing

@testable import Saurus

private func sampleSession(_ id: String, _ active: String, _ tabs: [String]) -> Session {
  Session([
    "session_id": id, "label": id, "active_window_id": active,
    "windows": tabs.map { ["window_id": $0] },
  ])
}

@MainActor @Test func windowSelectionSurvivesOtherClientsAndTransfer() {
  let host = Host("local", "Lab", "")
  func receive(_ sessions: [Session], active: String) {
    let prior = host.sessions
    host.sessions = sessions
    host.reconcileSelection(previous: prior, defaultSession: active, quick: false)
  }
  let one = sampleSession("one", "a", ["a", "b"])
  let two = sampleSession("two", "c", ["c", "d"])
  receive([one, two], active: "one")
  #expect(host.tab?.id == "a")
  // Another client opens a tab and switches sessions while we're attached.
  receive([sampleSession("one", "new", ["b", "a", "new"]), two], active: "two")
  #expect(host.tab?.id == "a")
  host.detach("reconnect")
  receive([one, sampleSession("two", "d", ["c", "d"])], active: "two")
  #expect(host.tab?.id == "a")
  #expect(host.sessions[1].active == "c")
  // Keep the selected terminal when moved to another session.
  receive([sampleSession("one", "b", ["b"]), sampleSession("two", "d", ["c", "a", "d"])],
          active: "one")
  #expect(host.active == "two" && host.tab?.id == "a")
  receive([one, two], active: "two")
  #expect(host.active == "one" && host.tab?.id == "a")
  receive([sampleSession("one", "b", ["b"]), two], active: "two")
  #expect(host.tab?.id == "b")
  receive([two], active: "two")
  #expect(host.tab?.id == "c")
}

@MainActor @Test func windowSelectionUsesLocalReplyInEitherOrder() {
  let host = Host("local", "Lab", "")
  let one = sampleSession("one", "a", ["a"])
  host.sessions = [one]
  host.active = one.id
  host.selectResult(["window_id": "b"], session: "one")
  #expect(host.tab?.id == "a")
  host.sessions = [sampleSession("one", "a", ["a", "b"])]
  host.reconcileSelection(previous: [one], defaultSession: "one", quick: false)
  #expect(host.tab?.id == "b" && host.pendingSelection == nil)
  host.selectResult(["window_id": "a"], session: "one")
  #expect(host.tab?.id == "a")
  host.selectResult(["session_id": "two", "initial_windows": [["window_id": "c"]]], session: "")
  host.cancelSelectionRequest()
  host.sessions.append(sampleSession("two", "c", ["c"]))
  host.reconcileSelection(previous: [one], defaultSession: "two", quick: false)
  #expect(host.tab?.id == "a")
  host.selectResult(["session_id": "two"], session: "")
  #expect(host.tab?.id == "c")
}

@MainActor @Test func windowSelectionReturnsToLastPaneAcrossHosts() throws {
  let ws = activityFixture()
  let local = ws.local
  let remote = Host("remote", "Remote", "")
  remote.connected = true
  ws.hosts.append(remote)
  func row(_ id: String, _ label: String, empty: Bool = false) -> Object {
    let pane: Object = ["block_id": id, "session_id": id, "window_id": id]
    let tab: Object = [
      "window_id": id, "focused_block_id": id, "layers": [["blocks": [pane]]],
    ]
    return ["session_id": id, "label": label, "windows": empty ? [] : [tab]]
  }
  let quick = row("q", "Quick Terminal")
  let work = row("new", "New")
  let other = row("other", "Other")
  let empty = row("new", "New", empty: true)
  func snapshot(_ rows: [Object]) {
    ws.receive(["type": "state", "state": ["sessions": rows, "active_session_id": "new"]], remote)
  }
  snapshot([quick, other, work])
  ws.select(local, try #require(local.tab), block: "review")
  ws.select(remote, try #require(remote.sessions.last?.tab))
  ws.collapsed = [local.id, "work"]
  snapshot([quick, other, empty])
  #expect(ws.host === local && ws.block?.id == "review")
  #expect(ws.collapsed.isEmpty)
  #expect(remote.tab?.id == "other")
  // A later snapshot from the background host must not take focus back.
  snapshot([quick, other, work])
  #expect(ws.host === local && ws.block?.id == "review")
  ws.select(remote, try #require(remote.tab))
  ws.select(remote, try #require(remote.sessions.last?.tab))
  snapshot([quick, other])
  #expect(ws.host === remote && ws.block?.id == "other")
  snapshot([quick])
  #expect(ws.host === local && ws.block?.id == "review")
  #expect(remote.tab == nil)
}

@MainActor @Test func windowSelectionSkipsRetainedEmptySessions() {
  let h = Host("local", "Lab", "")
  let empty = sampleSession("one", "", [])
  let other = sampleSession("two", "b", ["b"])
  h.sessions = [empty, other]
  #expect(!h.reconcileSelection(previous: [], defaultSession: "one", quick: false))
  #expect(h.tab?.id == "b")
  let previous = h.sessions
  h.sessions = [empty]
  #expect(h.reconcileSelection(previous: previous, defaultSession: "one", quick: false))
  #expect(h.tab == nil)
  h.active = "two"
  #expect(!h.reconcileSelection(previous: previous, defaultSession: "one", quick: true))
  #expect(h.active == "two")
}

@MainActor @Test func windowSelectionRestoresTabThenSessionWithoutChangingOtherHosts() throws {
  let host = Host("lab", "Lab", "")
  let original = WindowTarget(id: UUID(), host: "lab", tab: "b", session: "two")
  host.active = "one"
  host.sessions = [
    sampleSession("one", "a", ["a"]), sampleSession("two", "c", ["b", "c"]),
  ]
  #expect(host.restoreWindow(original))
  #expect(host.active == "two" && host.tab?.id == "b")
  // A tab can move between the user's action and the new client's first snapshot.
  host.sessions = [
    sampleSession("one", "a", ["a", "b"]), sampleSession("two", "c", ["c"]),
  ]
  #expect(host.restoreWindow(original))
  #expect(host.active == "one" && host.tab?.id == "b")
  host.sessions[0] = sampleSession("one", "a", ["a"])
  let move = WindowTarget(id: UUID(), host: "lab", tab: "b")
  let decoded = try JSONDecoder().decode(WindowTarget.self, from: JSONEncoder().encode(move))
  #expect(!host.restoreWindow(decoded))
  #expect(host.tab?.id == "a")
  #expect(host.restoreWindow(original))
  #expect(host.tab?.id == "c")
  #expect(!host.restoreWindow(WindowTarget(id: UUID(), host: "work", tab: "a", session: "one")))
  host.sessions.append(sampleSession("Quick Terminal", "q", ["q"]))
  #expect(!host.restoreWindow(
    WindowTarget(id: UUID(), host: "lab", tab: "q", session: "Quick Terminal")))
  #expect(host.tab?.id == "c")
}

@MainActor @Test func windowSelectionUsesLastRegularSessionAndUniqueIdentities() throws {
  let suite = "saurus-window-\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let prefs = HostPreferences(defaults)
  let ws = Workspace(hostPreferences: prefs)
  #expect(ws.newWindowTarget == nil)
  let saved = WindowTarget(id: UUID(), host: "remote", tab: "logs", session: "project")
  prefs.rememberWindow(saved)
  #expect(ws.newWindowTarget?.host == saved.host)
  #expect(ws.newWindowTarget?.session == saved.session)
  #expect(ws.newWindowTarget?.tab == saved.tab)
  #expect(ws.newWindowTarget?.id != ws.newWindowTarget?.id)
  ws.local.connected = true
  ws.local.active = "work"
  ws.local.sessions = [activitySession()]
  #expect(ws.newWindowTarget?.tab == "main")
  #expect(ws.newWindowTarget?.id != ws.newWindowTarget?.id)
  ws.rememberWindow()  // A background window has no claim on the saved location.
  ws.isQuick = true
  #expect(ws.newWindowTarget?.tab == saved.tab)
}

@MainActor @Test func windowSelectionDoesNotStealFocusOnLateRemoteSnapshot() throws {
  _ = NSApplication.shared
  let target = WindowTarget(id: UUID(), host: "remote", tab: "logs", session: "project")
  let ws = Workspace(target: target)
  let remote = Host("remote", "Remote", "")
  remote.connected = true
  ws.hosts.append(remote)
  ws.local.connected = true
  ws.local.active = "work"
  ws.local.sessions = [activitySession()]
  ws.select(ws.local, try #require(ws.local.tab), block: "review")
  let state: Object = [
    "sessions": [["session_id": "project", "windows": [["window_id": "logs"]]]],
    "active_session_id": "project",
  ]
  ws.receive(["type": "state", "state": state], remote)
  #expect(remote.tab?.id == "logs")
  #expect(ws.host === ws.local && ws.block?.id == "review")
}

@MainActor @Test func windowSelectionDoesNotResumeAPausedHost() throws {
  _ = NSApplication.shared
  let suite = "saurus-paused-window-\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let prefs = HostPreferences(defaults)
  defaults.set(["remote"], forKey: "pausedHosts")
  prefs.macHosts = [["id": "remote", "label": "Studio", "endpoints": ["unix:///tmp/paused.sock"]]]
  let target = WindowTarget(id: UUID(), host: "remote", tab: "logs", session: "project")
  let ws = Workspace(target: target, hostPreferences: prefs)
  ws.local.connected = true
  ws.local.active = "work"
  ws.local.sessions = [activitySession()]
  ws.reconcileHosts([])
  ws.resolveWindowHost(waitingForDirectory: false)
  let remote = try #require(ws.hosts.first { $0.id == target.host })
  #expect(remote.bridge == nil && !remote.connected)
  #expect(ws.host === ws.local && ws.tab?.id == "main")
  // Connecting that host later should not trigger a stale window request.
  remote.connected = true
  let state: Object = [
    "sessions": [["session_id": "project", "windows": [["window_id": "logs"]]]],
    "active_session_id": "project",
  ]
  ws.receive(["type": "state", "state": state], remote)
  #expect(ws.host === ws.local && ws.tab?.id == "main")
}
