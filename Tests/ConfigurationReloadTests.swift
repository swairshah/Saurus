import SwiftUI
import Testing

@testable import Saurus

@Test func configurationIssues() throws {
  let rows = ConfigurationIssue.parse(
    [
      "payload": [
        "diagnostics": [
          ["severity": "warning", "message": "No command", "source": "common.lua:2"],
          ["severity": "error", "message": "Incorrect type", "source": "init.lua:4"],
        ]
      ]
    ], host: "Studio")
  #expect(rows.map(\.isError) == [false, true])
  #expect(rows[0].location == "Studio · common.lua:2")
  #expect(ConfigurationIssue.parse(["payload": Object()], host: "Local").isEmpty)
  #expect(ConfigurationIssue.parse([:], host: "Local").first?.isError == true)
  #expect(
    ConfigurationIssue.parse(["error": ["message": "Disconnected"]], host: "Lab").first?.message
      == "Disconnected")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_CONFIG_LAB"] == "1"))
@MainActor func desktopConfigurationReload() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let label = "saurus.reload.tests." + UUID().uuidString
  let prefs = try #require(UserDefaults(suiteName: label))
  defer { prefs.removePersistentDomain(forName: label) }
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let workspace = Workspace(hostPreferences: HostPreferences(prefs), helperURL: helper)
  let local = URL(fileURLWithPath: try #require(env["SAURUS_CONFIG"]))
  let remote = URL(fileURLWithPath: try #require(env["SAURUS_TEST_REMOTE_CONFIG"]))
  workspace.start()
  defer { workspace.stop() }
  func wait(_ reason: String, until test: () -> Bool) async throws {
    for _ in 0..<400 {
      if test() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: reason + " " + workspace.notice, code: 1)
  }
  try await wait("Connection") {
    workspace.hosts.count == 2 && workspace.hosts.allSatisfy(\.connected)
  }
  let studio = workspace.hosts[1]
  #expect(studio.label == "Studio")
  let connections = workspace.hosts.map(\.connectionGeneration)
  workspace.perform("session.refresh")
  try await wait("Manual refresh") { workspace.hosts.allSatisfy { $0.replies.isEmpty } }
  let valid = """
    rex.set("resume.trust.files",{command={"viewer",rex.match.name},detect=true})
    rex.action{name="reload_lab",title="Reloaded",run=function()return 42 end}
    rex.bind("ctrl+alt+u","reload_lab")
    """
  try valid.write(to: local, atomically: true, encoding: .utf8)
  try "\nrex.set(\"resume.defaults\",\"bad\")".write(to: remote, atomically: true, encoding: .utf8)
  workspace.perform("client.config.reload")
  let batch = try #require(workspace.reloadingConfiguration)
  workspace.perform("config.reload")
  #expect(batch === workspace.reloadingConfiguration)
  try await wait("Diagnostics") { workspace.reloadingConfiguration == nil }
  #expect(workspace.local.config.object("actions")["reload_lab"] != nil)
  let first = try #require(workspace.configurationIssues.first)
  #expect(first.host == "Studio")
  #expect(first.source == "init.lua:2")
  #expect(first.isError && workspace.notice.contains("Studio"))
  try valid.write(to: remote, atomically: true, encoding: .utf8)
  workspace.perform("config.reload")
  try await wait("Recovery") {
    workspace.reloadingConfiguration == nil
      && (!workspace.configurationIssues.isEmpty
        || studio.config.object("actions")["reload_lab"] != nil)
  }
  #expect(workspace.configurationIssues.isEmpty)
  #expect(studio.config.object("actions")["reload_lab"] != nil)
  #expect(workspace.hosts.map(\.connectionGeneration) == connections)
  #expect(workspace.notice == "Configuration reloaded on 2 servers")
  try "rex.set(\"resume.trust.bad\",{command={\"editor\",rex.match.any}})".write(
    to: local, atomically: true, encoding: .utf8)
  workspace.perform("config.reload")
  try await wait("Warning") { workspace.reloadingConfiguration == nil }
  let warning = try #require(workspace.configurationIssues.first)
  #expect(
    !warning.isError && warning.source == "init.lua:1" && warning.host == workspace.local.label)
  #expect(workspace.notice.contains("rex.match.any"))

  // Deliver the disconnect first, before either real reply is processed.
  // A delayed reply must not complete the next reload or reorder the issues.
  workspace.perform("config.reload")
  studio.cancelRoutes()
  try await wait("Cancelled request") { workspace.reloadingConfiguration == nil }
  #expect(workspace.configurationIssues.map(\.host) == [workspace.local.label, "Studio"])
  #expect(workspace.configurationIssues.map(\.isError) == [false, true])
  #expect(workspace.notice.contains("Studio") && workspace.notice.contains("disconnected"))
  try valid.write(to: local, atomically: true, encoding: .utf8)
  workspace.perform("config.reload")
  try await wait("Next reload") { workspace.reloadingConfiguration == nil }
  #expect(workspace.configurationIssues.isEmpty)
  #expect(workspace.notice == "Configuration reloaded on 2 servers")
}

@Test @MainActor func configurationReloadLayout() throws {
  _ = NSApplication.shared
  let workspace = Workspace()
  workspace.configurationIssues = [
    ConfigurationIssue(
      host: "Studio", source: "init.lua:2",
      message: "rex.set: \"resume.defaults\" must be a boolean, got string", isError: true),
    ConfigurationIssue(
      host: "This Mac", source: "common.lua:41",
      message:
        "setting: resume.trust.editor: rex.match.any needs detect = true, so this rule is ignored",
      isError: false),
  ]
  let row = VStack(spacing: 0) { ReloadConfigurationRow(ws: workspace) }
    .padding(.horizontal, 10).frame(width: 440)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    .padding(12).background(Color(nsColor: .windowBackgroundColor))
  for scheme in [ColorScheme.light, .dark] {
    let view = NSHostingView(rootView: row.environment(\.colorScheme, scheme))
    view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    let size = view.fittingSize
    #expect(size.width == 464 && size.height >= 160)
    view.frame = CGRect(origin: .zero, size: size)
    view.layoutSubtreeIfNeeded()
    if let folder = ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] {
      let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: image)
      let data = try #require(image.representation(using: .png, properties: [:]))
      let name = scheme == .dark ? "reload-dark.png" : "reload-light.png"
      try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }
  }
}
