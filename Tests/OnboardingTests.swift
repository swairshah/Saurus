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
