import SwiftUI

extension Workspace {
  func welcome() {
    guard local.connected else {
      show("Connect to the local server before opening the walkthrough.")
      return
    }
    revealHost(local)
    collapsed.remove(local.id)
    if local.openingGuide { return }
    for session in local.sessions {
      for tab in session.tabs {
        if let block = tab.blocks.first(where: { $0.onboarding }) {
          collapsed.remove(session.id)
          select(local, tab, block: block.id)
          return
        }
      }
    }
    createGuide()
  }

  func createGuide() {
    guard let bridge = local.bridge, !local.openingGuide else { return }
    host = local
    local.cancelSelectionRequest()
    local.openingGuide = true
    let generation = local.selectionGeneration
    let token = UUID().uuidString
    local.routes[token] = { [weak self] response in
      guard let self, local.selectionGeneration == generation else { return }
      let result = response.object("payload")
      if result.text("session_id").isEmpty {
        local.openingGuide = false
        show(response.object("error").text("message").nonempty ?? "Couldn’t open the walkthrough.")
        if local.connected && local.sessions.isEmpty && host === local { newSession(local) }
      } else {
        local.followCreatedTab(result, session: "")
      }
      refresh()
    }
    let block = ["flavor": "com.superlogical.onboarding.onboarding", "label": "Get Started with Saurus"]
    bridge.send(
      "session.create", ["label": "Onboarding", "initial_windows": [["layout": ["block": block]]]],
      id: token)
  }
}

extension Host {
  // A walkthrough has a server owner but no PTY, display stream or grid.
  // Request a turn without taking it away from another visible client.
  func watchGuides(_ panes: [Block]) {
    var next = [String: String]()
    for pane in panes where pane.onboarding && !closingBlocks.contains(pane.id) {
      next[pane.id] = pane.session.nonempty ?? session?.id
    }
    guard next != watchedGuides, let bridge else { return }
    func change(_ id: String, _ sid: String, own: Bool) {
      let token = UUID().uuidString
      // A close or move can reach the server before this visibility change.
      routes[token] = { _ in }
      var args: Object = ["session_id": sid, "block_ids": [id]]
      if own { args["mode"] = "request" }
      bridge.send(own ? "session.own_block" : "session.disown_block", args, id: token)
    }
    for (id, sid) in watchedGuides where next[id] != sid { change(id, sid, own: false) }
    for (id, sid) in next where watchedGuides[id] != sid { change(id, sid, own: true) }
    watchedGuides = next
  }
}

enum SetupPage: String, CaseIterable, Identifiable {
  case welcome = ""
  case theme, system, migrate, devices, finish
  var id: String { rawValue }
  var title: String {
    switch self {
    case .welcome: return "Welcome"
    case .theme: return "Theme"
    case .system: return "System & Integrations"
    case .migrate: return "Migrate"
    case .devices: return "iPhone & iPad"
    case .finish: return "Finish"
    }
  }
  static func pages(_ canMigrate: Bool) -> [SetupPage] {
    allCases.filter { $0 != .migrate || canMigrate }
  }
  static func current(_ step: String) -> Self {
    switch step {
    case "appearance": return .theme
    case "config", "integrations": return .system
    case "server", "iphone", "mobile": return .devices
    default: return Self(rawValue: step) ?? .welcome
    }
  }
  static func direction(_ key: String) -> Int? {
    switch key {
    case "enter", "space", "right", "down": return 1
    case "shift+space", "left", "up": return -1
    default: return nil
    }
  }
}

