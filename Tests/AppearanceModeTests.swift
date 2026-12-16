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

@Test @MainActor func changeThemeAcrossAppearances() throws {
  _ = NSApplication.shared
  let defaults = UserDefaults.standard
  let saved = ["dayTheme", "nightTheme", "preferences"].map { ($0, defaults.object(forKey: $0)) }
  defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
  let ws = Workspace()
  ws.prefs = [:]
  ws.dark = false
  ws.dayTheme = "Coastal Linen"
  ws.nightTheme = "Charcoal Atelier"
  let light = "client.setting.themes.light.palette"
  let dark = "client.setting.themes.dark.palette"
  ws.perform(dark, ["value": "ink-meridian"], fromAPI: true)
  #expect(ws.nightTheme == "Ink Meridian")
  #expect(ws.appearanceMode == .system && !ws.dark && ws.theme == "Coastal Linen")
  ws.perform("client.theme.change", ["name": "btrcrm"], fromAPI: true)
  #expect(ws.appearanceMode == .system && ws.theme == "Buttercream Diner")
  ws.perform("client.theme.change", ["name": "abyssal-trench"], fromAPI: true)
  #expect(ws.appearanceMode == .dark && ws.dark && ws.theme == "Abyssal Trench")
  #expect(ws.dayTheme == "Buttercream Diner")
  #expect(ws.performThemeAction(light, ["value": "merino-dark"]) == false)
  #expect(ws.performThemeAction(dark, ["value": "Coastal Linen"]) == false)
  #expect(ws.performThemeAction("client.theme.change", ["name": "zzz"]) == false)
  #expect(ws.dayTheme == "Buttercream Diner" && ws.nightTheme == "Abyssal Trench")
  ws.perform(light, ["value": "coast"], fromAPI: true)
  #expect(ws.dark && ws.dayTheme == "Coastal Linen")
  ws.perform("client.theme.change")
  let picker = try #require(ws.palette)
  #expect(picker.choices.contains { $0.title == "Ink Meridian" })
  let choice = try #require(picker.choices.first { $0.title == "Alpine Milk" })
  choice.run()
  ws.palette = nil
  #expect(ws.appearanceMode == .light && !ws.dark && ws.theme == "Alpine Milk")
  #expect(ws.nightTheme == "Abyssal Trench")
  let restored = Workspace()
  #expect(restored.appearanceMode == .light && restored.dayTheme == "Alpine Milk")
  #expect(restored.nightTheme == "Abyssal Trench")
}
