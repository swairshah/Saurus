import SwiftUI
import Testing

@testable import Saurus

@Test func setupNavigationAndMigration() throws {
  #expect(SetupPage.pages(false) == [.welcome, .theme, .system, .devices, .finish])
  #expect(SetupPage.pages(true) == [.welcome, .theme, .system, .migrate, .devices, .finish])
  #expect(SetupPage.current("appearance") == .theme)
  #expect(SetupPage.current("unknown") == .welcome)
  for key in ["right", "down", "space", "enter"] { #expect(SetupPage.direction(key) == 1) }
  for key in ["left", "up", "shift+space"] { #expect(SetupPage.direction(key) == -1) }
  #expect(SetupPage.direction("cmd+left") == nil)
  let fm = FileManager.default
  let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: dir) }
  #expect(!SetupMigration(home: dir, path: "").available)
  let agent = dir.appendingPathComponent(".opencode/bin/opencode")
  try fm.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data().write(to: agent)
  try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agent.path)
  let config = dir.appendingPathComponent(".tmux.conf")
  try Data("secret-marker".utf8).write(to: config)
  let detected = SetupMigration(home: dir, path: "")
  #expect(detected.available && detected.files == [".tmux.conf"])
  #expect(detected.agents.contains("opencode"))
  #expect(!detected.instructions.contains("secret-marker"))
}

@Test @MainActor func setupThemeRender() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = [:]
  ws.horizontal = false
  ws.dark = true
  ws.dayTheme = "Coastal Linen"
  ws.nightTheme = "Charcoal Atelier"
  let view = Welcome(
    ws: ws,
    block: Block([
      "creator_name": "com.superlogical.onboarding", "block_id": "block:setup", "step": "theme",
    ])
  ).frame(width: 720, height: 530).environment(\.colorScheme, .dark)
  let host = NSHostingView(rootView: view)
  host.appearance = NSAppearance(named: .darkAqua)
  host.frame = CGRect(x: 0, y: 0, width: 720, height: 530)
  host.layoutSubtreeIfNeeded()
  #expect(host.fittingSize == CGSize(width: 720, height: 530))
  let pixels = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
  host.cacheDisplay(in: host.bounds, to: pixels)
  var light = 0
  for y in stride(from: 130, to: 400, by: 4) {
    for x in stride(from: 110, to: 360, by: 4) {
      if let pixel = pixels.colorAt(x: x * pixels.pixelsWide / 720, y: y * pixels.pixelsHigh / 530)?
        .usingColorSpace(.sRGB), pixel.redComponent > 0.8
      {
        light += 1
      }
    }
  }
  #expect(light > 450)
  if let path = ProcessInfo.processInfo.environment["SAURUS_SETUP_RENDER"] {
    try #require(pixels.representation(using: .png, properties: [:])).write(
      to: URL(fileURLWithPath: path))
  }
}

@MainActor @Test func setupStartsOnceAcrossWindowsAndSkipsExistingProfiles() throws {
  let suite = "saurus-setup-" + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let preferences = HostPreferences(defaults)
  #expect(preferences.beginFirstWorkspace())
  #expect(!HostPreferences(defaults).beginFirstWorkspace())
  defaults.removePersistentDomain(forName: suite)
  preferences.rememberWindow(WindowTarget(id: UUID(), host: "remote", tab: "tab", session: "session"))
  #expect(!preferences.beginFirstWorkspace())
  #expect(preferences.lastWindow?.host == "remote")
}

@MainActor @Test func setupSelectionWaitsForItsOwnSessionAndYieldsToNavigation() throws {
  let ws = Workspace()
  let host = ws.local
  host.connected = true
  host.bridge = Bridge("")
  defer { host.detach("Done") }
  func guide(_ id: String) -> Session {
    let pane: Object = [
      "creator_name": "com.superlogical.onboarding", "block_id": id, "session_id": id,
    ]
    let tab: Object = ["window_id": id, "focused_block_id": id, "layers": [["blocks": [pane]]]]
    return Session(["session_id": id, "label": "Onboarding", "windows": [tab]])
  }
  host.sessions = [guide("prior")]
  host.active = "prior"
  ws.createGuide()
  ws.welcome()
  #expect(ws.tab == nil && host.routes.count == 1)
  let reply = try #require(host.routes.keys.first)
  ws.receive(["type": "response", "id": reply, "payload": ["session_id": "new"]], host)
  #expect(ws.tab == nil)
  let before = host.sessions
  host.sessions.append(guide("new"))
  host.reconcileSelection(previous: before, defaultSession: "prior", quick: false)
  ws.refresh()
  #expect(ws.block?.id == "new" && host.watchedGuides == ["new": "new"])
  #expect(host.surfaces.isEmpty)
  let requests = host.routes.count
  ws.refresh()
  #expect(host.routes.count == requests)
  host.routes.removeAll()
  ws.createGuide()
  let pending = try #require(host.routes.keys.first)
  ws.select(host, try #require(before.first?.tab))
  ws.receive(["type": "response", "id": pending, "payload": ["session_id": "new"]], host)
  #expect(ws.block?.id == "prior" && host.watchedGuides == ["prior": "prior"])
  host.routes.removeAll()
  ws.createGuide()
  let failed = try #require(host.routes.keys.first)
  ws.receive(["type": "response", "id": failed, "error": ["message": "Server full"]], host)
  #expect(ws.block?.id == "prior" && !host.openingGuide && ws.notice == "Server full")
}
