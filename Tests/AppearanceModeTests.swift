import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func appearanceModeChoices() throws {
  _ = NSApplication.shared
  let preference = try #require(preferences.first { $0.id == AppearanceMode.key })
  #expect(preference.initial == "auto")
  #expect(preference.options.map(preference.choiceTitle) == ["System", "Light", "Dark"])
  #expect(AppearanceMode.system.windowAppearance == nil)
  for dark in [true, false] {
    let system = NSAppearance(named: dark ? .accessibilityHighContrastDarkAqua : .aqua)
    #expect(AppearanceMode.system.isDark(in: system) == dark)
    #expect(AppearanceMode.dark.isDark(in: system))
    #expect(!AppearanceMode.light.isDark(in: system))
  }
  let original = Workspace()
  let other = Workspace()
  other.copyAppearance(from: original)
  other.dark = !original.dark
  other.copyAppearance(from: original)
  #expect(original.dark == other.dark)
  #expect(original.theme == other.theme)
}

// Isolate the process-wide AppKit override from other tests. No change to macOS preferences.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_APPEARANCE_LAB"] == "1"))
@MainActor func systemAppearanceWindow() async throws {
  let app = NSApplication.shared
  let saved = app.appearance
  let prefs = UserDefaults.standard.object(forKey: "preferences")
  defer {
    app.appearance = saved
    UserDefaults.standard.set(prefs, forKey: "preferences")
  }
  app.appearance = NSAppearance(named: .aqua)
  let ws = Workspace()
  let preference = try #require(preferences.first { $0.id == AppearanceMode.key })
  ws.prefs = [:]
  ws.dayTheme = "Coastal Linen"
  ws.nightTheme = "Abyssal Trench"
  ws.updateAppearance()
  let surface = Surface("appearance", bridge: Bridge(""), controller: ws.controller)
  ws.local.surfaces["appearance"] = surface
  ws.local.connected = true
  surface.preferences(ws)
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 680, height: 300),
    styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = NSHostingView(
    rootView: TerminalSurfaceView(context: surface.state)
      .frame(width: 680, height: 300).background(WindowRef(ws: ws)))
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  func wait(_ dark: Bool) async throws {
    let color =
      dark
      ? TerminalColor(red: 6, green: 16, blue: 26)
      : TerminalColor(red: 250, green: 246, blue: 238)
    for _ in 0..<150 {
      if ws.window === window && ws.dark == dark && surface.state.backgroundColor == color
        && surface.state.attachedPlatformView != nil && surface.state.surfaceSize != nil
      {
        return
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "Expected dark \(dark), got \(ws.dark) with \(ws.theme)", code: 1)
  }
  try await wait(false)
  let view = try #require(surface.state.attachedPlatformView)
  surface.session.receive("retained across appearance changes")
  app.appearance = NSAppearance(named: .darkAqua)
  try await wait(true)
  ws.change(preference, ["value": "dark"])
  app.appearance = NSAppearance(named: .aqua)
  try await Task.sleep(for: .milliseconds(120))
  #expect(window.appearance?.name == .darkAqua)
  try await wait(true)
  ws.change(preference, ["value": "system"])
  #expect(window.appearance == nil)
  #expect(ws.option(AppearanceMode.key) == "auto")
  try await wait(false)
  ws.change(preference, ["value": "light"])
  app.appearance = NSAppearance(named: .darkAqua)
  try await Task.sleep(for: .milliseconds(120))
  #expect(window.appearance?.name == .aqua)
  try await wait(false)
  ws.change(preference, ["reset": true])
  try await wait(true)
  app.appearance = NSAppearance(named: .aqua)
  try await wait(false)
  #expect(surface.state.attachedPlatformView === view)
  #expect(
    surface.session.readViewportText()?.contains("retained across appearance changes") == true)
}
