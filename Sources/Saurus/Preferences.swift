import GhosttyTheme
import SwiftUI

enum ToolbarLayout {
  static let key = "interface.toolbar.layout"
  static let sideKey = "interface.toolbar.last_side"
  static let cycle = ["above", "left", "right"]
  static let setting = Preference(key, "Toolbar layout", "above", cycle + ["below"])

  static func restore(_ saved: String?, defaults: UserDefaults) -> String {
    if let saved, setting.options.contains(saved) { return saved }
    if let horizontal = defaults.object(forKey: "horizontal") as? Bool {
      return horizontal ? "above" : "left"
    }
    // Older profiles could use the sidebar for months without explicitly
    // selecting a layout. Record the choice before the first window saves.
    let legacy = defaults.object(forKey: "sidebarWidth") != nil
      || (defaults.bool(forKey: "didOpenWorkspace") && defaults.object(forKey: "fontSize") != nil)
    defaults.set(!legacy, forKey: "horizontal")
    return legacy ? "left" : setting.initial
  }
}

enum CursorShader {
  static let groups = [
    (title: "Trails", effects: ["warp", "sweep", "comet"]),
    (title: "Blaze", effects: ["blaze", "blaze_tapered", "blaze_no_trail"]),
    (title: "Colors", effects: ["rainbow", "gradient", "frozen"]),
  ]
  static let enabled = Preference("terminal.cursor.shaders", "Cursor shaders", "false")
  static let effect = Preference("terminal.cursor.shader", "Cursor shader", "warp", groups.flatMap(\.effects))
}

// The Mac preference is in seconds. The server API independently accepts
// longer holds for callers that manage their own undo history.
enum UndoCloseTime {
  static let key = "interface.undo_close.time_limit"
  static let limits = 0...300
  static let standard = 30
  static let setting = Preference(key, "Time limit", String(standard), [], limits)

  static func seconds(_ text: String?) -> Int {
    guard let text, let n = Double(text), n.isFinite else { return standard }
    return Int(min(Double(limits.upperBound), max(0, n.rounded())))
  }

  static func label(_ seconds: Int) -> String {
    if seconds == 0 { return "Off" }
    let (m, s) = seconds.quotientAndRemainder(dividingBy: 60)
    if m == 0 { return "\(s) sec" }
    return s == 0 ? "\(m) min" : "\(m) min \(s) sec"
  }
}

struct UndoCloseControl: View {
  @ObservedObject var ws: Workspace

  var body: some View {
    let limit = UndoCloseTime.label(ws.undoSeconds)
    HStack(spacing: 10) {
      Slider(value: Binding(
        get: { Double(ws.undoSeconds) },
        set: { ws.setPreference(UndoCloseTime.setting, String(Int($0.rounded()))) }
      ), in: 0...Double(UndoCloseTime.limits.upperBound))
        .frame(width: 155).accessibilityLabel("Undo Close time limit").accessibilityValue(limit)
      Text(limit).monospacedDigit().foregroundStyle(.secondary)
        .frame(minWidth: 84, alignment: .trailing)
    }
  }
}

enum InactivePaneOpacity: String {
  case content = "interface.inactive_panes.content_opacity"
  case surface = "interface.inactive_panes.surface_opacity"

  var range: ClosedRange<Double> { self == .content ? 10...100 : 0...100 }
  var setting: Preference {
    Preference(rawValue, self == .content ? "Content opacity" : "Surface opacity", "70")
  }

  func percentage(_ raw: String?) -> Double {
    guard let raw, let value = Double(raw), value.isFinite else { return 70 }
    return min(range.upperBound, max(range.lowerBound, value))
  }

