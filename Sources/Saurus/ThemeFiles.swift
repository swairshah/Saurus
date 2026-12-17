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

  // Rank fragments independently of the window's current appearance.
  // Prefer word starts, then substrings, then ordered abbreviations.
  static func resolve(
    _ text: String, among names: [String], fuzzy: Bool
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
      var span = 0
      if flat == needle { score = 0 }
      else if flat.hasPrefix(needle) { score = 1 }
      else if id.contains("-" + query) { score = 2 }
      else if flat.contains(needle) { score = 3 }
      else {
        guard needle.count >= 2 else { continue }
        var rest = needle[...]
        var first: Int?
        for (index, letter) in flat.enumerated() where rest.first == letter {
          if first == nil { first = index }
          rest.removeFirst()
          if rest.isEmpty {
            span = index - (first ?? 0)
            break
          }
        }
        guard rest.isEmpty else { continue }
        score = first == 0 ? 4 : 5
      }
      let rank = (score, span, flat.count)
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
  var terminalThemeArguments: Object {
    let t = definition(dark: dark)
    return [
      "background": t.background, "foreground": t.foreground,
      "cursor": t.cursorColor ?? t.foreground,
      "palette": t.palette.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" },
      "scheme": dark ? "dark" : "light",
    ]
  }
  func sendTheme(_ h: Host, to keys: Set<String>) {
    if keys.isEmpty { return }
    let args = terminalThemeArguments
    for id in keys { h.terminal("set_theme", args, block: id) }
  }

  // A setting only edits its own mode. Change Theme searches both modes,
  // then activates the selected theme without replacing the opposite one.
  func resolveTheme(_ requested: String, dark target: Bool?) -> String? {
    let builtIns = TerminalSchemes.all.map(\.name)
    let names = customThemes.keys.sorted() + builtIns
    func accepts(_ name: String) -> Bool {
      guard let target else { return true }
      return (TerminalSchemes.byName[name]?.dark ?? colors(name).isDark) == target
    }
    if customThemes[requested] != nil { return accepts(requested) ? requested : nil }
    // Match globally first. For example, "merino" resolves to Merino Dark
    // even when the requested setting only accepts a light theme.
    let standard = requested.allSatisfy {
      $0.isLetter || $0.isNumber || $0.isWhitespace || $0 == "-"
    }
    if standard, let exact = ThemeLookup.resolve(requested, among: names, fuzzy: false) {
      return accepts(exact) ? exact : nil
    }
    // Additional Ghostty presets remain available by their full names.
    if GhosttyThemeCatalog.theme(named: requested) != nil {
      return accepts(requested) ? requested : nil
    }
    guard standard else { return nil }
    if let match = ThemeLookup.resolve(requested, among: names, fuzzy: true) {
      return accepts(match) ? match : nil
    }
    let extra = GhosttyThemeCatalog.search("").map(\.name)
    guard let name = ThemeLookup.resolve(requested, among: extra, fuzzy: false), accepts(name)
    else { return nil }
    return name
  }

  private func selectTheme(_ name: String, dark target: Bool?) {
    let useDark = target ?? colors(name).isDark
    if useDark { nightTheme = name } else { dayTheme = name }
    if target == nil && useDark != dark {
      // Publish the new mode and palette together so other windows and
      // remote PTYs never see the old theme for the newly active mode.
      let mode = useDark ? AppearanceMode.dark : .light
      prefs[AppearanceMode.key] = mode.rawValue
      UserDefaults.standard.set(prefs, forKey: "preferences")
      dark = useDark
      window?.appearance = mode.windowAppearance
      SettingsPanel.window?.appearance = mode.windowAppearance
    }
    commitAppearance()
  }

  @discardableResult
  func chooseTheme(dark target: Bool?, requested: String) -> Bool {
    if !requested.isEmpty {
      guard let match = resolveTheme(requested, dark: target) else { return false }
      selectTheme(match, dark: target)
      return true
    }
    let selected = (target ?? dark) ? nightTheme : dayTheme
    let title = target.map { $0 ? "Dark Theme" : "Light Theme" } ?? "Change Theme"
    palette = Palette(
      title: title,
      choices: themeNames.compactMap { name in
        let isDark = colors(name).isDark
        if let target, isDark != target { return nil }
        return Choice(
          id: name, title: name, detail: target == nil ? (isDark ? "Dark" : "Light") : "",
          icon: selected == name ? "checkmark" : "swatchpalette",
          keywords: ThemeLookup.identifier(name),
          run: { [weak self] in self?.selectTheme(name, dark: target) })
      })
    return true
  }

  func performThemeAction(_ action: String, _ args: Object) -> Bool? {
    switch action {
    case "client.theme.change":
      return chooseTheme(dark: nil, requested: args.text("name").nonempty ?? args.text("value"))
    case "client.setting.themes.light.palette", "client.setting.themes.dark.palette":
      return chooseTheme(dark: action.contains(".dark."), requested: args.text("value"))
    default:
      return nil
    }
  }
}
