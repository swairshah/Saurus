import AppKit
import Testing

@testable import Saurus

private let stamp = "2026-12-15T01:30:12Z"
private func build(
  _ stamp: String = "", _ revision: String = "8784ec9", min: Int = 0, max: Int = 41
) -> ServerBuild? {
  ServerBuild([
    "rex_version": "0.1.0", "built_at": stamp, "commit": revision,
    "api_min_revision": min, "api_revision": max,
  ])
}

@Test @MainActor func serverBuildIdentity() throws {
  var version = ServerVersion(connected: true, running: build(stamp), included: build(stamp))
  #expect(version.source == "Included with this app")
  #expect(version.compatibility == "Compatible · API 41")
  version.running = build("2026-12-15T01:30:13Z")
  #expect(version.source == "Different build")
  version.running = build(stamp, "8723aca")
  #expect(version.source == "Different build")
  version.running = ServerBuild(["rex_version": "0.1.0", "api_revision": 41])
  #expect(version.source == "Build unknown")
  #expect(version.compatibility == "Compatible · API 41")
  #expect(version.report.contains("Included 0.1.0 · 8784ec9"))
  version.running = build(min: 42, max: 48)
  #expect(version.compatibility == "Incompatible API versions")
  version.running = build(min: 50, max: 48)
  #expect(version.compatibility == "API compatibility unknown")
  version.running = build(min: 30, max: 34)
  #expect(version.compatibility == "Compatible · API 34")
  version.connected = false
  #expect(version.summary == "Offline")
  #expect(!version.report.contains("Running"))
  #expect(ServerBuild(["rex_version": "version\nsecond line"]) == nil)
}

@Test @MainActor func serverVersionMenuAndDisconnect() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  let menu = NSMenu()
  ws.local.connected = true
  ws.local.serverBuild = build(stamp)
  AppPresence.shared.populate(menu, version: ws.serverVersion)
  #expect(menu.items.filter { $0.title.contains("8784ec9") }.count == 1)
  ws.local.detach("Disconnected")
  #expect(ws.local.serverBuild == nil)
  AppPresence.shared.populate(menu, version: ws.serverVersion)
  #expect(menu.items.allSatisfy { !$0.title.contains("8784ec9") })
  #expect(menu.item(withTitle: "Offline") != nil)
  #expect(menu.items.filter { $0.title == "Open Saurus" }.count == 1)
}

@Test func serverBuildDatePrecision() throws {
  let coarse = try #require(serverDate("2026-12-15T14:18:01Z"))
  let fine = try #require(serverDate("2026-12-15T14:18:01.762880131Z"))
  #expect(abs(fine.timeIntervalSince(coarse) - 0.762880131) < 0.001)
  #expect(serverDate("invalid") == nil)
}
