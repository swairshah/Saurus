import GhosttyTheme
import SwiftUI

struct Preference: Identifiable {
  let id, title, initial: String
  var options: [String] = []
  var limits: ClosedRange<Int>?
  init(
    _ key: String, _ title: String, _ initial: String, _ options: [String] = [],
    _ limits: ClosedRange<Int>? = nil
  ) {
    self.id = key
    self.title = title
    self.initial = initial
    self.options = options
    self.limits = limits
  }
  var category: String {
    String(id.prefix(while: { $0 != "." })).replacingOccurrences(of: "_", with: " ").capitalized
  }
  var group: String {
    String(id.split(separator: ".")[1]).replacingOccurrences(of: "_", with: " ").capitalized
  }
  var toggle: Bool { ["true", "false"].contains(initial) }
  var action: String { "client.setting." + id }
}
let preferences = [
  Preference("themes.light.extended_palette", "Use extended light palette", "true"),
  Preference("themes.dark.extended_palette", "Use extended dark palette", "true"),
  Preference("interface.appearance.style", "Interface style", "classic", ["classic", "glass"]),
  Preference("interface.appearance.tint", "Tint with theme", "false"),
  Preference(
    "interface.animation.style", "Animation style", "natural", ["snappy", "natural", "off"]),
  Preference(
    "interface.active_panes.active_border_animation", "Animate highlight", "off",
    ["off", "fade", "move"]),
  Preference(
    "interface.toolbar.auto_hide_toolbar", "Toolbar behavior", "always_show",
    ["always_show", "on_hover", "hidden"]),
  Preference("interface.tab_behavior.fill", "Tabs fill available space", "false"),
  Preference(
    "interface.tab_closing.last_tab", "Closing last tab", "close_session",
    ["close_session", "keep_session"]),
  Preference(
    "interface.tabs.color", "Use color for tab icons", "always",
    ["always", "active_panes", "active_tabs", "never"]),
  Preference(
    "interface.tabs.shell_icon_theme", "Shell icon theme", "default",
    ["default", "theme", "theme_accent"]),
  Preference("interface.tabs.count", "Tab icon count", "1", [], 0...8),
  Preference("interface.window.window_width", "Preserve width when resizing sidebar", "true"),
  Preference(
    "interface.window.sidebar_swipe", "Sidebar swipe gesture", "off",
    ["off", "swipe", "option_swipe"]),
  Preference("terminal.typography.style", "Terminal font style", ""),
  Preference("terminal.advanced_fonts.fallback_fonts", "Fallback fonts (comma separated)", ""),
  Preference("terminal.advanced_fonts.thicken", "Thicken text", "false"),
  Preference(
    "terminal.advanced_fonts.bold_italic", "Render bold and italic", "both",
    ["both", "bold_only", "italic_only", "neither"]),
  Preference(
    "terminal.colors.bold_bright", "Bold text uses bright colors", "off",
    ["off", "always", "light_themes", "dark_themes"]),
  Preference("terminal.colors.display_p3", "Use Display P3 color space", "false"),
  Preference(
    "terminal.selection.foreground", "Selection foreground", "theme",
    ["theme", "cell_foreground", "cell_background"]),
  Preference(
    "terminal.selection.background", "Selection background", "theme",
    ["theme", "cell_foreground", "cell_background"]),
  Preference("interface.appearance.scheme", "Appearance", "auto", ["auto", "light", "dark"]),
  Preference("interface.toolbar.layout", "Tab position", "left", ["left", "right", "above"]),
  Preference("interface.panes.density", "Pane spacing", "comfortable", ["comfortable", "compact"]),
  Preference(
    "interface.panes.headers", "Pane headers", "always_show", ["always_show", "on_hover", "hidden"]),
  Preference("interface.window.sidebar_text_size", "Sidebar text size", "13", [], 10...20),
  Preference("interface.pane_padding.horizontal", "Horizontal padding", "10", [], 0...60),
  Preference("interface.pane_padding.vertical", "Vertical padding", "9", [], 0...60),
  Preference("interface.active_panes.active_border", "Highlight active border", "false"),
  Preference(
    "interface.active_panes.active_border_color", "Highlight color", "accent",
    ["accent", "red", "blue", "green", "yellow", "cyan", "magenta", "text"]),
  Preference(
    "interface.active_panes.active_border_opacity", "Highlight opacity (%)", "65", [], 0...100),
  Preference("interface.inactive_panes.content_opacity", "Content opacity (%)", "86", [], 10...100),
  Preference(
    "interface.inactive_panes.surface_opacity", "Surface opacity (%)", "100", [], 10...100),
  Preference("interface.splits_focus.focus_follows_mouse", "Focus follows mouse", "false"),
  Preference("interface.splits_focus.autobalance", "Balance panes after splitting", "false"),
  Preference(
    "notifications.overview.position", "Notification position", "bottom_center",
    ["top_left", "top_center", "top_right", "bottom_left", "bottom_center", "bottom_right"]),
  Preference("notifications.activity.tab_activity", "Show activity in tabs", "true"),
  Preference("notifications.activity.idle_in_activity", "Include idle processes", "false"),
  Preference("notifications.activity.dock_badge", "Show Dock badge", "false"),
  Preference("notifications.activity.sounds", "Play sounds", "false"),
  Preference("notifications.activity.sound_volume", "Volume (%)", "50", [], 0...100),
  Preference("notifications.activity.system_notifications", "Show system notifications", "false"),
  Preference("notifications.macos.terminal_notifications", "Show terminal notifications", "false"),
  Preference("terminal.typography.line_height", "Extra line height", "0", [], -4...20),
  Preference("terminal.advanced_fonts.character_spacing", "Character spacing", "0", [], -3...10),
  Preference("terminal.advanced_fonts.ligatures", "Use ligatures", "true"),
  Preference("terminal.advanced_fonts.synthesize", "Synthesize missing styles", "true"),
  Preference("terminal.colors.contrast", "Minimum contrast", "1", [], 1...21),
  Preference(
    "terminal.keyboard.option", "Option key", "automatic",
    ["automatic", "composes_characters", "sends_alt", "left_sends_alt", "right_sends_alt"]),
  Preference("terminal.keyboard.sequence_hints", "Show key sequence hints", "true"),
  Preference("terminal.selection.copy_on_select", "Copy on select", "false"),
  Preference(
    "terminal.titles.prefer_generated", "Prefer program name over reported title", "false"),
  Preference("terminal.new_sessions.default_folder", "Default folder", "~"),
  Preference("terminal.shell.command", "Shell", ""),
  Preference("remote_hosts.ssh.custom_path", "SSH_AUTH_SOCK", ""),
]

