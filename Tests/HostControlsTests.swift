import AppKit
import Testing

@testable import Saurus

@Test @MainActor func remoteSubscriptionUsesResolvedServerHints() async throws {
  let name = "saurus.tests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer {
    defaults.removePersistentDomain(forName: name)
    try? FileManager.default.removeItem(at: directory)
  }
  let prefs = HostPreferences(defaults)
  let address = "https://studio.example.com"
  let sessions = (0..<3).map { _ in "session:" + UUID().uuidString }
  let saved = Host("studio", "Studio", address)
  saved.rememberConnection(["endpoint_port": "7297"])
  prefs.rememberSessions(sessions, for: saved)
  for port in ["443", "7297"] {
    let helper = directory.appendingPathComponent("helper-" + port)
    let script = """
      #!/bin/sh
      IFS= read -r token
      echo '{"type":"saurus.recovery","endpoint_port":"\(port)"}'
      IFS= read -r request
      printf '%s' "$request" > "$0.subscription"
      IFS= read -r disconnect
      """
    try script.write(to: helper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let ws = Workspace(hostPreferences: prefs, helperURL: helper)
    let host = Host("studio", "Studio", address)
    ws.hosts.append(host)
    ws.host = host
    ws.connect(host)
    defer { ws.stop() }
    let file = helper.appendingPathExtension("subscription")
    for _ in 0..<150 {
      if (try? Data(contentsOf: file).isEmpty) == false { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let msg = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
    #expect(msg.text("method") == "saurus.subscribe")
    let payload = msg.object("payload")
    #expect(payload["prepare_selected"] as? Bool == true)
    #expect(payload["attach_session_ids"] as? [String] == (port == "7297" ? sessions : nil))
  }
}

@Test @MainActor func sessionHintsStayOnTheirHostAndResolvedPort() throws {
  let name = "saurus.tests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let prefs = HostPreferences(defaults)
  let sessions = (0..<150).map { _ in "session:" + UUID().uuidString }
  let url = "https://studio.example.com"
  let host = Host("studio", "Office", url)
  host.rememberConnection(["endpoint_port": "7297"])
  prefs.rememberSessions(sessions, for: host)
  let next = Host("studio", "Office renamed", url)
  #expect(prefs.sessionHints(for: next).isEmpty)
  next.rememberConnection(["endpoint_port": "443"])
  #expect(prefs.sessionHints(for: next).isEmpty)
  next.rememberConnection(["endpoint_port": "7297"])
  #expect(HostPreferences(defaults).sessionHints(for: next) == Array(sessions.prefix(128)))
  #expect(HostPreferences(defaults, localServer: .rex).sessionHints(for: next).isEmpty)
  #expect(prefs.sessionHints(for: Host("different", "Office", host.activeAddress)).isEmpty)
  next.address = "https://other.example.com:7297"
  #expect(prefs.sessionHints(for: next).isEmpty)
  next.address = url
  next.homeToken = "another directory"
  #expect(prefs.sessionHints(for: next).isEmpty)
  prefs.rememberSessions(["session:invalid", "malformed", sessions[1], sessions[0]], for: host)
  #expect(prefs.sessionHints(for: host) == [sessions[1], sessions[0]])
  prefs.rememberSessions([], for: host)
  #expect(prefs.sessionHints(for: host).isEmpty)
  for i in 0...16 {
    prefs.rememberSessions(Array(sessions.prefix(2)), for: Host("host-\(i)", "Lab", url))
  }
  #expect(prefs.sessionHints(for: Host("host-0", "Lab", url)).isEmpty)
  #expect(prefs.sessionHints(for: Host("host-1", "Lab", url)).count == 2)
}

@Test @MainActor func hostWaitsForTransportBeforeWatchingPanes() {
  let ws = Workspace()
  ws.local.watch(["pending"], controller: ws.controller, workspace: ws)
  #expect(ws.local.surfaces.isEmpty)
  #expect(ws.local.watching.isEmpty)
}

@Test @MainActor func hostListOrderAndPauseAreLocalChoices() throws {
  let name = "saurus.tests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  let settings = HostPreferences(defaults)
  let ws = Workspace(hostPreferences: settings)
  let a = Host("host:a", "Alpha", "unix:///tmp/a")
  let b = Host("host:b", "Beta", "unix:///tmp/b")
  let c = Host("host:c", "Gamma", "unix:///tmp/c")
  ws.hosts = [ws.local, a, b, c]
  ws.host = b
  b.connected = true
  b.active = "active-session"
  ws.moveHost(c, to: a)
  #expect(ws.hosts.map(\.id) == ["local", "host:c", "host:a", "host:b"])
  ws.moveHost(c, to: b)
  #expect(ws.hosts.map(\.id) == ["local", "host:a", "host:b", "host:c"])
  ws.moveHost(a, to: ws.local)
  ws.moveHost(ws.local, to: b)
  #expect(settings.order == ["host:a", "host:b", "host:c"])
  #expect(ws.host === b && ws.host.active == "active-session")
  let d = Host("host:d", "A new host", "unix:///tmp/d")
  #expect(
    settings.sorted([d, c, ws.local, b]).map(\.id) == ["local", "host:b", "host:c", "host:d"])
  var cancelled = ""
  b.routes["test"] = { msg in cancelled = msg.object("error").text("code") }
  let generation = b.connectionGeneration
  ws.disconnectHost(b)
  #expect(!b.connected && b.status == "Disconnected" && b.connectionGeneration != generation)
  #expect(cancelled == "client_unavailable" && b.routes.isEmpty)
  ws.disconnectHost(ws.local)
  #expect(settings.paused == [b.id])
  let other = Workspace(hostPreferences: HostPreferences(defaults))
  other.reconcileHosts([["host_id": b.id, "address": b.address, "label": "Renamed"]])
  let peer = try #require(other.hosts.last)
  #expect(peer.status == "Disconnected" && peer.bridge == nil)
  #expect(peer.connectionGeneration == 0)
  settings.pause(b.id, false)
  #expect(other.hostPreferences.paused.isEmpty)
}

// scripts/check_desktop_hosts.py supplies fresh private sockets and the bundled helper.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_DESKTOP_HOST_LAB"] == "1"))
@MainActor func desktopHostLifecycle() async throws {
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let suite = "saurus.host.lab." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  _ = NSApplication.shared
  func makeWindow() -> Workspace {
    let ws = Workspace(hostPreferences: HostPreferences(defaults), helperURL: helper)
    ws.start()
    return ws
  }
  func waitFor(_ description: String, _ ready: () -> Bool) async throws {
    for _ in 0..<300 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: description, code: 1)
  }

  let first = makeWindow()
  defer { first.stop() }
  try await waitFor("both remote hosts") {
    first.hosts.count == 4 && first.hosts.prefix(3).allSatisfy(\.connected)
      && first.hosts[3].bridge == nil
  }
  let lab = first.hosts[1]
  let studio = first.hosts[2]
  let missing = first.hosts[3]
  #expect(lab.label == "Lab" && studio.label == "Studio" && missing.label == "Unavailable")
  #expect(lab.address == lab.endpoints.last && lab.endpoints.count == 2)
  let active = try #require(lab.session?.id)
  let bridge = try #require(lab.bridge)
  first.moveHost(studio, to: lab)
  #expect(first.hosts[2] === lab && lab.session?.id == active && lab.bridge === bridge)
  #expect(SidebarHosts(first).sections.last?.host === missing)
  first.chooseHosts(.online)
  #expect(first.sidebarHosts.map(\.label) == ["This Mac", "Studio", "Lab"])
  first.disconnectHost(missing)
  let failedGeneration = missing.connectionGeneration
  first.disconnectHost(lab)
  try await Task.sleep(for: .milliseconds(1250))
  #expect(missing.bridge == nil && missing.connectionGeneration == failedGeneration)
  #expect(lab.bridge == nil && !lab.connected && studio.connected)
  first.stop()

  let second = makeWindow()
  defer { second.stop() }
  try await waitFor("saved host order") {
    second.hosts.count == 4 && second.hosts[1].connected
  }
  #expect(second.hosts.map(\.label) == ["This Mac", "Studio", "Lab", "Unavailable"])
  #expect(second.hostFilter == .online)
  #expect(second.sidebarHosts.map(\.label) == ["This Mac", "Studio"])
  second.chooseHosts(.all)
  #expect(SidebarHosts(second).disconnected.map(\.label) == ["Lab", "Unavailable"])
  let saved = second.hosts[2]
  #expect(saved.bridge == nil && saved.connectionGeneration == 0)
  second.reconnectHost(saved)
  try await waitFor("reconnect via fallback") { saved.connected }
  #expect(SidebarHosts(second).disconnected.map(\.label) == ["Unavailable"])
  #expect(saved.session?.id == active && saved.address == saved.endpoints.last)
  #expect(second.hosts[3].bridge == nil)
  second.disconnectHost(saved)

  try await second.reloadHome(["home", "set", studio.address, "--label", "Studio"])
  #expect(second.homeList.remote && second.homeList.online)
  try await second.saveHomeHost(HostDraft(["label": "Synchronized", "endpoints": [lab.address]]))
  let shared = try #require(second.hosts.first { $0.label == "Synchronized" })
  #expect(shared.bridge == nil && !second.hostPreferences.accepted(shared.homeToken))
  second.hostPreferences.approve(shared.homeToken)
  second.reconnectHost(shared)
  try await waitFor("shared host") { shared.connected }
  let connection = try #require(shared.bridge)
  var edit = HostDraft(shared.record)
  edit.label = "A new name"
  edit.icon = "macmini"
  try await second.saveHomeHost(edit)
  #expect(shared.bridge === connection && shared.label == edit.label && shared.icon == edit.icon)
  edit.addresses.append(.init(value: missing.address))
  try await second.saveHomeHost(edit)
  let changed = try #require(second.hosts.first { $0.label == edit.label })
  #expect(
    changed.homeToken != shared.homeToken && !second.hostPreferences.accepted(changed.homeToken))
  #expect(changed.bridge == nil && shared.bridge == nil)
  try await second.reloadHome(["hosts", "--expected-home=" + studio.address, "remove", changed.id])
  #expect(second.hosts.count == 4)
  try await second.reloadHome(["home", "unset"])
  #expect(!second.homeList.remote)
}
