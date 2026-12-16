import AppKit
import Testing

@testable import Saurus

@Test func hostDraftPreservesUnknownKeysAndOrder() {
  var draft = HostDraft([
    "id": "host:abc", "label": "Studio", "icon": "macmini",
    "source": "init.lua:2", "updated_at": "yesterday", "added_from": "laptop",
    "endpoints": ["unix:///tmp/first", "ssh://build"],
    "extra": ["keep": "yes"],
  ])
  #expect(draft.editing && draft.valid)
  draft.label = "  Lab  "
  draft.addresses.swapAt(0, 1)
  draft.icon = ""
  let payload = draft.record
  #expect(payload.text("label") == "Lab")
  #expect(payload.text("added_from") == "laptop")
  #expect(payload.object("extra").text("keep") == "yes")
  #expect(payload.text("id") == "host:abc")
  #expect(payload["source"] == nil && payload["updated_at"] == nil && payload["icon"] == nil)
  #expect(payload["endpoints"] as? [String] == ["ssh://build", "unix:///tmp/first"])
  draft.addresses.append(.init(value: "  "))
  #expect(!draft.valid)
  #expect(!HostDraft().valid)
}

@Test @MainActor func connectionSurvivesHostEdits() {
  let ws = Workspace()
  let addresses = ["unix:///tmp/first", "unix:///tmp/second", "ssh://build"]
  let peer = Host("host:abc", "Studio", addresses[0])
  peer.record = ["endpoints": addresses]
  peer.connected = true
  ws.hosts = [ws.local, peer]
  ws.host = peer
  peer.nextEndpoint()
  #expect(peer.address == addresses[1])
  let updated: Object = [
    "host_id": peer.id, "address": addresses[0], "label": "Renamed", "endpoints": addresses,
    "record": ["endpoints": addresses, "icon": "server.rack"],
  ]
  ws.reconcileHosts([updated])
  #expect(ws.host === peer && ws.hosts.last === peer)
  #expect(peer.address == addresses[1] && peer.connected && peer.label == "Renamed")
  peer.nextEndpoint()
  #expect(peer.address == addresses[2])
  peer.nextEndpoint()
  #expect(peer.address == addresses[0])
}

@Test func rexHostURLAndName() {
  var draft = HostDraft(["endpoints": ["  studio.home.ts.net  "]])
  #expect(draft.valid && draft.endpoints == ["https://studio.home.ts.net"])
  #expect(draft.record.text("label") == "studio")
  draft.label = "My Laptop"
  draft.addresses[0].value = "studio.home.ts.net:8443/"
  #expect(draft.endpoints == ["https://studio.home.ts.net:8443"] && draft.name == "My Laptop")
  for address in [
    "build", "ssh://studio.home.ts.net", "user@studio.home.ts.net", "studio.ts.net.example",
    "unix:///tmp/a b",
  ] {
    draft.addresses[0].value = address
    #expect(draft.valid && draft.endpoints == [address])
  }
  for address in [
    "http://insecure", "https://name:pass@host", "https://bad/path", "-oProxyCommand", "ssh://",
    "https://", "unix://relative", "https://host:70000",
  ] {
    draft.addresses[0].value = address
    #expect(!draft.valid)
  }
  let shortcut = HostDraft(["endpoints": [HostEndpoint.localRex]])
  #expect(shortcut.valid && shortcut.macOnly && shortcut.name == "Rex on This Mac")
}

@Test func absoluteSocketHost() throws {
  let path = "/tmp/Studio One/literal%20name.sock"
  let draft = HostDraft(["endpoints": ["  " + path + "  ", "ssh://fallback"]])
  #expect(draft.valid && draft.name == "Studio One")
  #expect(draft.record["endpoints"] as? [String] == [path, "ssh://fallback"])
  #expect(HostEndpoint.target(path) == path)
  #expect(HostEndpoint.target("build") == "ssh://build")
  #expect(HostEndpoint.name("/rex.sock") == "rex.sock")
  #expect(!HostEndpoint.valid("relative/rex.sock"))
  #expect(!HostEndpoint.valid("/tmp/bad\nname"))
  let shortcut = HostDraft(["endpoints": [HostEndpoint.localRexPath]])
  #expect(shortcut.valid && shortcut.macOnly && shortcut.name == "Rex on This Mac")
  let invalid = SSHAgent(["remote_hosts.ssh.agent": "custom"])
  #expect(try invalid.environment(for: path, base: [:]) == nil)
}

