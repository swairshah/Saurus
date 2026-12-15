import GhosttyTerminal
import GhosttyTheme
import SwiftUI

enum ThemeFile {
  enum Problem: LocalizedError {
    case invalid
    var errorDescription: String? {
      "Choose a Ghostty theme or an iTerm color file with foreground and background colors."
    }
  }
  static func rgb(_ value: String) -> String? {
    var s = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.first == "#" { s.removeFirst() }
    guard s.count == 6, s.allSatisfy(\.isHexDigit), UInt32(s, radix: 16) != nil else { return nil }
    return s.uppercased()
  }
  static func parse(_ data: Data, name: String) throws -> GhosttyThemeDefinition {
    guard !name.isEmpty, data.count <= 1_048_576 else { throw Problem.invalid }
    var colors = [String: String]()
    var palette = [Int: String]()
    if let obj = try? PropertyListSerialization.propertyList(from: data, format: nil)
      as? [String: Any]
    {
      func read(_ key: String) -> String? {
        guard let spec = obj[key] as? [String: Any] else { return nil }
        var value = ""
        for channel in ["Red", "Green", "Blue"] {
          guard let c = spec[channel + " Component"] as? Double, c.isFinite else { return nil }
          value += String(format: "%02X", Int((min(1, max(0, c)) * 255).rounded()))
        }
        return value
      }
      let names = [
        "background": "Background Color", "foreground": "Foreground Color",
        "cursor-color": "Cursor Color", "cursor-text": "Cursor Text Color",
        "selection-foreground": "Selected Text Color", "selection-background": "Selection Color",
      ]
      for (dest, src) in names { colors[dest] = read(src) }
      for i in 0..<256 { palette[i] = read("Ansi \(i) Color") }
    } else if let text = String(data: data, encoding: .utf8) {
      for line in text.split(whereSeparator: \.isNewline) {
        let pair = line.split(separator: "=", maxSplits: 1).map {
          $0.trimmingCharacters(in: .whitespaces)
        }
        guard pair.count == 2 else { continue }
        if pair[0] == "palette" {
          let parts = pair[1].split(separator: "=", maxSplits: 1)
          if parts.count == 2, let n = Int(parts[0].trimmingCharacters(in: .whitespaces)),
            (0...255).contains(n)
          {
            palette[n] = rgb(String(parts[1]))
          }
        } else {
          colors[pair[0]] = rgb(pair[1])
        }
      }
    }
    guard let bg = colors["background"], let fg = colors["foreground"] else {
      throw Problem.invalid
    }
    return GhosttyThemeDefinition(
      name: name, background: bg, foreground: fg, cursorColor: colors["cursor-color"],
      cursorText: colors["cursor-text"], selectionBackground: colors["selection-background"],
      selectionForeground: colors["selection-foreground"], palette: palette)
  }
  static func load() -> [String: GhosttyThemeDefinition] {
    var result = [String: GhosttyThemeDefinition]()
    for (name, value) in UserDefaults.standard.dictionary(forKey: "customThemes") ?? [:] {
      if let bytes = value as? Data { result[name] = try? parse(bytes, name: name) }
    }
    return result
  }
}

extension Workspace {
  var theme: String {
    get { dark ? nightTheme : dayTheme }
    set { if dark { nightTheme = newValue } else { dayTheme = newValue } }
  }
  var themeNames: [String] {
    ["Charcoal Atelier", "Coastal Linen"] + customThemes.keys.sorted()
      + GhosttyThemeCatalog.search("").map(\.name)
  }
  func importTheme(path: String = "") {
    let url: URL
    if !path.isEmpty {
      url = URL(fileURLWithPath: path)
    } else {
      let picker = NSOpenPanel()
      picker.prompt = "Import"
      picker.title = "Import Ghostty or iTerm Theme"
      guard picker.runModal() == .OK, let chosen = picker.url else { return }
      url = chosen
    }
    do {
      let input = try FileHandle(forReadingFrom: url)
      defer { try? input.close() }
      guard let data = try input.read(upToCount: 1_048_577) else { throw ThemeFile.Problem.invalid }
      let base = url.deletingPathExtension().lastPathComponent
      var name = base
      var i = 1
      while themeNames.contains(name) {
        i += 1
        name = "\(base) \(i)"
      }
      let definition = try ThemeFile.parse(data, name: name)
      var stored = UserDefaults.standard.dictionary(forKey: "customThemes") ?? [:]
      stored[name] = data
      UserDefaults.standard.set(stored, forKey: "customThemes")
      customThemes[name] = definition
      theme = name
      updateAppearance()
    } catch {
      let alert = NSAlert(error: error)
      alert.runModal()
    }
  }
  func colors(_ name: String) -> GhosttyThemeDefinition {
    if let item = customThemes[name] ?? GhosttyThemeCatalog.theme(named: name) { return item }
    let linen = name == "Coastal Linen"
    let values =
      linen
      ? [
        "332F2A", "AC3736", "4D732E", "A16F23", "345CA1", "84549C", "276B73", "D6CDC0", "867E75",
        "C94943", "608D39", "B98732", "4D77BC", "9867AC", "408086", "F9F6F0",
      ]
      : [
        "252525", "D98079", "9AAE87", "DCBA84", "89A9C1", "BCA0BD", "87B6B3", "C8C5BE", "74716D",
        "EA9990", "B4C49F", "EACEA7", "A2C1DB", "D2B7D4", "A1CFCC", "F5F3ED",
      ]
    return GhosttyThemeDefinition(
      name: name, background: linen ? "F9F6F0" : "161616", foreground: linen ? "332F2A" : "D4D1CB",
      cursorColor: linen ? "44382D" : "D8D5D0", selectionBackground: linen ? "D7DFE9" : "424242",
      palette: Dictionary(uniqueKeysWithValues: values.enumerated().map { ($0.offset, $0.element) })
    )
  }
  func definition(dark: Bool) -> GhosttyThemeDefinition {
    let item = colors(dark ? nightTheme : dayTheme)
    if enabled("themes." + (dark ? "dark" : "light") + ".extended_palette") { return item }
    return GhosttyThemeDefinition(
      name: item.name, background: item.background, foreground: item.foreground,
      cursorColor: item.cursorColor, cursorText: item.cursorText,
      selectionBackground: item.selectionBackground, selectionForeground: item.selectionForeground,
      palette: item.palette.filter { $0.key < 16 })
  }
  func sendTheme(_ h: Host, to keys: Set<String>) {
    if keys.isEmpty { return }
    let t = definition(dark: dark)
    let palette = t.palette.map { "\($0.key)=\($0.value)" }
    for id in keys {
      h.terminal(
        "set_theme",
        [
          "background": t.background, "foreground": t.foreground,
          "cursor": t.cursorColor ?? t.foreground, "palette": palette,
          "scheme": dark ? "dark" : "light",
        ], block: id)
    }
  }
  func chooseTheme(dark: Bool, requested: String) {
    let selected = dark ? nightTheme : dayTheme
    func apply(_ name: String) {
      guard themeNames.contains(name) else {
        show("Unknown theme \(name)")
        return
      }
      if dark { nightTheme = name } else { dayTheme = name }
      updateAppearance()
    }
    if !requested.isEmpty {
      apply(requested)
      return
    }
    palette = Palette(
      title: dark ? "Dark Theme" : "Light Theme",
      choices: themeNames.map { name in
        Choice(
          id: name, title: name, icon: selected == name ? "checkmark" : "swatchpalette",
          run: { apply(name) })
      })
  }
}