extension Workspace {
  func option(_ key: String) -> String {
    prefs[key] ?? preferences.first { $0.id == key }?.initial ?? ""
  }
  func enabled(_ key: String) -> Bool { option(key) == "true" }
  func metric(_ key: String) -> Double { Double(option(key)) ?? 0 }
  var sidebarOnRight: Bool { option("interface.toolbar.layout") == "right" }
  var borderColor: Color {
    switch option("interface.active_panes.active_border_color") {
    case "blue": return .blue
    case "red": return .red
    case "green": return .green
    case "yellow": return .yellow
    case "cyan": return .cyan
    case "magenta": return .pink
    case "text": return ink
    default: return .accentColor
    }
  }
  var noticeAlignment: Alignment {
    switch option("notifications.overview.position") {
    case "top_left": return .topLeading
    case "top_center": return .top
    case "top_right": return .topTrailing
    case "bottom_left": return .bottomLeading
    case "bottom_right": return .bottomTrailing
    default: return .bottom
    }
  }
  func setPreference(_ item: Preference, _ value: String) {
    let key = item.id
    prefs[key] = value
    UserDefaults.standard.set(prefs, forKey: "preferences")
    if key == "interface.toolbar.layout" {
      horizontal = value == "above"
      sidebar = !horizontal
      UserDefaults.standard.set(horizontal, forKey: "horizontal")
    }
    if key == "interface.panes.headers" { headers = value == "always_show" }
    if key == "interface.appearance.scheme" {
      window?.appearance =
        value == "auto" ? nil : NSAppearance(named: value == "dark" ? .darkAqua : .aqua)
    }
    if key == "notifications.activity.dock_badge" { updateBadge() }
    if key == "notifications.activity.system_notifications"
      || key == "notifications.macos.terminal_notifications"
    {
      if value == "true" { requestNotifications() }
    }
    if key.hasPrefix("terminal.") || key.hasPrefix("themes.") || key == "interface.panes.headers" {
      updateAppearance()
    }
  }
  func change(_ item: Preference, _ args: Object) {
    let current = option(item.id)
    var value = args["value"].map { String(describing: $0) } ?? ""
    if let b = args["value"] as? Bool, item.toggle { value = String(b) }
    if item.id == "terminal.colors.contrast", let enabled = args["value"] as? Bool {
      setPreference(item, enabled ? "3" : "1")
      return
    }
    if item.toggle {
      setPreference(item, ["true", "false"].contains(value) ? value : String(current != "true"))
      return
    }
    if let range = item.limits {
      if args["reset"] as? Bool == true { value = item.initial }
      var n = Int(value) ?? Int(current) ?? 0
      if let amount = args["increase"] as? NSNumber { n += min(1000, max(0, amount.intValue)) }
      if let amount = args["decrease"] as? NSNumber { n -= min(1000, max(0, amount.intValue)) }
      if args.isEmpty {
        input(item.title, value: current) { self.change(item, ["value": $0]) }
        return
      }
      setPreference(item, String(min(range.upperBound, max(range.lowerBound, n))))
      return
    }
    if !item.options.isEmpty {
      if item.options.contains(value) {
        setPreference(item, value)
      } else {
        palette = Palette(
          title: item.title,
          choices: item.options.map { v in
            Choice(
              id: v, title: v.replacingOccurrences(of: "_", with: " ").capitalized,
              icon: current == v ? "checkmark" : "circle", run: { self.setPreference(item, v) })
          })
      }
    } else if args["value"] != nil {
      setPreference(item, value)
    } else {
      input(item.title, value: current) { self.setPreference(item, $0) }
    }
  }
}
struct PreferenceRow: View {
  @ObservedObject var ws: Workspace
  let item: Preference
  var body: some View {
    let value = Binding<String>(get: { ws.option(item.id) }, set: { ws.setPreference(item, $0) })
    if item.toggle {
      Toggle(
        item.title,
        isOn: Binding(get: { ws.enabled(item.id) }, set: { ws.setPreference(item, String($0)) }))
    } else if let limits = item.limits {
      Stepper(
        value: Binding(
          get: { Int(value.wrappedValue) ?? 0 }, set: { value.wrappedValue = String($0) }),
        in: limits
      ) {
        LabeledContent(item.title, value: value.wrappedValue)
      }
    } else if !item.options.isEmpty {
      Picker(item.title, selection: value) {
        ForEach(item.options, id: \.self) { key in
          Text(key.replacingOccurrences(of: "_", with: " ").capitalized).tag(key)
        }
      }
    } else {
      TextField(item.title, text: value).textFieldStyle(.roundedBorder)
    }
  }
}