@Test func explicitTailnetHTTP() {
  for host in ["build.demo.ts.net", "100.90.30.10", "[fd7a:115c:a1e0::8]"] {
    let url = "http://" + host + ":7297"
    #expect(HostEndpoint.valid(url))
    #expect(HostEndpoint.target(url) == url)
    #expect(HostEndpoint.resolved(url, port: "443") == url)
  }
  for host in ["example.org", "build.ts.net.other", "build..ts.net", "100.63.0.2",
               "100.115.92.4", "100.128.0.1", "127.0.0.1", "[::1]", "user@host.ts.net"] {
    #expect(!HostEndpoint.valid("http://" + host + ":7297"))
  }
}

@Test @MainActor func legacyHostBook() async throws {
  let suite = "saurus.host.lab." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let preferences = HostPreferences(defaults)
  let ws = Workspace(
    hostPreferences: preferences, helperURL: URL(fileURLWithPath: "/nonexistent/saurus"))
  let draft = HostDraft(["endpoints": ["studio.home.ts.net"]])
  #expect(throws: HostSaveFailure.self) {
    try ws.acceptHostReply(["error": ["message": "permission denied"]], draft: draft)
  }
  #expect(preferences.macRows.isEmpty)
  try ws.acceptHostReply(["error": ["message": "expected label and SSH host"]], draft: draft)
  let h = try #require(ws.hosts.last)
  #expect(
    h.id.hasPrefix("mac:") && h.label == "studio" && h.address == "https://studio.home.ts.net")
  preferences.pause(h.id, true)
  let second = Workspace(hostPreferences: HostPreferences(defaults))
  second.reconcileHosts([])
  let peer = try #require(second.hosts.last)
  #expect(peer.id == h.id && peer.bridge == nil)
  var changed = HostDraft(peer.record)
  changed.label = "Studio 2"
  try await second.saveHost(changed, ports: [8090])
  #expect(peer.label == "Studio 2" && preferences.ports(peer.record) == [8090])
  #expect(preferences.ports(["label": peer.label, "endpoints": ["https://another.test"]]).isEmpty)
  second.updateMacHosts([])
  #expect(second.hosts.count == 1 && preferences.macRows.isEmpty)
  ws.stop()
  second.stop()
}

// Optional desktop integration. Save to a disposable Saurus profile and compare
// the unselected sidebar session IDs to those reported by the Rex CLI.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_TEST_PEER"] != nil))
@MainActor func desktopRexHostURL() async throws {
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let suite = "saurus.host.lab." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  _ = NSApplication.shared
  let ws = Workspace(hostPreferences: HostPreferences(defaults), helperURL: helper)
  ws.start()
  defer { ws.stop() }
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<600 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: label, code: 1)
  }
  try await waitFor("local") { ws.local.connected }
  let draft = HostDraft(["label": "Rex Test", "endpoints": [try #require(env["SAURUS_TEST_PEER"])]])
  let expected = try #require(env["SAURUS_TEST_SESSIONS"]).components(separatedBy: ",").sorted()
  let ports = [env["SAURUS_TEST_PORT"].flatMap(Int.init)].compactMap { $0 }
  if env["SAURUS_TEST_LEGACY"] == "1" {
    try ws.acceptHostReply(["error": ["message": "expected label and SSH host"]], draft: draft)
  } else {
    try await ws.saveHost(draft, ports: ports)
  }
  try await waitFor("remote list") { ws.hosts.contains { $0.label == draft.name && $0.connected } }
  let h = try #require(ws.hosts.first { $0.label == draft.name })
  #expect(h.address == draft.endpoints.first)
  #expect(h.sessions.map(\.id).sorted() == expected)
  #expect(h.watching.isEmpty && ws.host === ws.local)
  if let port = ports.first {
    let manager = PortForwards.shared
    defer { manager.stop(hostID: h.id) }
    try await waitFor("forward") {
      manager.items.contains { $0.hostID == h.id && $0.local == port }
    }
    try await Task.sleep(for: .milliseconds(600))
    #expect(manager.items.first { $0.hostID == h.id }?.task.isRunning == true)
    let bridge = h.bridge
    try await ws.saveHost(HostDraft(h.record), ports: [])
    #expect(manager.items.allSatisfy { $0.hostID != h.id })
    #expect(bridge === h.bridge)
  }
}
