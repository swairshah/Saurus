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

enum ThemeLookup {
  static func identifier(_ name: String) -> String {
    name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
      .lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
  }

  // Direct setting assignments accept a name or ID. The Change Theme action
  // also accepts fragments. Preserve the catalog order for equally good hits.
  static func resolve(
    _ text: String, among names: [String], fuzzy: Bool,
    preferred: (String) -> Bool = { _ in true }
  ) -> String? {
    if names.contains(text) { return text }
    let query = identifier(text)
    guard !query.isEmpty else { return nil }
    let needle = query.filter { $0 != "-" }
    var best: (name: String, rank: (Int, Int, Int))?
    for name in names {
      let id = identifier(name)
      if id == query { return name }
      guard fuzzy else { continue }
      let flat = id.filter { $0 != "-" }
      let score: Int
      if flat == needle { score = 0 }
      else if flat.hasPrefix(needle) { score = 1 }
      else if flat.contains(needle) { score = 2 }
      else {
        guard needle.count >= 3 else { continue }
        var rest = needle[...]
        for letter in flat where rest.first == letter { rest.removeFirst() }
        guard rest.isEmpty else { continue }
        score = 3
      }
      let rank = (score, preferred(name) ? 0 : 1, flat.count)
      if let best, best.rank <= rank { continue }
      best = (name, rank)
    }
    return best?.name
  }
}

extension Workspace {
  var theme: String {
    get { dark ? nightTheme : dayTheme }
    set { if dark { nightTheme = newValue } else { dayTheme = newValue } }
  }
  var themeNames: [String] {
    var seen = Set<String>()
    return
      (customThemes.keys.sorted() + TerminalSchemes.all.map(\.name)
      + GhosttyThemeCatalog.search("").map(\.name)).filter { seen.insert($0).inserted }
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
      saveTheme(definition, data: data, dark: definition.isDark)
    } catch {
      let alert = NSAlert(error: error)
      alert.runModal()
    }
  }
  func colors(_ name: String) -> GhosttyThemeDefinition {
    let wide = enabled("terminal.colors.display_p3")
    return customThemes[name] ?? TerminalSchemes.byName[name]?.definition(wide)
      ?? GhosttyThemeCatalog.theme(named: name)
      ?? TerminalSchemes.byName[dark ? TerminalSchemes.defaultDark : TerminalSchemes.defaultLight]!.definition(wide)
  }
  func definition(dark: Bool) -> GhosttyThemeDefinition {
    let name = dark ? nightTheme : dayTheme
    let item = colors(name)
    let extended = enabled("themes." + (dark ? "dark" : "light") + ".extended_palette")
    // Ghostty renders the theme after configuration. Leave explicit cell
    // color roles in the configuration so they can follow the selected text.
    return GhosttyThemeDefinition(
      name: item.name, background: item.background, foreground: item.foreground,
      cursorColor: item.cursorColor, cursorText: item.cursorText,
      selectionBackground: option("terminal.selection.background") == "theme"
        ? item.selectionBackground : nil,
      selectionForeground: option("terminal.selection.foreground") == "theme"
        ? item.selectionForeground : nil,
      palette: extended ? item.palette : item.palette.filter { $0.key < 16 })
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
  func chooseTheme(dark: Bool, requested: String, fuzzy: Bool = false) {
    let selected = dark ? nightTheme : dayTheme
    func apply(_ name: String) {
      guard themeNames.contains(name) else {
        show("Unknown theme \(name)")
        return
      }
      if dark { nightTheme = name } else { dayTheme = name }
      commitAppearance()
    }
    if !requested.isEmpty {
      if let scheme = TerminalSchemes.byIdentifier[requested], customThemes[requested] == nil {
        apply(scheme.name)
      } else if let match = ThemeLookup.resolve(
        requested, among: themeNames, fuzzy: fuzzy, preferred: { self.colors($0).isDark == dark })
      {
        apply(match)
      } else {
        show("Unknown theme \(requested)")
      }
      return
    }
    palette = Palette(
      title: dark ? "Dark Theme" : "Light Theme",
      choices: themeNames.filter { colors($0).isDark == dark || $0 == selected }.map { name in
        Choice(
          id: name, title: name, icon: selected == name ? "checkmark" : "swatchpalette",
          keywords: ThemeLookup.identifier(name), run: { apply(name) })
      })
  }
}
