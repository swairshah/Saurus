import AppKit
import Testing

@testable import Saurus

@Test func relaunchRequiresAnInstalledExecutable() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let missing = try #require(Bundle(url: folder))
  #expect(throws: CocoaError.self) { try AppRelaunch.schedule(bundle: missing) }
}

// The test process stands in for the quitting application. The parent probe
// verifies the resulting client on the selected server after this test exits.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_RELAUNCH_LAB"] != nil))
@MainActor func scheduleLocalServerRelaunch() throws {
  let root = try #require(ProcessInfo.processInfo.environment["SAURUS_RELAUNCH_LAB"])
  let url = URL(fileURLWithPath: root).appendingPathComponent("Saurus Lab.app")
  let bundle = try #require(Bundle(url: url))
  let identifier = try #require(bundle.bundleIdentifier)
  let env = try #require(bundle.infoDictionary?["LSEnvironment"] as? [String: String])
  try #require(identifier.hasPrefix("local.saurus.lab.") && env["CFFIXED_USER_HOME"] == root)
  try #require(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty)
  try AppRelaunch.schedule(bundle: bundle, environment: env, activate: false)
  Thread.sleep(forTimeInterval: 0.35)
  #expect(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty)
}

@Test func localServerNoticeDescribesOnlyAnActualSwitch() throws {
  for (choice, current) in [(LocalServerChoice.rex, LocalServer.saurus), (.saurus, .rex)] {
    let message = try #require(choice.switchMessage(from: current))
    #expect(message.contains("Relaunch to use \(choice.title)"))
    #expect(message.contains("stay on \(current.title)"))
    #expect(LocalServerChoice.automatic.switchMessage(from: current) == nil)
  }
  #expect(LocalServerChoice.saurus.switchMessage(from: .saurus) == nil)
  #expect(LocalServerChoice.rex.switchMessage(from: .rex) == nil)
}

@Test func localServerChoiceIsOptInAndRespectsCustomSockets() async throws {
  let suite = "local.saurus.server." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  func launch(_ env: [String: String] = [:]) -> LocalServerLaunch {
    LocalServerLaunch(defaults: defaults, environment: env, path: path.path)
  }
  #expect(launch().immediate == .saurus)
  defaults.set("unknown", forKey: LocalServerChoice.key)
  #expect(launch().immediate == .saurus)
  defaults.set("automatic", forKey: LocalServerChoice.key)
  #expect(await launch().result == .saurus)
  try Data().write(to: path)
  defer { try? FileManager.default.removeItem(at: path) }
  #expect(!LocalServerLaunch.privateSocket(path.path))
  #expect(launch().immediate == .saurus)
  defaults.set("rex", forKey: LocalServerChoice.key)
  let pinned = launch()
  #expect(pinned.immediate == .rex)
  #expect(launch(["SAURUS_SOCKET": "/tmp/custom.sock"]).immediate == .saurus)
  #expect(launch(["SAURUS_HOME": "/tmp/profile"]).immediate == .saurus)
  defaults.set("saurus", forKey: LocalServerChoice.key)
  #expect(await pinned.result == .rex)
  #expect(launch().immediate == .saurus)
}

@Test @MainActor func localServerRestorationAndQuickTerminal() throws {
  _ = NSApplication.shared
  let suite = "local.saurus.restoration." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let saurus = HostPreferences(defaults)
  let rex = HostPreferences(defaults, localServer: .rex)
  saurus.rememberWindow(WindowTarget(id: UUID(), host: "local", tab: "one", session: "a"))
  saurus.saveMutedTabs(["local": ["one"]])
  #expect(rex.lastWindow == nil && rex.mutedTabs.isEmpty)
  rex.rememberWindow(WindowTarget(id: UUID(), host: "local", tab: "two", session: "b"))
  #expect(saurus.lastWindow?.tab == "one" && rex.lastWindow?.tab == "two")
  let ws = Workspace(hostPreferences: rex)
  #expect(ws.local.address == HostEndpoint.localRex)
  #expect(ws.serverVersion.headline == "Rex Server")
  ws.reconcileHosts([
    ["host_id": "duplicate", "label": "Rex", "address": HostEndpoint.localRexPath]
  ])
  #expect(ws.hosts.count == 1)
  let quick = Workspace(hostPreferences: ws.hostPreferences)
  quick.configureQuickHost(ws.local)
  #expect(quick.host === quick.local && quick.hosts.count == 1)
  #expect(quick.host.address == HostEndpoint.localRex)
  ws.restartLocal()
  #expect(ws.notice.contains("Rex"))
  ws.perform("client.pair_device")
  #expect(!ws.showingPairDevice)
}