  func text(_ raw: String?) -> String {
    let value = percentage(raw)
    return value.rounded() == value ? String(Int(value)) : String(value)
  }
}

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
  // These settings accept fractional values or use a non-unit step.
  var numericStep: Double? {
    if InactivePaneOpacity(rawValue: id) != nil { return 10 }
    switch id {
    case UndoCloseTime.key: return 1
    case CursorStroke.key: return CursorStroke.step
    case CursorTiming.key: return Double(CursorTiming.step)
    case TerminalTypography.heightKey: return 1
    default: return nil
    }
  }

  func choiceTitle(_ value: String) -> String {
    if id == AppearanceMode.key, let mode = AppearanceMode(rawValue: value) { return mode.title }
    switch (id, value) {
    case ("terminal.cursor.shader", _): return settingTitle(value).capitalized
    case ("terminal.links.custom_schemes", "always"): return "Always Open"
    case ("terminal.links.custom_schemes", "never"): return "Never Open"
    case ("terminal.keyboard.option", "automatic"): return "Automatic (by keyboard layout)"
    case ("terminal.keyboard.option", "composes_characters"): return "Compose special characters"
    case ("terminal.keyboard.option", "sends_alt"): return "Send Alt"
    case ("terminal.keyboard.option", "left_sends_alt"): return "Left Option sends Alt"
    case ("terminal.keyboard.option", "right_sends_alt"): return "Right Option sends Alt"
    case ("terminal.colors.bold_bright", "light_themes"): return "Light themes only"
    case ("terminal.colors.bold_bright", "dark_themes"): return "Dark themes only"
    case ("terminal.advanced_fonts.character_spacing_unit", _): return value
    default: return settingTitle(value)
    }
  }
}
let preferences = [
  Preference("terminal.colors.palette", "Force theme palette for text", "false"),
  Preference(
    "terminal.cursor.blink", "Blink speed", "normal", ["off", "slow", "normal", "fast", "custom"]),
  Preference(CursorTiming.key, "Blink interval", "500", [], CursorTiming.limits),
  Preference(CursorStroke.key, "Adjust thickness", CursorStroke.text(CursorStroke.standard)),
  Preference("terminal.cursor.corners", "Rounded corners", "false"),
  Preference("terminal.cursor.smooth", "Smooth movement", "false"),
  Preference("terminal.cursor.force", "Force style", "false"),
  CursorShader.enabled, CursorShader.effect,
  Preference(
    "terminal.links.custom_schemes", "Links that open apps", "ask", ["ask", "always", "never"]),
  Preference("terminal.scrolling.smooth", "Smooth scrolling", "false"),
  Preference("terminal.resizing.smooth", "Smooth terminal resizing", "true"),
  Preference("terminal.selection.play_animation_on_copy", "Play animation on copy", "true"),
  Preference(
    "interface.pane_padding.color", "Fill with program colors", "automatic",
    ["off", "automatic", "always"]),
  Preference("interface.pane_padding.program_background", "Include pane header", "true"),
  Preference("developer.experimental.new_quick_switcher", "New quick switcher", "false"),
  Preference(
    "developer.experimental.terminal_anchor", "Terminal anchoring", "top", ["top", "bottom"]),
  Preference("interface.launch.show_window", "Show a window when Saurus opens", "true"),
  Preference(
    "interface.app_icon.show_app_icon", "Show app icon", "dock_only",
    ["dock_and_menu_bar", "dock_only", "menu_bar_only"]),
  Preference("general.client.label", "Client label", ""),
  Preference("general.client.remote_control", "Remote Control", "false"),
  Preference("interface.quick_terminal.host", "Quick terminal host", "local"),
  Preference("interface.quick_terminal.close_on_focus_loss", "Close when focus is lost", "true"),
  Preference(
    "interface.quick_terminal.open_on", "Open on", "mouse", ["mouse", "active_window", "menu_bar"]),
  Preference(
    "interface.quick_terminal.toolbar", "Toolbar", "always_show",
    ["always_show", "on_hover", "hidden"]),
  Preference(
    "interface.quick_terminal.pin_to", "Pin to", "top", ["top", "left", "right", "bottom"]),
  Preference("interface.quick_terminal.width", "Width", "90", [], 15...100),
  Preference("interface.quick_terminal.height", "Height", "45", [], 15...100),
  Preference("interface.quick_terminal.hide_sharing", "Hide during screen sharing", "false"),
  Preference(
    "interface.quick_terminal.style", "Style", "match_workspace", ["match_workspace", "custom"]),
  Preference(
    "interface.quick_terminal.density", "Pane style", "comfortable", ["comfortable", "compact"]),
  Preference("interface.quick_terminal.transparency", "Transparency", "20", [], 0...100),
  Preference("interface.keyboard_trackpad.use_gestures", "Use trackpad gestures", "true"),
  Preference(
    "interface.keyboard_trackpad.vim_motions", "Vim motions in list search fields", "true"),
  Preference("developer.mode.enabled", "Developer mode", "false"),
  Preference("themes.light.extended_palette", "Use extended light palette", "true"),
  Preference("themes.dark.extended_palette", "Use extended dark palette", "true"),
  Preference("interface.appearance.style", "Interface style", "classic", ["classic", "glass"]),
  Preference("interface.appearance.tint", "Tint with theme", "true"),
  Preference("interface.advanced_customization.enabled", "Enable advanced customization", "false"),
  Preference(
    "interface.window_appearance.transparency", "Window transparency (%)", "20", [], 0...100),
  Preference("interface.window_appearance.blur", "Background blur (%)", "100", [], 0...200),
  Preference(
    "interface.window_appearance.saturation", "Background saturation (%)", "100", [], 0...200),
  Preference(
    "interface.window_appearance.brightness", "Background brightness (%)", "0", [], -100...100),
  Preference("interface.window_appearance.inactive", "Use system appearance when inactive", "true"),
  Preference("interface.appearance_effects.specular", "Specular highlights", "true"),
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
  Preference("interface.tabs.count", "Show tab icons", "3", [], 0...3),
  UndoCloseTime.setting,
  Preference(
    "interface.floating_windows.minimized", "Minimized floating windows", "bottom_right",
    ["top_left", "top_right", "bottom_left", "bottom_right"]),
  Preference("interface.window.window_width", "Preserve width when resizing sidebar", "true"),
  Preference(
    "interface.window.sidebar_swipe", "Use a gesture to toggle the sidebar", "swipe",
    ["off", "swipe", "option_swipe"]),
  TerminalFontAction.styleSetting, TerminalFontAction.fallbackSetting,
  TerminalSpacing.units,
  Preference("terminal.advanced_fonts.bold_face", "Bold face", ""),
  Preference("terminal.advanced_fonts.italic_face", "Italic face", ""),
  Preference("terminal.advanced_fonts.bold_italic_face", "Bold italic face", ""),
  Preference("terminal.advanced_fonts.smoothing", "Font smoothing", "false"),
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
  Preference(AppearanceMode.key, "Appearance", "auto", AppearanceMode.allCases.map(\.rawValue)),
  ToolbarLayout.setting,
  Preference("interface.toolbar.navigation_buttons", "Show Back and Forward buttons", "false"),
  Preference("interface.panes.density", "Pane style", "comfortable", ["comfortable", "compact"]),
  Preference(
    "interface.panes.headers", "Pane header behavior", "always_show",
    ["always_show", "on_hover", "hidden"]),
  Preference(SidebarGrid.key, "Sidebar text size", "13", [], SidebarGrid.limits),
  Preference("interface.pane_padding.horizontal", "Horizontal padding", "10", [], PanePadding.range),
  Preference("interface.pane_padding.vertical", "Vertical padding", "6", [], PanePadding.range),
  Preference("interface.active_panes.active_border", "Highlight active border", "false"),
  Preference(
    "interface.active_panes.active_border_color", "Highlight color", "accent",
    ["accent", "red", "blue", "green", "yellow", "cyan", "magenta", "text"]),
  Preference(
    "interface.active_panes.active_border_opacity", "Highlight opacity (%)", "65", [], 0...100),
  InactivePaneOpacity.content.setting, InactivePaneOpacity.surface.setting,
  Preference("interface.splits_focus.focus_follows_mouse", "Focus follows mouse", "false"),
  Preference("interface.splits_focus.autobalance", "Autobalance splits", "true"),
  Preference(
    "notifications.overview.position", "Notification position", "bottom_center",
    ["top_left", "top_center", "top_right", "bottom_left", "bottom_center", "bottom_right"]),
  Preference("notifications.activity.tab_activity", "Show activity in tabs", "true"),
  Preference("notifications.activity.idle_in_activity", "Include idle processes", "true"),
  Preference("notifications.activity.dock_badge", "Show Dock badge", "false"),
  Preference("notifications.activity.sounds", "Play sounds", "true"),
  Preference("notifications.activity.sound_volume", "Volume (%)", "50", [], 0...100),
  Preference("notifications.activity.system_notifications", "Show system notifications", "false"),
  Preference("notifications.macos.terminal_notifications", "Show terminal notifications", "false"),
  Preference(TerminalTypography.heightKey, "Line height (%)", "0", [], TerminalTypography.heights),
  TerminalSpacing.setting,
  Preference("terminal.advanced_fonts.ligatures", "Use ligatures", "true"),
  Preference("terminal.advanced_fonts.synthesize", "Synthesize missing styles", "true"),
  Preference("terminal.colors.contrast", "Minimum contrast", "3", [], 1...21),
  Preference(
    "terminal.keyboard.option", "Option key", "automatic",
    ["automatic", "composes_characters", "sends_alt", "left_sends_alt", "right_sends_alt"]),
  Preference("terminal.keyboard.sequence_hints", "Show key sequence hints", "true"),
  Preference("terminal.selection.corners", "Rounded corners", "true"),
  Preference("terminal.selection.copy_on_select", "Copy on selection", "false"),
  Preference(
    "terminal.titles.prefer_generated", "Prefer generated titles", "false"),
  Preference("terminal.new_sessions.default_folder", "Default folder", "~"),
  Preference("terminal.path_browser.recent_paths", "Show recently used paths", "true"),
  Preference("terminal.shell.command", "Startup command", ""),
  Preference("remote_hosts.ssh.agent", "SSH agent", "system", SSHAgent.choices),
  Preference("remote_hosts.ssh.custom_path", "SSH agent socket", ""),
]

