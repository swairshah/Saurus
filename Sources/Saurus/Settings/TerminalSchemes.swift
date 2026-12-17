import GhosttyTheme
import SwiftUI

// Each record holds the six terminal roles (background, foreground, cursor,
// cursor text, selection background and text), then ANSI indices 0...255.
// Components are 8-bit values in the selected renderer color space. The two
// extended palettes are independent. Matrix-converting one to the other
// changes the colors reported to terminal programs through OSC 4.
struct TerminalSchemes {
  let name: String
  let dark: Bool
  let accent: String
  let button, raised, sidebar, stroke: String
  let tab: String?
  private let standard: GhosttyThemeDefinition
  private let wide: GhosttyThemeDefinition

  private struct Record: Decodable {
    let name, colors, p3, accent, button, raised, sidebar, stroke: String
    let tab: String?
    let dark: Bool
    func decode(_ source: String) -> GhosttyThemeDefinition {
      let bytes = Array(source.utf8)
      precondition(bytes.count == 262 * 6)
      func hex(_ i: Int) -> String {
        String(decoding: bytes[6 * i..<6 * (i + 1)], as: UTF8.self)
      }
      return GhosttyThemeDefinition(
        name: name, background: hex(0), foreground: hex(1),
        cursorColor: hex(2), cursorText: hex(3), selectionBackground: hex(4),
        selectionForeground: hex(5),
        palette: Dictionary(uniqueKeysWithValues: (0..<256).map { ($0, hex($0 + 6)) }))
    }
  }
  static let defaultLight = "Merino Light"
  static let defaultDark = "Merino Dark"
  static let all: [TerminalSchemes] = {
    guard let url = Bundle.module.url(forResource: "ColorSchemes", withExtension: "json"),
      let bytes = try? Data(contentsOf: url),
      let records = try? JSONDecoder().decode([Record].self, from: bytes)
    else { preconditionFailure("Missing terminal color schemes") }
    return records.map {
      TerminalSchemes(
        name: $0.name, dark: $0.dark, accent: $0.accent, button: $0.button, raised: $0.raised,
        sidebar: $0.sidebar, stroke: $0.stroke, tab: $0.tab,
        standard: $0.decode($0.colors), wide: $0.decode($0.p3))
    }
  }()
  static let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
  var identifier: String { ThemeLookup.identifier(name) }
  static let byIdentifier = Dictionary(uniqueKeysWithValues: all.map { ($0.identifier, $0) })
  func definition(_ p3: Bool) -> GhosttyThemeDefinition { p3 ? wide : standard }
}

extension Color {
  init(terminalHex: String, wide: Bool = false) {
    let value =
      Int(terminalHex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    self.init(terminalRGB: value, wide: wide)
  }
  init(terminalRGB value: Int, wide: Bool) {
    self.init(
      wide ? .displayP3 : .sRGB, red: Double((value >> 16) & 255) / 255,
      green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
  }
}

extension Workspace {
  var wideGamut: Bool { enabled("terminal.colors.display_p3") }
  var boldUsesBrightColors: Bool {
    let setting = option("terminal.colors.bold_bright")
    return setting == "always" || setting == (dark ? "dark_themes" : "light_themes")
  }
  var tinted: Bool { enabled("interface.appearance.tint") }
  var background: Color { Color(terminalHex: colors(theme).background, wide: wideGamut) }
  var chrome: Color {
    if tinted { return background }
    return Color(white: dark ? 0.071 : 0.935)
  }
  // AppKit chrome stays in the display color space independently of the
  // terminal's sRGB / P3 switch. Use a solid surface for the active tab.
  var tabStrip: Color {
    if tinted, let scheme = TerminalSchemes.byName[theme] {
      return Color(terminalHex: scheme.sidebar, wide: true)
    }
    return chrome.mix(with: ink, by: dark ? 0.02 : 0.04)
  }
  var selectedTab: Color {
    if tinted, let fill = TerminalSchemes.byName[theme]?.tab {
      return Color(terminalHex: fill, wide: true)
    }
    return raisedSurface
  }
  var raisedSurface: Color {
    if tinted, let scheme = TerminalSchemes.byName[theme] {
      return Color(terminalHex: scheme.raised, wide: true)
    }
    return chrome.mix(with: .white, by: dark ? 0.09 : 0.43)
  }
  var tabStroke: Color {
    if tinted, let scheme = TerminalSchemes.byName[theme] {
      return Color(terminalHex: scheme.stroke, wide: true)
    }
    return ink.opacity(0.20)
  }
  var settingsBackground: Color {
    guard tinted else { return Color(white: dark ? 0.07 : 0.97) }
    return chrome.mix(with: ink, by: 0.035)
  }
  var ink: Color {
    if tinted { return Color(terminalHex: colors(theme).foreground, wide: wideGamut) }
    return Color(white: dark ? 0.855 : 0.15)
  }
  var themeAccent: Color {
    if !tinted { return Color(nsColor: .controlAccentColor) }
    if let scheme = TerminalSchemes.byName[theme] { return Color(terminalHex: scheme.accent) }
    let item = colors(theme)
    return Color(
      terminalHex: item.cursorColor ?? item.palette[4] ?? item.foreground, wide: wideGamut)
  }

  func commitAppearance() {
    updateAppearance()
    for other in AppPresence.shared.relatedWindows(self) where other !== self {
      other.copyAppearance(from: self)
    }
  }
  func copyAppearance(from source: Workspace) {
    let modeChanged = appearanceMode != source.appearanceMode
    guard
      modeChanged || dark != source.dark || dayTheme != source.dayTheme
        || nightTheme != source.nightTheme || font != source.font
        || size != source.size || style != source.style || customThemes != source.customThemes
    else { return }
    if modeChanged {
      prefs[AppearanceMode.key] = source.prefs[AppearanceMode.key]
      window?.appearance = source.appearanceMode.windowAppearance
    }
    dark = source.dark
    dayTheme = source.dayTheme
    nightTheme = source.nightTheme
    if font != source.font {
      prefs["terminal.typography.style"] = source.prefs["terminal.typography.style"]
      font = source.font
    }
    size = source.size
    style = source.style
    customThemes = source.customThemes
    updateAppearance()
  }

  func saveTheme(
    _ item: GhosttyThemeDefinition, data: Data, dark: Bool, replacing old: String? = nil
  ) {
    var stored = UserDefaults.standard.dictionary(forKey: "customThemes") ?? [:]
    if let old, old != item.name {
      stored.removeValue(forKey: old)
      customThemes.removeValue(forKey: old)
      if nightTheme == old { nightTheme = item.name }
      if dayTheme == old { dayTheme = item.name }
    }
    stored[item.name] = data
    UserDefaults.standard.set(stored, forKey: "customThemes")
    customThemes[item.name] = item
    if dark { nightTheme = item.name } else { dayTheme = item.name }
    commitAppearance()
  }
  func removeTheme(_ name: String) {
    guard customThemes.removeValue(forKey: name) != nil else { return }
    var stored = UserDefaults.standard.dictionary(forKey: "customThemes") ?? [:]
    stored.removeValue(forKey: name)
    UserDefaults.standard.set(stored, forKey: "customThemes")
    if nightTheme == name { nightTheme = TerminalSchemes.defaultDark }
    if dayTheme == name { dayTheme = TerminalSchemes.defaultLight }
    commitAppearance()
  }
}
