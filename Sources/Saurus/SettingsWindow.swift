import AppKit
import ServiceManagement
import SwiftUI

func settingTitle(_ key: String) -> String {
  if let title = SSHAgent.titles[key] { return title }
  let text = key.replacingOccurrences(of: "_", with: " ")
  return String(text.prefix(1)).uppercased() + String(text.dropFirst())
}

struct PageHistory: Equatable {
  private(set) var page: String
  private(set) var previous: [String] = []
  private(set) var next: [String] = []
  static let pages = settingsCategories.map(\.id) + [
    "Tabs", "Panes", "Advanced Fonts", "Quick Terminal Window", "Advanced Customization",
  ]
  init(_ start: String) {
    let normalized = start.replacingOccurrences(of: "_", with: " ")
    page = Self.pages.first { $0.caseInsensitiveCompare(normalized) == .orderedSame } ?? "General"
  }
  var category: String {
    switch page {
    case "Tabs", "Panes", "Quick Terminal Window", "Advanced Customization": return "Interface"
    case "Advanced Fonts": return "Terminal"
    default: return page
    }
  }
  mutating func show(_ value: String) {
    guard value != page else { return }
    previous.append(page)
    next.removeAll()
    page = value
  }
  mutating func back() {
    if let dest = previous.popLast() {
      next.append(page)
      page = dest
    }
  }
  mutating func forward() {
    if let dest = next.popLast() {
      previous.append(page)
      page = dest
    }
  }
}
struct SettingsCategory: Identifiable {
  let id: String
  let symbol: String
  let colors: [Color]
  let gap: Bool
  init(_ name: String, _ symbol: String, _ colors: [Color], gap: Bool = false) {
    self.id = name
    self.symbol = symbol
    self.colors = colors
    self.gap = gap
  }
}
let settingsCategories: [SettingsCategory] = [
  .init("Server", "terminal.fill", [.orange, .pink, .purple]),
  .init("General", "gearshape.fill", [.gray, Color(white: 0.5)], gap: true),
  .init("Remote Hosts", "globe", [.pink, .purple]),
  .init("Interface", "macwindow", [.gray, .black], gap: true),
  .init("Themes", "paintpalette.fill", [.blue, .purple, .orange, .yellow, .green]),
  .init("Terminal", "terminal.fill", [Color(white: 0.23), .black], gap: true),
  .init("Shortcuts", "command", [.gray, Color(white: 0.24)]),
  .init("Integrations", "puzzlepiece.extension.fill", [.orange, .purple, .blue]),
  .init("Notifications", "bell.badge.fill", [.orange, .red]),
  .init("Developer", "hammer.fill", [.gray, .blue], gap: true),
]