let settingsPreferences = preferences + [ClipboardReadAccess.preference, Preference.animateBlocked]

extension Workspace {
  // The menu combines two independent client actions. Off retains the effect
  // so a later toggle from a shortcut or Lua can restore it.
  var cursorShaderSelection: String {
    get { enabled(CursorShader.enabled.id) ? option(CursorShader.effect.id) : "off" }
    set {
      if newValue == "off" {
        setPreference(CursorShader.enabled, "false")
      } else if CursorShader.effect.options.contains(newValue) {
        prefs[CursorShader.enabled.id] = "true"
        setPreference(CursorShader.effect, newValue)
      }
    }
  }

  // Client labels have a 64-byte wire limit, unlike session and tab titles.
  // Keep spaces while editing and never split a composed character.
  static func clientLabelText(_ value: String) -> String {
    var result = ""
    for character in value {
      if character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
        continue
      }
      guard result.utf8.count + character.utf8.count <= 64 else { break }
      result.append(character)
    }
    return result
  }

  var clientLabel: String {
    let custom = option("general.client.label").trimmingCharacters(in: .whitespacesAndNewlines)
    if !custom.isEmpty { return custom }
    return Self.clientLabelText(Host.currentName).trimmingCharacters(in: .whitespacesAndNewlines)
      .nonempty ?? "This Mac"
  }

  func updateClientLabel() {
    let label = clientLabel
    for host in hosts where host.connected {
      host.call("client.set_label", ["label": label])
    }
  }

  func option(_ key: String) -> String {
    // A saved value from an older build can otherwise abort Rex's initial subscription.
    if key == "general.client.label" { return Self.clientLabelText(prefs[key] ?? "") }
    if (key == "interface.pane_padding.horizontal" || key == "interface.pane_padding.vertical"),
      let saved = prefs[key]
    {
      return String(PanePadding.clamped(saved))
    }
    if key == SidebarGrid.key { return String(sidebarGrid.points) }
    if key == UndoCloseTime.key { return String(undoSeconds) }
    if let opacity = InactivePaneOpacity(rawValue: key) { return opacity.text(prefs[key]) }
    if key == CursorStroke.key { return CursorStroke.text(cursorThickness) }
    if key == CursorTiming.key {
      let preset = CursorTiming.presets[option("terminal.cursor.blink")]
      return String(preset ?? CursorTiming.milliseconds(Double(prefs[key] ?? "") ?? 500))
    }
    if isQuick {
      if key == "interface.panes.headers" { return quick("toolbar") }
      if key == "interface.panes.density" && quick("style") == "custom" { return quick("density") }
    }
    if key == "terminal.advanced_fonts.smoothing" && prefs[key] == nil {
      return prefs["terminal.advanced_fonts.thicken"] ?? "false"
    }
    if key == "terminal.cursor.blink" && prefs[key] == nil
      && UserDefaults.standard.bool(forKey: "blink")
    {
      return "normal"
    }
    if key == "remote_hosts.ssh.agent", prefs[key] == nil,
      prefs["remote_hosts.ssh.custom_path"]?.nonempty != nil
    {
      return "custom"
    }
    return prefs[key] ?? settingsPreferences.first { $0.id == key }?.initial ?? ""
  }
  func enabled(_ key: String) -> Bool { option(key) == "true" }
  func metric(_ key: String) -> Double { Double(option(key)) ?? 0 }
  var undoSeconds: Int { UndoCloseTime.seconds(prefs[UndoCloseTime.key]) }
  var bottomToolbar: Bool { horizontal && option(ToolbarLayout.key) == "below" }
  var sidebarOnRight: Bool { option(ToolbarLayout.key) == "right" }
  var lastSidebarSide: String { prefs[ToolbarLayout.sideKey] == "right" ? "right" : "left" }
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
  static func affectsSurface(_ key: String) -> Bool {
    if key.hasPrefix("themes.") || affectsBackdrop(key) { return true }
    if key == "interface.panes.headers" || key.hasPrefix("interface.pane_padding.") { return true }
    guard key.hasPrefix("terminal.") else { return false }
    switch key {
    case "terminal.shell.command", "terminal.new_sessions.default_folder",
      "terminal.path_browser.recent_paths", "terminal.links.custom_schemes",
      "terminal.keyboard.sequence_hints", "terminal.selection.play_animation_on_copy",
      "terminal.titles.prefer_generated":
      return false
    default: return true
    }
  }

  // Native servers also use this setting to decide whether to offer a
  // request. Public Rex connections enforce it here in the Mac client.
  func updateRemoteControl() {
    let control = enabled("general.client.remote_control")
    for host in hosts where host.connected && !host.usesPublicBridge {
      host.call("saurus.control", ["enabled": control])
    }
  }

  func setPreference(_ item: Preference, _ input: String) {
    let key = item.id
    var value = key == "general.client.label" ? Self.clientLabelText(input) : input
    if let opacity = InactivePaneOpacity(rawValue: key) { value = opacity.text(input) }
    switch key {
    case TerminalSpacing.setting.id:
      guard let amount = Double(input), amount.isFinite else { return }
      value = TerminalSpacing(amount: amount, unit: terminalSpacing.unit).number
    case TerminalSpacing.units.id:
      let adjusted = TerminalSpacing(amount: terminalSpacing.amount, unit: input)
      prefs[TerminalSpacing.setting.id] = adjusted.number
      value = adjusted.unit
    case UndoCloseTime.key:
      value = String(UndoCloseTime.seconds(input))
    case TerminalTypography.heightKey:
      value = TerminalTypography.height(input)
    case CursorStroke.key:
      value = CursorStroke.text(CursorStroke.width(input))
    case CursorTiming.key:
      value = String(CursorTiming.milliseconds(Double(input) ?? 500))
      prefs["terminal.cursor.blink"] = "custom"
    case "terminal.cursor.blink":
      // Custom starts at the current preset, including zero when blinking is off.
      prefs[CursorTiming.key] = CursorTiming.presets[input].map(String.init) ?? option(CursorTiming.key)
    default: break
    }
    if key == ToolbarLayout.key {
      if value == "left" || value == "right" { prefs[ToolbarLayout.sideKey] = value }
      else if !horizontal { prefs[ToolbarLayout.sideKey] = sidebarOnRight ? "right" : "left" }
    }
    prefs[key] = key == SidebarGrid.key ? value.nonempty : value
    UserDefaults.standard.set(prefs, forKey: "preferences")
    if key == "interface.app_icon.show_app_icon" {
      AppPresence.shared.apply()
    }
    if key == "general.client.label" { updateClientLabel() }
    if key == "general.client.remote_control" { updateRemoteControl() }
    if key == ToolbarLayout.key {
      horizontal = ["above", "below"].contains(value)
      sidebar = !horizontal
      UserDefaults.standard.set(horizontal, forKey: "horizontal")
    }
    if key == "interface.panes.headers" { headers = value == "always_show" }
    if key == AppearanceMode.key {
      applyAppearanceMode()
      SettingsPanel.window?.appearance = appearanceMode.windowAppearance
    }
    if key == "notifications.activity.dock_badge" { updateBadge() }
    if key == "notifications.activity.system_notifications"
      || key == "notifications.macos.terminal_notifications"
    {
      if value == "true" { requestNotifications() }
    }
    AppPresence.shared.sync(self, key: key)
    if key == "terminal.titles.prefer_generated" { updateTitle() }
    if Self.affectsSurface(key) {
      updateAppearance()
    }
  }
  func change(_ item: Preference, _ args: Object) {
    let current = option(item.id)
    var value = args["value"].map { String(describing: $0) } ?? ""
    if item.id == AppearanceMode.key && value == "system" { value = AppearanceMode.system.rawValue }
    if let b = args["value"] as? Bool, item.toggle { value = String(b) }
    if let fontAction = TerminalFontAction(rawValue: item.action) {
      if let raw = args["value"] as? String {
        if let issue = fontAction.apply(raw, to: self) { show(issue) }
      } else {
        input(item.title, value: current) { self.change(item, ["value": $0]) }
      }
      return
    }
    if item.id == TerminalSpacing.setting.id {
      if args.isEmpty {
        input(item.title, value: terminalSpacing.label) { self.change(item, ["value": $0]) }
        return
      }
      guard let spacing = TerminalSpacing(action: args.text("value")) else {
        show(TerminalSpacing.guidance)
        return
      }
      prefs[TerminalSpacing.units.id] = spacing.unit
      setPreference(item, spacing.number)
      return
    }
    if item.id == "terminal.colors.contrast", args.isEmpty || args["value"] is Bool {
      let enabled = args["value"] as? Bool ?? (current == "1")
      setPreference(item, enabled ? "3" : "1")
      return
    }
    if item.toggle {
      setPreference(item, ["true", "false"].contains(value) ? value : String(current != "true"))
      return
    }
    if item.limits != nil || item.numericStep != nil {
      if item.id == SidebarGrid.key && args["reset"] as? Bool == true {
        setPreference(item, "")
        return
      }
      if args["reset"] as? Bool == true { value = item.initial }
      if args.isEmpty {
        if item.id == UndoCloseTime.key {
          input("Undo Close Time (0–300 seconds)", value: current) { raw in
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let seconds = text.lowercased() == "off" ? "0" : text
            guard let n = Double(seconds), n.isFinite else {
              self.show("Enter a time in seconds or Off.")
              return
            }
            self.setPreference(item, seconds)
          }
          return
        }
        input(item.title, value: current) { self.change(item, ["value": $0]) }
        return
      }
      if let step = item.numericStep {
        let start = Double(value) ?? Double(current) ?? 0
        let delta = (ClientActions.number(args, "increase") ?? 0)
          - (ClientActions.number(args, "decrease") ?? 0)
        setPreference(item, String(start + delta * step))
      } else if let range = item.limits {
        var n = max(-1_000_000, min(1_000_000, Int(value) ?? Int(current) ?? 0))
        if let amount = args["increase"] as? NSNumber { n += min(1000, max(0, amount.intValue)) }
        if let amount = args["decrease"] as? NSNumber { n -= min(1000, max(0, amount.intValue)) }
        setPreference(item, String(min(range.upperBound, max(range.lowerBound, n))))
      }
      return
    }
    if !item.options.isEmpty {
      if args["reset"] as? Bool == true {
        setPreference(item, item.initial)
      } else if item.id == ToolbarLayout.key && value.isEmpty {
        // Below is a Saurus extension outside Rex's three-choice cycle.
        let choices = ToolbarLayout.cycle
        let next = (choices.firstIndex(of: current) ?? -1) + 1
        setPreference(item, choices[next % choices.count])
      } else if value.isEmpty, let index = item.options.firstIndex(of: current) {
        setPreference(item, item.options[(index + 1) % item.options.count])
      } else if item.options.contains(value) {
        setPreference(item, value)
      } else {
        palette = Palette(
          title: item.title,
          choices: item.options.map { v in
            Choice(
              id: v, title: item.id == AppearanceMode.key ? item.choiceTitle(v)
                : v.replacingOccurrences(of: "_", with: " ").capitalized,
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
    if CursorControl.supports(item.id) {
      LabeledContent(item.title) { CursorControl(ws: ws, item: item) }
    } else if item.id == UndoCloseTime.key {
      LabeledContent(item.title) { UndoCloseControl(ws: ws) }
    } else if item.id == TerminalTypography.heightKey {
      LabeledContent(item.title) { LineHeightControl(ws: ws) }
    } else if item.id == TerminalSpacing.setting.id {
      LabeledContent(item.title) { CharacterSpacingControl(ws: ws) }
    } else if item.id == TerminalFontAction.styleSetting.id {
      Picker(item.title, selection: Binding(
        get: { ws.typeface.style }, set: { ws.change(item, ["value": $0]) }
      )) {
        ForEach(ws.typeface.styles, id: \.self) { style in Text(style).tag(style) }
      }
    } else if let opacity = InactivePaneOpacity(rawValue: item.id) {
      LabeledContent(item.title) {
        Slider(value: Binding(
          get: { opacity.percentage(value.wrappedValue) },
          set: { value.wrappedValue = String($0) }
        ), in: opacity.range, step: 1) { Text(item.title) }
          .labelsHidden().frame(width: 140)
        Text((opacity.percentage(value.wrappedValue) / 100).formatted(
          .percent.precision(.fractionLength(0...2)))).monospacedDigit()
          .frame(minWidth: 42, alignment: .trailing)
      }
    } else if item.toggle {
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
          Text(item.choiceTitle(key)).tag(key)
        }
      }
    } else {
      TextField(item.title, text: value).textFieldStyle(.roundedBorder)
    }
  }
}

extension Preferences {
  var hosts: some View {
    Section("Servers") {
      LabeledContent {
        Text(ws.local.connected ? "Connected" : ws.local.status)
          .font(.callout).foregroundStyle(.secondary)
      } label: {
        Label(ws.local.label, systemImage: "laptopcomputer")
      }
      ForEach(ws.hosts.filter { $0 !== ws.local }) { host in
        RemoteHostRow(ws: ws, host: host) {
          editingHost = HostDraft(
            host.record, sourceHome: host.homeToken.isEmpty ? "" : ws.homeList.endpoint)
        }
      }
      Button("Add Remote Host…") { editingHost = HostDraft() }
      Button("Server Diagnostics") { ws.perform("client.diagnostics") }
    }.sheet(item: $editingHost) { draft in HostEditor(ws: ws, draft: draft) }
  }

}
