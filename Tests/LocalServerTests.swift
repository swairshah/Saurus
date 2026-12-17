import AppKit
import Testing

@testable import Saurus

@Test func localServerNoticeDescribesOnlyAnActualSwitch() throws {
  for (choice, current) in [(LocalServerChoice.rex, LocalServer.saurus), (.saurus, .rex)] {
    let message = try #require(choice.switchMessage(from: current))
    #expect(message.contains("⌘Q"))
    #expect(message.contains("reopen it to use \(choice.title)"))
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
