import AppKit
import Testing

@testable import Saurus

// The renderer's default background is transparent, so Ghostty compares
// text with black. A light theme must not leave that check on: it turned
// dark default text white after a switch from dark to light.
@Test @MainActor func lightThemesKeepReadableTextWithMinimumContrast() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = ["terminal.colors.contrast": "3"]
  ws.dayTheme = "Coastal Linen"
  ws.nightTheme = "Abyssal Trench"

  ws.dark = true
  ws.updateAppearance()
  var config = ws.controller.renderedConfig
  #expect(config.contains("minimum-contrast = 3"))
  #expect(config.contains("foreground = B8CDD9"))

  ws.dark = false
  ws.updateAppearance()
  config = ws.controller.renderedConfig
  #expect(config.contains("minimum-contrast = 1"))
  #expect(config.contains("foreground = 3D4652"))
  // Programs still read the theme's own colors from the server.
  #expect(ws.terminalThemeArguments["foreground"] as? String == "3D4652")
}

@Test func rendererContrastFollowsTheBackground() {
  #expect(ThemeContrast.rendererMinimum(3, background: "FAF6EE") == 1)
  #expect(ThemeContrast.rendererMinimum(3, background: "#ffffff") == 1)
  #expect(ThemeContrast.rendererMinimum(3, background: "06101A") == 3)
  #expect(ThemeContrast.rendererMinimum(3, background: "000000") == 3)
  // An unreadable color leaves the setting as the user chose it.
  #expect(ThemeContrast.rendererMinimum(3, background: "nope") == 3)
}