struct SetupMigration {
  let files: [String]
  let agents: [String]
  var available: Bool { !files.isEmpty && !agents.isEmpty }
  init(files: [String], agents: [String]) {
    self.files = files
    self.agents = agents
  }
  init(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    path: String = ProcessInfo.processInfo.environment["PATH"] ?? ""
  ) {
    let manager = FileManager.default
    let entries = [
      ".config/ghostty/config", ".config/ghostty/config.ghostty",
      "Library/Application Support/com.mitchellh.ghostty/config",
      "Library/Application Support/com.mitchellh.ghostty/config.ghostty",
      ".tmux.conf", ".config/tmux/tmux.conf", ".config/zellij/config.kdl",
      ".config/kitty/kitty.conf", ".config/alacritty/alacritty.toml", ".wezterm.lua",
    ]
    files = entries.filter { manager.fileExists(atPath: home.appendingPathComponent($0).path) }
    let dirs =
      path.split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
      + ["/opt/homebrew/bin", "/usr/local/bin"]
      + [".local/bin", ".opencode/bin", ".bun/bin", ".npm-global/bin", ".claude/local"].map {
        home.appendingPathComponent($0).path
      }
    agents = ["claude", "codex", "opencode", "pi", "agy"].filter { agent in
      dirs.contains { manager.isExecutableFile(atPath: $0 + "/" + agent) }
    }
  }
  var instructions: String {
    """
    Help me migrate my terminal setup to Saurus. Read only these configuration files and omit any secrets.
    \(files.map { "• ~/" + $0 }.joined(separator:"\n"))
    Compare my themes, fonts and shortcuts with the Saurus settings and Lua configuration. Propose the smallest changes to ~/.config/saurus/init.lua using rex.bind and rex.action. Explain any unsupported features. Show a diff and ask before writing files or restarting any processes. Keep my existing terminal configuration intact.
    """
  }
}

struct SetupTheme: View {
  @ObservedObject var ws: Workspace
  let dark: Bool
  func color(_ value: String) -> Color {
    let n = Int(value.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    return Color(
      red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255,
      blue: Double(n & 255) / 255)
  }
  var body: some View {
    let name = dark ? ws.nightTheme : ws.dayTheme
    let theme = ws.colors(name)
    let ink = color(theme.foreground)
    Button {
      ws.chooseTheme(dark: dark, requested: "")
    } label: {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          Image(systemName: dark ? "moon.fill" : "sun.max.fill")
          Text(dark ? "Dark" : "Light").fontWeight(.medium)
          Spacer()
          Image(systemName: "chevron.up.chevron.down").font(.caption)
        }.padding(.horizontal, 12).frame(height: 34).background(ink.opacity(0.08))
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 5) {
            Text("~").foregroundStyle(color(theme.palette[4] ?? theme.foreground))
            Text("❯").foregroundStyle(color(theme.palette[2] ?? theme.foreground))
            Text("ls")
          }
          Text("src/  README.md").foregroundStyle(color(theme.palette[5] ?? theme.foreground))
          HStack(spacing: 4) {
            ForEach(1...6, id: \.self) { i in
              Capsule().fill(color(theme.palette[i] ?? theme.foreground)).frame(height: 6)
            }
          }.padding(.top, 8)
        }.font(.system(size: 12, weight: .medium, design: .monospaced)).padding(13)
        Text(name).font(.callout.weight(.medium)).padding(.horizontal, 12).padding(.bottom, 12)
      }.lineLimit(1).foregroundStyle(ink).background(color(theme.background))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(ws.ink.opacity(0.16)))
    }.buttonStyle(.plain).accessibilityLabel((dark ? "Dark theme, " : "Light theme, ") + name)
  }
}
struct Welcome: View {
  @ObservedObject var ws: Workspace
  let block: Block
  @State private var migration = SetupMigration(files: [], agents: [])
  @State private var showDownload = false
  @State private var copied = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var page: SetupPage { SetupPage.current(block.step) }
  private var pages: [SetupPage] { SetupPage.pages(migration.available || page == .migrate) }
  private var index: Int { pages.firstIndex(of: page) ?? 0 }
  private let store = "https://apps.apple.com/us/app/rex-by-superlogical/id6813649254"