struct Preferences: View {
  @ObservedObject var ws: Workspace
  @Environment(\.colorScheme) var scheme
  @State var history: PageHistory
  @State var filter = ""
  @State private var hovered = ""
  @FocusState private var searching: Bool
  @State var loginState = SMAppService.mainApp.status
  @State var loginError = ""
  @StateObject var agentSetup = AgentSetup()
  @ObservedObject var serverSettings: LocalServerSettings
  @State var shortcutQuery = ""
  @FocusState var filteringShortcuts: Bool
  @State var confirmShortcutReset = false
  @State var editing: Choice?
  @State var editingKey: String?
  @State var editingHost: HostDraft?
  init(ws: Workspace, section: String) {
    self.ws = ws
    serverSettings = ws.serverSettings
    _history = State(initialValue: PageHistory(section))
  }
  var dark: Bool { ws.dark }
  var accent: Color { ws.themeAccent }
  func matches(_ title: String) -> Bool {
    filter.isEmpty || title.localizedCaseInsensitiveContains(filter)
  }
  func openPage(_ name: String) {
    filter = ""
    searching = false
    history.show(name)
  }
  var body: some View {
    HStack(spacing: 0) {
      sidebar.frame(width: 214.5).background(ws.chrome)
      ws.ink.opacity(0.10).frame(width: 0.5)
      VStack(spacing: 0) {
        HStack(spacing: 12) {
          HStack(spacing: 0) {
            Button {
              filter = ""
              history.back()
            } label: {
              Image(systemName: "chevron.left").frame(width: 36, height: 34).contentShape(
                Rectangle())
            }.disabled(history.previous.isEmpty).accessibilityLabel("Back").keyboardShortcut(
              "[", modifiers: .command)
            Divider().frame(height: 20)
            Button {
              filter = ""
              history.forward()
            } label: {
              Image(systemName: "chevron.right").frame(width: 36, height: 34).contentShape(
                Rectangle())
            }.disabled(history.next.isEmpty).accessibilityLabel("Forward").keyboardShortcut(
              "]", modifiers: .command)
          }.font(.system(size: 16, weight: .medium)).buttonStyle(.plain)
            .background(ws.chrome, in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.10), lineWidth: 0.7))
          Text(filter.isEmpty ? history.page : "Search Results").font(
            .system(size: 15.5, weight: .bold))
          Spacer()
          if history.page == "Shortcuts" && filter.isEmpty { shortcutMenu.padding(.trailing, 8) }
        }.padding(.leading, 8).frame(height: 52).background(WindowDragArea())
        content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .id(filter.isEmpty ? history.page : "search")
      }.background(ws.settingsBackground)
    }.foregroundStyle(ws.ink).environment(\.colorScheme, dark ? .dark : .light).tint(accent).frame(
      minWidth: 740, minHeight: 492
    ).ignoresSafeArea()
      .onChange(of: history.page) { _, page in SettingsPanel.window?.title = "Settings - " + page }
      .onChange(of: ws.size) { _, _ in ws.commitAppearance() }
      .onChange(of: ws.font) { _, _ in ws.commitAppearance() }
      .onChange(of: ws.style) { _, _ in ws.commitAppearance() }
      .onChange(of: ws.nightTheme) { _, _ in ws.commitAppearance() }
      .onChange(of: ws.dayTheme) { _, _ in ws.commitAppearance() }
      .onExitCommand { if filter.isEmpty { SettingsPanel.window?.close() } else { filter = "" } }
  }
  private var sidebar: some View {
    VStack(spacing: 0) {
      WindowDragArea().frame(height: 64)
      HStack(spacing: 7) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search Settings", text: $filter).textFieldStyle(.plain).focused($searching)
          .accessibilityLabel("Search Settings")
        if !filter.isEmpty {
          Button {
            filter = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.buttonStyle(.plain)
        }
      }.padding(.horizontal, 10).frame(height: 28).background(
        .primary.opacity(0.067), in: Capsule()
      )
      .padding(.horizontal, 10)
      .background(
        Button("") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true))
      ScrollView {
        VStack(spacing: 2) {
          ForEach(settingsCategories) { cat in category(cat).padding(.top, cat.gap ? 14 : 0) }
        }.padding(.horizontal, 10).padding(.top, 11).padding(.bottom, 16)
      }
    }
  }
  private func category(_ cat: SettingsCategory) -> some View {
    let server = cat.id == "Server"
    let selected = cat.id == history.category && filter.isEmpty
    return Button {
      openPage(cat.id)
    } label: {
      HStack(spacing: 8) {
        Image(systemName: cat.symbol)
          .font(.system(size: server ? 16 : 13, weight: .semibold))
          .foregroundStyle(cat.id == "Terminal" ? Color.green : .white)
          .frame(width: server ? 28 : 20, height: server ? 28 : 20)
          .background(
            LinearGradient(colors: cat.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: server ? 14 : 5)
          )
          .overlay(
            RoundedRectangle(cornerRadius: server ? 14 : 5).strokeBorder(
              .white.opacity(0.20), lineWidth: 0.65)
          )
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text(cat.id).font(.system(size: 13.25, weight: selected ? .semibold : .regular))
          if server {
            Text(ws.local.connected ? "Running" : ws.local.status).font(.system(size: 10.5))
              .foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).frame(height: server ? 44 : 30)
      .background(
        .primary.opacity(selected ? 0.065 : hovered == cat.id ? 0.04 : 0),
        in: RoundedRectangle(cornerRadius: 9)
      )
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
      .onHover { on in if on { hovered = cat.id } else if hovered == cat.id { hovered = "" } }
  }
  @ViewBuilder var content: some View {
    if !filter.isEmpty {
      results
    } else {
      switch history.page {
      case "Server": ServerPanel(ws: ws, settings: serverSettings)
      case "Themes": themes
      case "Shortcuts": shortcutEditor
      case "Terminal": terminalSettings
      case "Advanced Fonts": advancedFontSettings
      case "General": general
      case "Interface": interface
      case "Tabs": tabs
      case "Panes": panes
      case "Advanced Customization": advancedAppearance
      case "Quick Terminal Window": quickWindowSettings
      case "Developer": developer
      case "Integrations": integrations
      default: otherSettings
      }
    }
  }
  var results: some View {
    let showUpdates = matches(
      "App Version Software Update Check for Updates Update Channel Automatic Updates Download Install Stable Preview Snapshot"
    )
    let showServer = matches(
      "Local server at launch This Mac Current connection Rex Server Saurus Server Automatic startup Relaunch Saurus")
    let showNetwork = !ws.usesRex && matches(
      "Built-in Tailscale Device name Sign in Pairing QR code Allow tailnet members")
    let showOutbound = matches(TailnetPolicy.title + " outbound remote host magicdns ts.net")
    let showOrigins = matches(
      "Web Client Origins allowed origins origin pattern browser websocket security cors wildcard subdomain"
    )
    let showAPI = matches("Local API URL copy server address endpoint unix socket path")
    let hits = settingsPreferences.filter { item in
      if item.id == CursorShader.enabled.id || item.id == TerminalSpacing.units.id { return false }
      return item.matchesSearch(filter)
        || (item.id == TerminalSpacing.setting.id && TerminalSpacing.units.matchesSearch(filter))
        || (item.id == CursorShader.effect.id && CursorShader.enabled.matchesSearch(filter))
        || (item.id == AppearanceMode.key && matches("Auto System Theme Follow macOS Light Dark Color scheme"))
    }
    var pages = PageHistory.pages.filter(matches)
    if !pages.contains("Remote Hosts")
      && (matches(
        "home server host list synchronize refresh remote hosts reorder move up move down sort hosts disconnect pause reconnect retry connection status port forward SSH"
      )
        || ws.hosts.dropFirst().contains(where: { matches($0.label) || matches($0.address) }))
    {
      pages.append("Remote Hosts")
    }
    let themes = ws.themeNames.filter { matches($0) || matches(ThemeLookup.identifier($0)) }
    let bindings = ws.shortcuts
    let query = ShortcutFilter(filter)
    let shortcuts = ws.shortcutChoices().filter {
      !$0.id.hasPrefix("client.setting.") && bindings.matchingKey(query, for: $0) != nil
    }
    return Form {
      if !pages.isEmpty {
        Section("Settings") { ForEach(pages, id: \.self) { page in link(page, page) } }
      }
      if showServer || showNetwork || showOutbound || showAPI || showOrigins {
        Section("Server") {
          if showServer { link("Local server at launch", "Server") }
          if showNetwork { link("Built-in Tailscale", "Server") }
          if showOutbound { link(TailnetPolicy.title, "Developer") }
          if showAPI { link("Local API URL", "Developer") }
          if showOrigins { link("Web Client Origins", "Developer") }
        }
      }
      if showUpdates { Section("App Version") { UpdateControls(ws: ws) } }
      if !hits.isEmpty {
        Section("Preferences") {
          ForEach(hits) { p in
            if p.id == "interface.quick_terminal.host" {
              quickHostPicker
            } else if p.id == TerminalFontAction.fallbackSetting.id {
              link("Fallback fonts", "Advanced Fonts")
            } else {
              PreferenceRow(ws: ws, item: p)
            }
          }
        }
      }
      if !themes.isEmpty {
        Section("Themes") {
          ForEach(themes.prefix(30), id: \.self) { name in
            Button(name) {
              ws.chooseTheme(dark: ws.colors(name).isDark, requested: name)
              openPage("Themes")
            }
          }
        }
      }
      if !shortcuts.isEmpty {
        Section("Shortcuts") {
          ForEach(shortcuts.prefix(10)) { choice in
            Button(choice.title) {
              shortcutQuery = filter
              openPage("Shortcuts")
            }
          }
        }
      }
      if !showUpdates && !showServer && !showNetwork && !showOutbound && !showAPI && !showOrigins && pages.isEmpty
        && hits.isEmpty
        && themes.isEmpty && shortcuts.isEmpty
      {
        ContentUnavailableView.search(text: filter)
      }
    }.formStyle(.grouped).scrollContentBackground(.hidden)
  }
  var otherSettings: some View {
    let page = history.page
    let items = preferences.filter {
      if $0.id.hasPrefix("remote_hosts.ssh.") { return false }
      if page == "Advanced Fonts" { return $0.group == "Advanced Fonts" }
      return $0.category == page && $0.group != "Advanced Fonts"
    }
    let groups = items.map(\.group).reduce(into: [String]()) {
      if !$0.contains($1) { $0.append($1) }
    }
    return Form {
      if page == "Remote Hosts" {
        hosts
        HomeSettings(ws: ws)
        SSHSettings(ws: ws)
        ForwardControls(ws: ws)
      }
      ForEach(groups, id: \.self) { group in
        if page == "Notifications" && group == "Activity" {
          StatusPreferences(ws: ws)
        } else {
          Section(group) {
            ForEach(items.filter { $0.group == group }) { p in PreferenceRow(ws: ws, item: p) }
          }
        }
      }
    }.formStyle(.grouped).scrollContentBackground(.hidden)
  }
  func link(_ name: String, _ page: String) -> some View {
    Button {
      openPage(page)
    } label: {
      HStack {
        Text(name)
        Spacer()
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(
          .tertiary)
      }.frame(maxWidth: .infinity, minHeight: 29).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