struct Preferences: View {
  @ObservedObject var ws: Workspace
  @State var section: String? = "Interface"
  @State var previewDark: Bool?
  @State var filter = ""
  let sections = [
    ("Interface", "macwindow"), ("Terminal", "terminal"), ("Themes", "swatchpalette"),
    ("Shortcuts", "keyboard"), ("Notifications", "bell"), ("Remote Hosts", "network"),
    ("Server", "server.rack"),
  ]
  func matches(_ title: String) -> Bool {
    filter.isEmpty || title.localizedCaseInsensitiveContains(filter)
  }
  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 6) {
        TextField("Search", text: $filter).textFieldStyle(.roundedBorder).padding(.horizontal, 12)
          .padding(.top, 14)
        List(selection: $section) {
          ForEach(sections, id: \.0) { pair in Label(pair.0, systemImage: pair.1).tag(pair.0) }
        }.listStyle(.sidebar)
      }.frame(width: 187)
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        Text(section ?? "Settings").font(.title2.bold()).padding(.leading, 22).padding(.top, 16)
        if section == "Server" {
          ServerPanel(ws: ws)
        } else if section == "Themes" {
          themes
        } else if section == "Shortcuts" {
          shortcuts
        } else {
          Form {
            if section == "Terminal" { typography }
            if section == "Remote Hosts" {
              hosts
              ForwardControls(ws: ws)
            }
            if section == "Notifications" { StatusPreferences(ws: ws) }
            let items = preferences.filter {
              filter.isEmpty ? $0.category == section : matches($0.title + " " + $0.group)
            }
            let groups = items.map(\.group).reduce(into: [String]()) {
              if !$0.contains($1) { $0.append($1) }
            }
            ForEach(groups, id: \.self) { group in
              Section(group) {
                ForEach(items.filter { $0.group == group }) { p in PreferenceRow(ws: ws, item: p) }
              }
            }
          }.formStyle(.grouped)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }.frame(minWidth: 765, minHeight: 540)
      .onChange(of: section) { _, _ in filter = "" }
      .onChange(of: ws.size) { _, _ in ws.updateAppearance() }
      .onChange(of: ws.font) { _, _ in ws.updateAppearance() }
      .onChange(of: ws.style) { _, _ in ws.updateAppearance() }
      .onChange(of: ws.nightTheme) { _, _ in ws.updateAppearance() }
      .onChange(of: ws.dayTheme) { _, _ in ws.updateAppearance() }
      .onChange(of: ws.blinking) { _, _ in ws.updateAppearance() }
  }
  var typography: some View {
    Section("Text and cursor") {
      Picker("Font", selection: $ws.font) {
        ForEach(NSFontManager.shared.availableFontFamilies.sorted(), id: \.self) {
          Text($0).tag($0)
        }
      }
      Stepper("Font size    \(Int(ws.size)) pt", value: $ws.size, in: 7...72)
      Picker("Cursor", selection: $ws.style) {
        Text("Block").tag("block")
        Text("Bar").tag("bar")
        Text("Underline").tag("underline")
      }.pickerStyle(.segmented)
      Toggle("Blink cursor", isOn: $ws.blinking)
    }
  }
  var hosts: some View {
    Section("Servers") {
      ForEach(ws.hosts) { host in
        LabeledContent(
          host.label,
          value: host.connected ? "Connected • \(host.sessions.count) sessions" : host.status)
      }
      Button("Add Remote Host…") {
        SettingsPanel.window?.close()
        ws.perform("client.host.add")
      }
      Button("Server Diagnostics") { ws.perform("client.diagnostics") }
    }
  }
  @ViewBuilder var themes: some View {
    let isDark = previewDark ?? ws.dark
    let selected = Binding(
      get: { isDark ? ws.nightTheme : ws.dayTheme },
      set: { (new: String) in if isDark { ws.nightTheme = new } else { ws.dayTheme = new } })
    let paletteKey = "themes." + (isDark ? "dark" : "light") + ".extended_palette"
    VStack(alignment: .leading, spacing: 12) {
      Picker(
        "Appearance", selection: Binding(get: { previewDark ?? ws.dark }, set: { previewDark = $0 })
      ) {
        Text("Light").tag(false)
        Text("Dark").tag(true)
      }.pickerStyle(.segmented)
      List(selection: selected) {
        ForEach(ws.themeNames.filter { matches($0) }, id: \.self) { name in
          let theme = ws.colors(name)
          HStack {
            Text(name)
            Spacer()
            ForEach(1...6, id: \.self) { i in
              Circle().fill(swatch(theme.palette[i] ?? "000000")).frame(width: 13, height: 13)
            }
          }.tag(name)
        }
      }
      HStack {
        if let setting = preferences.first(where: { $0.id == paletteKey }) {
          PreferenceRow(ws: ws, item: setting)
        }
        Spacer()
        Button("Import Theme…") {
          ws.importTheme()
          previewDark = ws.dark
        }
      }
    }.padding()
  }
  var shortcuts: some View {
    VStack {
      List(ws.choices().filter { matches($0.title) }) { item in
        HStack {
          Text(item.title)
          Spacer()
          Text(item.shortcut).foregroundStyle(.secondary)
        }
      }
      HStack {
        Button("Open init.lua") { ws.perform("config.edit") }
        Button("Reload Configuration") { ws.perform("config.reload") }
        Spacer()
      }
    }.padding()
  }
  func swatch(_ text: String) -> Color {
    let n = Int(text.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    return Color(
      red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
  }
}