  private func go(_ i: Int) {
    guard i >= 0 else { return }
    if pages.indices.contains(i) {
      ws.host.call(
        "block.method",
        [
          "block_id": block.id, "session_id": block.session,
          "method": "set_step", "args": ["step": pages[i].id],
        ])
    } else if let t = ws.host.sessions.flatMap(\.tabs).first(where: {
      $0.blocks.contains(where: { !$0.onboarding && !$0.plugin })
    }) {
      ws.select(ws.host, t, block: t.blocks.first(where: { !$0.onboarding && !$0.plugin })?.id)
    } else {
      ws.newSession(ws.host)
    }
  }

  private func heading(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.system(size: 27, weight: .semibold)).fixedSize(
        horizontal: false, vertical: true)
      Text(detail).font(.system(size: 14)).foregroundStyle(.secondary)
        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
  }
  private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
    HStack(spacing: 13) {
      Image(systemName: symbol).font(.title2.weight(.light)).frame(width: 32)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
  }
  private var icon: some View {
    Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().frame(
      width: 72, height: 72
    )
    .accessibilityHidden(true)
  }
  private var themeSettings: some View {
    VStack(alignment: .leading, spacing: 16) {
      heading(
        "Choose a theme pair",
        "Pick a light and a dark theme. The terminal follows your Mac’s appearance by default.")
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          SetupTheme(ws: ws, dark: false).frame(minWidth: 162)
          SetupTheme(ws: ws, dark: true).frame(minWidth: 162)
        }
        VStack(spacing: 12) {
          SetupTheme(ws: ws, dark: false)
          SetupTheme(ws: ws, dark: true)
        }
      }
      ViewThatFits(in: .horizontal) {
        tabPicker.pickerStyle(.segmented)
        tabPicker.pickerStyle(.menu)
      }
    }
  }
  private var tabPicker: some View {
    Picker(
      "Tab style",
      selection: Binding(
        get: { ws.option("interface.toolbar.layout") },
        set: { value in
          if let item = preferences.first(where: { $0.id == "interface.toolbar.layout" }) {
            ws.setPreference(item, value)
          }
        })
    ) {
      ForEach(["left", "above", "right", "below"], id: \.self) { location in
        Text(location.capitalized).tag(location)
      }
    }
  }

  @ViewBuilder private var bodyForPage: some View {
    switch page {
    case .welcome:
      icon
      heading(
        "Welcome to Saurus",
        "Set up your terminal, then open a shell. You can revisit this walkthrough from the command palette."
      )
      row(
        "rectangle.stack", "Sessions", "Keep a project’s tabs together, even after closing the app."
      )
      row("rectangle.split.2x1", "Panes", "Split a tab to work in several shells at once.")
      row("command", "Commands", "Find an action by name or bind a Lua function to a key.")
    case .theme:
      themeSettings
    case .system:
      heading(
        "System & Integrations",
        "Choose what Saurus can access on this Mac. You can skip either step and come back in Settings."
      )
      row(
        "lock.shield", "System permissions",
        "Review file access and screen recording for the local server.")
      Button("Grant System Permissions…") { ws.perform("client.permissions") }
      Divider()
      row(
        "puzzlepiece.extension", "Coding agents",
        "Review the skills and hooks available for your tools before installing them.")
      Button("Set Up Integrations…") { ws.perform("client.agents.setup") }
    case .migrate:
      heading(
        "Migrate your setup",
        "Start with a migration request for a coding agent. Review the prompt and paste it into the agent of your choice."
      )
      VStack(alignment: .leading, spacing: 6) {
        ForEach(migration.files, id: \.self) { file in
          Label("~/" + file, systemImage: "doc.text").lineLimit(1).truncationMode(.middle)
        }
      }.textSelection(.enabled)
      if !migration.agents.isEmpty {
        Text("Available here: " + migration.agents.joined(separator: ", ")).font(.callout)
          .foregroundStyle(.secondary)
      }
      HStack {
        Button(copied ? "Copied" : "Copy Migration Prompt") {
          NSPasteboard.general.clearContents()
          copied = NSPasteboard.general.setString(migration.instructions, forType: .string)
        }.disabled(!migration.available)
        Button("Open Configuration…") { ws.perform("config.edit") }
      }
    case .devices:
      heading(
        "iPhone & iPad",
        "The Rex mobile client is available on the App Store. Pairing it with Saurus is experimental and hasn’t been verified on a physical device."
      )
      row(
        "iphone.and.arrow.right.inward", "Get Rex",
        "Scan the download code with your iPhone or iPad.")
      Button("Download…") { showDownload = true }
        .popover(isPresented: $showDownload) {
          VStack(spacing: 8) {
            Text("Rex by Superlogical").font(.headline)
            PairCode(link: store).accessibilityLabel("Rex on the App Store")
            if let url = URL(string: store) { Link("View on the App Store", destination: url) }
          }.padding()
        }
      Divider()
      row(
        "qrcode", "Connect to this Mac",
        "Check Tailscale and show the QR code for this server.")
      Button("Pair…") { ws.perform("client.pair_device") }
    case .finish:
      icon
      heading("You’re ready", "Here are a few shortcuts from your current keymap.")
      let menu = MenuSnapshot(ws)
      ForEach(
        [
          "client.tab.new", "pane.split.auto", "pane.focus_next", "session.switch",
          "client.palette.toggle",
        ], id: \.self
      ) { id in
        if let cmd = commands.first(where: { $0.id == id }),
          let key = (menu.keys[id] ?? cmd.key).nonempty
        {
          HStack {
            Text(cmd.title)
            Spacer()
            Text(pretty(key)).font(.system(.callout, design: .rounded).weight(.medium)).padding(
              .horizontal, 7
            ).padding(.vertical, 3)
              .background(ws.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
          }
        }
      }
    }
  }
  private var navigation: some View {
    ViewThatFits(in: .horizontal) {
      HStack {
        pageDots
        Spacer()
        controls
      }
      VStack(spacing: 6) {
        pageDots
        controls
      }
    }
  }
  private var pageDots: some View {
    HStack(spacing: 6) {
      ForEach(pages.indices, id: \.self) { i in
        Button {
          go(i)
        } label: {
          Circle().fill(ws.ink.opacity(i == index ? 0.9 : 0.24)).frame(width: 7, height: 7)
            .frame(width: 11, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(pages[i].title).accessibilityLabel(pages[i].title)
          .accessibilityAddTraits(i == index ? .isSelected : [])
      }
    }
  }
  private var controls: some View {
    HStack(spacing: 6) {
      if index > 0 { Button("Back") { go(index - 1) }.help("Left Arrow or Shift-Space") }
      Button(page == .finish ? "Open Terminal" : "Continue") { go(index + 1) }
        .buttonStyle(.borderedProminent).help("Right Arrow, Space or Return")
    }.controlSize(.large)
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(page.title, systemImage: "hand.wave").font(.headline)
        Spacer()
        Button {
          ws.closeItem(ws.host, pane: block.id)
        } label: {
          Image(systemName: "xmark")
        }
        .buttonStyle(.plain).help("Close Pane").accessibilityLabel("Close Pane")
      }.padding(.horizontal, 12).frame(height: 34)
      GeometryReader { geo in
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 17) { bodyForPage }.frame(
              maxWidth: .infinity, alignment: .leading
            )
            .id(page).transition(.opacity)
            Divider().padding(.top, 12)
            navigation
          }.frame(maxWidth: 466).padding(26).frame(maxWidth: .infinity, minHeight: geo.size.height)
        }.id(page)
      }
    }
    .foregroundStyle(ws.ink).background(ws.background, in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ws.ink.opacity(0.14)))
    .animation(reduceMotion ? nil : ws.layoutAnimation, value: page)
    .task {
      let scan = await Task.detached(priority: .utility) { SetupMigration() }.value
      if !Task.isCancelled { migration = scan }
    }
    .onReceive(ws.setupKeys) { direction in
      if ws.block?.id == block.id && !showDownload { go(index + direction) }
    }
  }
}