@Test @MainActor func rexHostConsentFollowsTheAddressesAndServer() throws {
  _ = NSApplication.shared
  let suite = "local.saurus.import." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let rex = HostPreferences(defaults, localServer: .rex)
  let ws = Workspace(hostPreferences: rex)
  defer { ws.stop() }
  let key = "host:" + UUID().uuidString
  let addresses = ["/tmp/one.sock", "/tmp/two.sock"]
  func replace(_ label: String, _ endpoints: [String]) throws -> Saurus.Host {
    let record: Object = ["id": key, "label": label, "endpoints": endpoints]
    ws.reconcileHosts([[
      "host_id": key, "label": label, "address": endpoints[0], "endpoints": endpoints,
      "record": record,
    ]])
    return try #require(ws.hosts.first { $0.id == key })
  }
  let imported = try replace("Lab", addresses)
  #expect(imported.bridge == nil && imported.connectionGeneration == 0)
  #expect(!rex.accepted(imported.approvalToken) && imported.homeToken.isEmpty)
  let quick = Workspace(hostPreferences: rex)
  quick.configureQuickHost(imported)
  #expect(quick.host.approvalToken == imported.approvalToken)
  #expect(HostPreferences(defaults).rexToken(key, addresses).isEmpty)
  #expect(rex.rexToken("mac:local", addresses).isEmpty)
  var rename = HostDraft(imported.record)
  rename.label = "Renamed"
  try ws.acceptHostReply(["payload": ["host": rename.record]], draft: rename)
  #expect(!rex.accepted(imported.approvalToken))
  rex.approve(imported.approvalToken)
  let updated = try replace("Renamed", addresses)
  #expect(updated === imported && rex.accepted(updated.approvalToken))
  let changed = try replace("Renamed", addresses.reversed())
  #expect(changed !== imported && changed.bridge == nil)
  #expect(!rex.accepted(changed.approvalToken))
  let draft = HostDraft(["label": "New", "endpoints": addresses])
  try ws.acceptHostReply(["payload": ["host": changed.record]], draft: draft)
  #expect(!rex.accepted(changed.approvalToken))
  ws.reconcileHosts([])
  #expect(ws.hosts.count == 1)
}

// scripts/check_desktop_hosts.py stages a private Rex socket under a disposable home.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REX_BOOK_LAB"] != nil))
@MainActor func desktopRexAddressBook() async throws {
  let env = ProcessInfo.processInfo.environment
  let root = URL(fileURLWithPath: try #require(env["SAURUS_REX_BOOK_LAB"]))
  let socket = root.appendingPathComponent("Library/Application Support/rex/server.sock")
  try #require(root.lastPathComponent.hasPrefix("saurus-compare."))
  try #require(socket.resolvingSymlinksInPath().path ==
    URL(fileURLWithPath: HostEndpoint.localRexPath).resolvingSymlinksInPath().path)
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let address = try #require(env["SAURUS_TEST_PEER"])
  let suite = "local.saurus.book." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  _ = NSApplication.shared
  let prefs = HostPreferences(defaults, localServer: .rex)
  func open() -> Workspace {
    let ws = Workspace(hostPreferences: prefs, helperURL: helper)
    AppPresence.shared.register(ws)
    ws.start()
    return ws
  }
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<400 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: label, code: 1)
  }
  let first = open()
  defer { first.stop() }
  try await waitFor("Rex host list") { first.hosts.count == 2 }
  let imported = first.hosts[1]
  #expect(imported.label == "Imported" && !prefs.accepted(imported.approvalToken))
  #expect(imported.bridge == nil)
  #expect(SidebarHosts(first).sections.last?.host === imported)
  prefs.approve(imported.approvalToken)
  first.reconnectHost(imported)
  try await waitFor("approved host") { imported.connected }
  let connection = try #require(imported.bridge)
  let second = open()
  defer { second.stop() }
  try await waitFor("approved in another window") {
    second.hosts.count == 2 && second.hosts[1].connected
  }
  var rename = HostDraft(imported.record)
  rename.label = "Renamed"
  rename.icon = "macmini"
  try await second.saveHost(rename, ports: [])
  try await waitFor("rename from another window") {
    imported.label == rename.name && imported.icon == rename.icon
  }
  #expect(imported.bridge === connection && first.host === first.local)
  var changed = rename.record
  changed["endpoints"] = [imported.address, address]
  second.local.call("hosts.put", ["host": changed])
  try await waitFor("changed fallback") {
    !imported.connected && first.hosts.contains { $0.id == imported.id && $0.endpoints.count == 2 }
  }
  let replacement = try #require(first.hosts.first { $0.id == imported.id })
  #expect(replacement.bridge == nil && !prefs.accepted(replacement.approvalToken))
  second.local.call("hosts.remove", ["id": imported.id])
  try await waitFor("remove final host") { first.hosts.count == 1 && second.hosts.count == 1 }
  try await first.saveHost(HostDraft(["label": "Added", "endpoints": [address]]), ports: [])
  try await waitFor("host saved from Saurus") {
    [first, second].allSatisfy { $0.hosts.count == 2 && $0.hosts[1].connected }
  }
  #expect(first.hosts[1].sessions.first?.id == env["SAURUS_TEST_SESSION"])
  #expect(second.hosts[1].label == "Added" && second.hosts[1].watching.isEmpty)
  let added = first.hosts[1]
  first.disconnectHost(added)
  #expect(!added.connected && !second.hosts[1].connected)
  let reopened = open()
  defer { reopened.stop() }
  try await waitFor("reopen saved hosts") { reopened.hosts.count == 2 }
  #expect(reopened.hosts[1].bridge == nil && reopened.hosts[1].status == "Disconnected")
  #expect(prefs.accepted(reopened.hosts[1].approvalToken))
  reopened.reconnectHost(reopened.hosts[1])
  try await waitFor("resume paused host") {
    [first, second, reopened].allSatisfy { $0.hosts[1].connected }
  }
}
