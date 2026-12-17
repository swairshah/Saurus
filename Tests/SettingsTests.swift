import Foundation
import Testing

@testable import Saurus

@Test func pluginOwnershipControlsTheToggle() {
  func canChange(_ state: String, configured: Bool = true, enabled: Bool = false) -> Bool {
    BackgroundPlugins(configured: configured, enabled: enabled, state: state, error: nil).canChange
  }
  #expect(!canChange("off", configured: false))
  #expect(canChange("off"))
  #expect(!canChange("external"))
  #expect(canChange("running", enabled: true))
  #expect(canChange("retrying", configured: false, enabled: true))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REXD_BACKGROUND"] != nil))
@MainActor func desktopBackgroundPlugins() async throws {
  let env = ProcessInfo.processInfo.environment
  let path = try #require(env["SAURUS_REXD_BACKGROUND"])
  let setup = AgentSetup(executable: URL(fileURLWithPath: path))
  await setup.updatePlugins()
  try #require(setup.plugins?.state == "off", "\(setup.pluginIssue)")
  #expect(setup.plugins?.canChange == true)
  await setup.updatePlugins(enabled: true)
  #expect(setup.plugins?.state == "running", "\(setup.pluginIssue)")
  #expect(setup.plugins?.enabled == true)
  await setup.updatePlugins(enabled: false)
  #expect(setup.plugins?.state == "off")
  #expect(setup.plugins?.enabled == false)
  #expect(setup.pluginIssue.isEmpty)
}

@Test func settingsNavigation() {
  for page in PageHistory.pages {
    let address = page.lowercased().replacingOccurrences(of: " ", with: "_")
    #expect(PageHistory(address).page == page)
  }
  #expect(PageHistory("advanced_fonts").category == "Terminal")
  #expect(PageHistory("unknown").page == "General")
  var h = PageHistory("General")
  h.back()
  #expect(h.page == "General")
  h.show("Interface")
  h.show("Tabs")
  #expect(h.category == "Interface")
  h.back()
  #expect(h.page == "Interface")
  h.forward()
  #expect(h.page == "Tabs")
  h.back()
  h.show("Terminal")
  h.show("Advanced Fonts")
  #expect(h.category == "Terminal")
  #expect(h.next.isEmpty)
  h.back()
  h.back()
  #expect(h.page == "Interface")
}

@Test func shortcutCollisions() {
  let map = ShortcutMap(saved: ["session.new": "ctrl+cmd+n"], lua: ["ctrl+g", "ctrl+space>x"])
  #expect(map.problem("ctrl+cmd+n", for: "pane.zoom") != nil)
  #expect(map.shadowsLua("ctrl+space"))
  #expect(map.shadowsLua("ctrl+g"))
  #expect(map.problem("ctrl+g", for: "pane.zoom") == nil)
  #expect(map.export.contains("rex.bind(\"ctrl+cmd+n\", \"session.new\")"))
  #expect(map.problem("cmd+t", for: "pane.zoom") != nil)
  #expect(map.problem("a", for: "pane.zoom") != nil)
  #expect(map.problem("cmd+n", for: "pane.zoom") == nil)
  #expect(map.problem("shift+cmd+n", for: "pane.zoom") != nil)
  #expect(map.problem("ctrl+cmd+n", for: "session.new") == nil)
}

@Test func agentSkillStateProtectsUserManagedFiles() throws {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  let sample = Data(
    #"[{"id":"claude","detected":true,"items":[{"kind":"skill","state":"foreign"}]},{"id":"codex","detected":true,"items":[{"kind":"skill","state":"current","session_naming":true},{"kind":"hook","state":"missing"}]}]"#
      .utf8)
  let entries = try decoder.decode([AgentSkill].self, from: sample)
  #expect(!entries[0].editable && !entries[0].installed)
  #expect(entries[1].editable && entries[1].installed && !entries[1].complete)
  #expect(entries[1].names)
}
@Test @MainActor func appIconKeepsVisibilityWithoutAlternateArtwork() throws {
  let ws = Workspace()
  // An older profile can still have an alternate saved.
  ws.prefs = ["interface.app_icon.selection": "twilight"]
  let prefix = "interface.app_icon."
  let control = "interface.app_icon.show_app_icon"
  #expect(settingsPreferences.map(\.id).filter { $0.hasPrefix(prefix) } == [control])
  let visible = try #require(preferences.first { $0.id == control })
  #expect(visible.options == ["dock_and_menu_bar", "dock_only", "menu_bar_only"])
  let actions = Workspace.offeredActions.map { $0.text("name") }
  #expect(actions.filter { $0.hasPrefix("client.setting." + prefix) } == [visible.action])
  #expect(!ws.choices().contains { $0.id == "client.setting.interface.app_icon.selection" })
  #expect(!ws.shortcutChoices().contains { $0.id == "client.setting.interface.app_icon.selection" })
}

@Test func uniquePreferences() {
  #expect(Set(preferences.map(\.id)).count == preferences.count)
  #expect(Set(commands.map(\.id)).count == commands.count)
  for p in preferences {
    if !p.options.isEmpty { #expect(p.options.contains(p.initial)) }
    if let range = p.limits { #expect(range.contains(Int(p.initial) ?? Int.min)) }
  }
}

@Test func minimizedPanePlacement() {
  let size = CGSize(width: 700, height: 400)
  #expect(PaneCorner.nearest(to: CGPoint(x: -10, y: 180), size: size) == .topLeft)
  #expect(PaneCorner.nearest(to: CGPoint(x: 740, y: 150), size: size) == .topRight)
  #expect(PaneCorner.nearest(to: CGPoint(x: 200, y: 430), size: size) == .bottomLeft)
  #expect(PaneCorner.nearest(to: CGPoint(x: 450, y: 205), size: size) == .bottomRight)
}

@Test func customAppearanceLimits() {
  let all = BackdropStyle(
    transparency: 120, blur: 220, saturation: -1, brightness: -310, followsFocus: true,
    highlights: false)
  #expect(all.opacity == 0 && all.blur == 2 && all.saturation == 0 && all.brightness == -1)
  let half = BackdropStyle(
    transparency: 50, blur: 0, saturation: 130, brightness: 80, followsFocus: true,
    highlights: false)
  #expect(half.opacity == 0.5 && half.blur == 0 && half.saturation == 1.3 && half.brightness == 0.8)
  #expect(PageHistory("Advanced Customization").category == "Interface")
}

@Test func shortcutLuaExportPreservesScope() {
  let exported = ShortcutMap(
    saved: [
      "host:local-only-id:my_action": "ctrl+cmd+r", "client.visibility.toggle": "ctrl+escape",
      "session.new": "Command+Control+N",
    ], lua: []
  ).export
  #expect(!exported.contains("local-only-id"))
  #expect(exported.contains("remote action \"my_action\""))
  #expect(exported.contains("available from other apps"))
  #expect(exported.contains(#"rex.bind("ctrl+esc", "client.visibility.toggle")"#))
  #expect(exported.contains(#"rex.unbind("cmd+n", "session.new")"#))
  #expect(exported.contains(#"rex.bind("ctrl+cmd+n", "session.new")"#))
  #expect(exported.components(separatedBy: "rex.bind(").count == 3)
}

@Test @MainActor func programRestoreReviewTracksThePaneAndExplainsPolicy() throws {
  let records: [Object] = [
    ["block_id": "lab-1-pane", "session_id": "lab", "program": "claude", "ready": true],
    ["block_id": "lab-0-pane", "session_id": "lab", "program": "claude", "ready": true],
    ["block_id": "home-0-pane", "session_id": "home", "program": "pi", "ready": false,
      "reason": "no_rule"],
  ]
  #expect(ProgramRestorePreview([:]) == nil)
  let status: Object = ["program_restore": ["enabled": true, "records": records] as Object]
  let preview = try #require(ProgramRestorePreview(status))
  #expect(preview.entries.count == 3)
  #expect(preview.entries[2].detail == "No matching resume rule")
  #expect(preview.restartNotice.contains("Claude Code × 2"))
  #expect(preview.restartNotice.contains("One reported program won’t resume"))
  let disabled: Object = ["program_restore": ["enabled": false, "records": records] as Object]
  let off = try #require(ProgramRestorePreview(disabled))
  #expect(off.entries.allSatisfy { !$0.ready })
  #expect(!off.restartNotice.contains("Claude Code"))

  let ws = activityFixture()
  ws.local.connected = true
  ws.local.sessions = [pickerSession("home"), pickerSession("lab", count: 2)]
  ws.local.active = "home"
  ws.local.sessions[1].tabs.reverse()
  let target = preview.entries[0]
  #expect(target.showPane(in: ws))
  #expect(ws.local.active == "lab" && ws.local.block?.id == "lab-1-pane")
  ws.local.sessions[1].tabs.removeFirst()
  #expect(!target.showPane(in: ws))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_AGY_SETUP"] != nil))
@MainActor func desktopAntigravitySetup() async throws {
  let env = ProcessInfo.processInfo.environment
  let helper = try #require(env["SAURUS_AGY_SETUP"])
  let home = URL(fileURLWithPath: try #require(env["SAURUS_AGY_HOME"]))
  let hook = home.appendingPathComponent(".gemini/config/hooks.json")
  let guide = home.appendingPathComponent(".agents/skills/saurus/SKILL.md")
  let before = try Data(contentsOf: hook)
  let setup = AgentSetup(executable: URL(fileURLWithPath: helper))
  func waitForSetup() async throws {
    for _ in 0..<160 {
      if !setup.busy { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(domain: "Agent setup timed out", code: 1)
  }
  func agent() throws -> AgentSkill {
    try #require(setup.agents.first { $0.id == "agy" }, "\(setup.notice)")
  }
  // This test executable is a wrapper bound to a disposable home.
  try #require(URL(fileURLWithPath: helper).deletingLastPathComponent().path == home.path)
  try #require(SetupMigration(home: home, path: "").agents.contains("agy"))
  await setup.refresh()
  let previous = try agent()
  #expect(previous.name == "Antigravity CLI" && previous.detected && !previous.installed)
  setup.preview(true, ids: ["agy"], naming: true)
  try await waitForSetup()
  let preview = try #require(setup.pending, "\(setup.notice)")
  #expect(!preview.removing && preview.summary.contains("Antigravity CLI"))
  #expect(preview.summary.contains("hooks.json") && !preview.summary.contains("conversation ID"))
  #expect(try Data(contentsOf: hook) == before)
  #expect(!FileManager.default.fileExists(atPath: guide.path))
  setup.apply(preview)
  try await waitForSetup()
  let current = try agent()
  #expect(current.complete && current.names && current.summary == "Skill and hooks installed")
  #expect(FileManager.default.fileExists(atPath: guide.path))
  setup.preview(false, ids: ["agy"], naming: true)
  try await waitForSetup()
  let removal = try #require(setup.pending, "\(setup.notice)")
  #expect(removal.removing && removal.summary.contains("share this skill"))
  setup.apply(removal)
  try await waitForSetup()
  let removed = try agent()
  #expect(!removed.installed)
  #expect(!FileManager.default.fileExists(atPath: guide.path))
  let document = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: hook)) as? NSDictionary)
  #expect(document == (try JSONSerialization.jsonObject(with: before) as? NSDictionary))
}
