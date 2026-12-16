import AppKit
import Testing

@testable import Saurus

@Test @MainActor func clientRecoveryScopes() {
  let h = Saurus.Host("recovery", "Test", "https://example.test")
  let now = ContinuousClock.now
  let hello: Object = ["client_id": "client:test", "token": "fixture"]
  #expect(h.retryDelay(attempt: 5, local: false, now: now) == nil)
  h.rememberConnection(hello)
  let original = h.undoScope
  h.endConnection(unexpected: true, now: now)
  #expect(h.retryDelay(attempt: 5, local: false, now: now.advanced(by: .seconds(10))) == 5)
  #expect(h.retryDelay(attempt: 10, local: false, now: now.advanced(by: .seconds(51))) == nil)
  h.address = "https://another.example.test"
  #expect(h.tokenForConnection(now: now) == "")
  h.address = "ssh://example.test"
  #expect(h.tokenForConnection(now: now) == "")
  h.address = "https://example.test"
  h.endConnection(unexpected: true, now: now.advanced(by: .seconds(55)))
  #expect(h.tokenForConnection(now: now.advanced(by: .seconds(59))) == "fixture")
  #expect(h.tokenForConnection(now: now.advanced(by: .seconds(60))) == "")
  h.rememberConnection(["client_id": "client:test", "token": "changed", "resumed": true])
  #expect(h.undoScope == original)
  h.endConnection(unexpected: true, now: now)
  #expect(h.tokenForConnection(now: now) == "changed")
  h.rememberConnection(["client_id": "client:other", "token": "other", "resumed": true])
  #expect(h.undoScope != original)
  let other = h.undoScope
  h.endConnection(unexpected: false)
  #expect(h.tokenForConnection() == "")
  #expect(h.undoScope != other)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_RECOVERY_ADDRESS"] != nil))
@MainActor func desktopConnectionRecovery() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let address = try #require(env["SAURUS_RECOVERY_ADDRESS"])
  let marker = env["SAURUS_RECOVERY_MARKER"]
  ws.prefs = ["interface.undo_close.time_limit": "30"]
  if let agent = env["SAURUS_SSH_AGENT_SOCKET"] {
    ws.prefs["remote_hosts.ssh.agent"] = "custom"
    ws.prefs["remote_hosts.ssh.custom_path"] = agent
  }
  defer { ws.stop() }
  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<1100 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(step) \(ws.host.status) \(ws.notice)", code: 1)
  }
  let h: Saurus.Host
  if marker == nil {
    h = Saurus.Host("recovery", "Lab", address)
    ws.hosts.append(h)
    ws.connect(h)
  } else {
    ws.start()
    try await waitFor("saved host") { ws.hosts.contains { $0.address == address } }
    h = try #require(ws.hosts.first { $0.address == address })
    try #require(h !== ws.local)
  }
  ws.host = h
  try await waitFor("connect") { h.connected && h.session?.tabs.count == 2 }
  let first = try #require(h.session?.tabs.first)
  let original = try #require(first.focused?.id)
  let client = h.controlID
  try #require(!client.isEmpty)
  let scope = h.undoScope
  ws.closeItem(h, tab: first.id)
  try await waitFor("held tab") {
    h.session?.tabs.count == 1 && ws.recentCloses.last?.pending == false
  }
  for round in 0..<2 {
    if let marker {
      // The harness cuts the private socket and leaves the first retry offline.
      try Data().write(to: URL(fileURLWithPath: marker + String(round)))
    } else {
      let pipe = try #require(h.bridge)
      pipe.process.terminate()
    }
    try await waitFor("dropped transport") { !h.connected && h.bridge == nil }
    if marker == nil { ws.connect(h) }
    try await waitFor("recovery") { h.connected && h.session?.tabs.count == 1 }
    try #require(h.controlID == client && h.undoScope == scope)
  }
  ws.reopen()
  try await waitFor("original pane restored") {
    ws.recentCloses.isEmpty && ws.block?.id == original && ws.tab?.id == first.id
  }
  var accepted = false
  h.terminal("write", ["data": "after-loss\r"], block: original) { _ in accepted = true }
  try await waitFor("write on recovered shell") {
    accepted && ws.notice.isEmpty && h.connected && h.session?.tabs.count == 2
  }
  h.detach("Explicit disconnect")
  ws.connect(h)
  try await waitFor("fresh connection") { h.connected && h.session?.tabs.count == 2 }
  #expect(h.controlID != client && h.undoScope != scope)
  let presence = AppPresence()
  presence.register(ws)
  presence.disconnectOnQuit()
  #expect(h.bridge == nil && !h.connected)
}
