import SwiftUI

enum TabProgram: Equatable {
  case shell, python, node, pi, claude, codex, antigravity, editor, git, remote

  init(_ name: String) {
    let words = name.lowercased().split(whereSeparator: \.isWhitespace)
    let command = words.first?.split(separator: "/").last.map(String.init) ?? ""
    switch command {
    case "claude", "claude-code": self = .claude
    case "codex", "chatgpt": self = .codex
    case "pi", "π": self = .pi
    case "antigravity", "agy": self = .antigravity
    case "node", "npm", "pnpm", "yarn", "bun", "deno", "npx": self = .node
    case "vim", "vi", "nvim", "emacs", "nano", "hx": self = .editor
    case "git", "gh", "lazygit": self = .git
    case "ssh", "mosh": self = .remote
    case "uv", "uvicorn", "ipython": self = .python
    default: self = command.hasPrefix("python") ? .python : .shell
    }
  }
}

struct AppTile: View {
  let program: String
  var shellTint = Color(red: 0.48, green: 0.86, blue: 0.53)
  var slug: String?
  var customShell = false
  var kind: TabProgram { TabProgram(program) }
  var colors: [Color] {
    switch kind {
    case .pi, .codex, .antigravity: [.white, Color(white: 0.92)]
    case .claude:
      [Color(red: 1, green: 0.59, blue: 0.37), Color(red: 0.83, green: 0.34, blue: 0.23)]
    case .node, .editor:
      [Color(red: 0.4, green: 0.71, blue: 0.38), Color(red: 0.14, green: 0.40, blue: 0.19)]
    case .remote, .python: [.blue, .indigo]
    case .git: [.orange, .red]
    case .shell: [Color(white: 0.30), Color(white: 0.105)]
    }
  }
  @ViewBuilder var glyph: some View {
    switch kind {
    case .shell:
      Path { path in
        path.move(to: .init(x: 4.5, y: 4))
        path.addLine(to: .init(x: 7.5, y: 7.5))
        path.addLine(to: .init(x: 4.5, y: 11))
        path.move(to: .init(x: 8, y: 11))
        path.addLine(to: .init(x: 13, y: 11))
      }.stroke(shellTint, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
        .frame(width: 18, height: 15)
    case .pi:
      Text("Pi").font(.system(size: 10, weight: .black, design: .monospaced)).foregroundStyle(
        .black)
    case .codex: Image(systemName: "hexagon").foregroundStyle(.black)
    case .antigravity:
      Image(systemName: "chevron.up").font(.system(size: 11, weight: .heavy))
        .foregroundStyle(
          LinearGradient(
            colors: [.orange, .green, .blue, .indigo], startPoint: .top, endPoint: .bottom))
    case .python: Image(systemName: "chevron.left.forwardslash.chevron.right")
    case .claude: Image(systemName: "sun.max.fill")
    case .node: Image(systemName: "hexagon.fill")
    case .editor: Image(systemName: "square.and.pencil")
    case .git: Image(systemName: "arrow.triangle.branch")
    case .remote: Image(systemName: "network")
    }
  }

  @ViewBuilder var body: some View {
    let name = slug ?? ProgramArtwork.slug(program: program)
    Group {
      if !(customShell && name == "shell"), let image = ProgramArtwork.image(name) {
        Image(nsImage: image).resizable().interpolation(.high).frame(width: 18, height: 18)
          .frame(width: 18, height: 14)
      } else {
        fallback
      }
    }
    .padding(1).background(.white.opacity(0.82), in: RoundedRectangle(cornerRadius: 4.5))
    .overlay(RoundedRectangle(cornerRadius: 4.5).stroke(.black.opacity(0.22), lineWidth: 0.6))
    .shadow(color: .black.opacity(0.07), radius: 0.8, y: 0.4)
    .accessibilityHidden(true)
  }

  private var fallback: some View {
    glyph.font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
      .frame(width: 18, height: 14)
      .background(
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom),
        in: RoundedRectangle(cornerRadius: 3.6)
      )
  }
}
struct ProgramIcon: View {
  @ObservedObject var ws: Workspace
  let block: Block
  let selected, focused: Bool
  var host: Host?
  var header = false
  var body: some View {
    let slug = (host ?? ws.host).icon(for: block)
    let mode = ws.option("interface.tabs.color")
    let color =
      mode == "always" || selected && (mode == "active_tabs" || mode == "active_panes" && focused)
    let theme = ws.option("interface.tabs.shell_icon_theme")
    let tint =
      theme == "theme_accent"
      ? Color.accentColor : theme == "theme" ? ws.ink : Color(red: 0.48, green: 0.86, blue: 0.53)
    if block.onboarding {
      Image(systemName: "hand.wave").frame(width: 19)
    } else if block.plugin {
      Image(systemName: "puzzlepiece.extension").frame(width: 19)
    } else {
      if header, let glyph = ProgramArtwork.image(slug, glyph: true) {
        Image(nsImage: glyph).renderingMode(.template).resizable().interpolation(.high)
          .scaledToFit().frame(width: 15, height: 15).foregroundStyle(ws.ink)
      } else if header && slug == "shell" {
        Path { path in
          path.move(to: CGPoint(x: 1, y: 2))
          path.addLine(to: CGPoint(x: 5.5, y: 6))
          path.addLine(to: CGPoint(x: 1, y: 10))
          path.move(to: CGPoint(x: 7, y: 10))
          path.addLine(to: CGPoint(x: 13, y: 10))
        }.stroke(ws.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
          .frame(width: 14, height: 12)
      } else {
        AppTile(
          program: block.program, shellTint: tint, slug: slug,
          customShell: theme == "theme_accent" || theme == "theme"
        )
        .saturation(color ? 1 : 0).scaleEffect(header ? 0.84 : 1)
      }
    }
  }
}
struct Status: View {
  let block: Block
  var body: some View {
    Group {
      switch block.state {
      case "working":
        if let p = block.progress {
          ZStack {
            Circle().stroke(.secondary.opacity(0.35), lineWidth: 2)
            Circle().trim(from: 0, to: Double(p) / 100).stroke(Color.accentColor, lineWidth: 2)
              .rotationEffect(.degrees(-90))
          }.frame(width: 11, height: 11)
        } else {
          ProgressView().controlSize(.mini).scaleEffect(0.78)
        }
      case "error": Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
      case "blocked": Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
      case "done": Circle().fill(.green).frame(width: 7, height: 7)
      case "idle": Circle().stroke(.secondary).frame(width: 7, height: 7)
      default: EmptyView()
      }
    }.help(block.message.nonempty ?? block.state.capitalized)
  }
}
struct TabIconStack<Icon: View>: View {
  let count: Int
  @ViewBuilder var icon: (Int) -> Icon
  var body: some View {
    let total = min(max(count, 0), 3)
    if total > 0 {
      ZStack {
        ForEach((0..<total).reversed(), id: \.self) { index in
          icon(index).offset(y: CGFloat(total - 1) * 1.25 - CGFloat(index) * 2.5)
        }
      }.frame(width: 20, height: 22)
    }
  }
}
struct TabRow: View {
  @ObservedObject var ws: Workspace
  let h: Host
  let tab: Tab
  var horizontalBar = false
  var grid: SidebarGrid { horizontalBar ? SidebarGrid() : ws.sidebarGrid }
  var reordering = false
  var lifted = false
  var suppressHover = false
  @State private var hovering = false
  var hover: Bool { hovering && !lifted && !suppressHover }
  var selected: Bool { ws.host === h && ws.tab?.id == tab.id }
  var appearance: some View {
    HStack(spacing: 7 * grid.scale) {
      let icons = tab.iconBlocks
      let maximum = max(0, Int(ws.metric("interface.tabs.count")))
      TabIconStack(count: min(maximum, icons.count)) { index in
        let icon = icons[index]
        ProgramIcon(ws: ws, block: icon, selected: selected, focused: icon.id == tab.focus, host: h)
      }.scaleEffect(grid.scale)
        .frame(
          width: maximum > 0 && !icons.isEmpty ? 20 * grid.scale : nil, height: 22 * grid.scale
        )
        .overlay(alignment: .topTrailing) {
          if ws.unread.contains(tab.id) && !selected {
            Circle().fill(Color.accentColor).frame(width: 7, height: 7)
              .overlay(Circle().stroke(ws.chrome, lineWidth: 1)).offset(x: 1, y: -1)
          }
        }
      Color.clear.frame(height: 22 * grid.scale).overlay(alignment: .leading) {
        (Text(
          ws.enabled("terminal.titles.prefer_generated")
            ? tab.label.nonempty ?? tab.focused?.label.nonempty ?? tab.focused?.program ?? tab.name
            : tab.name
        ).foregroundColor(ws.ink.opacity(selected ? 1 : 0.72))
          + Text(tab.path.isEmpty ? "" : " " + tab.path).foregroundColor(
            ws.ink.opacity(selected ? 0.60 : 0.42)))
          .fixedSize(horizontal: true, vertical: false)
      }.clipped()
    }
    .font(.system(size: grid.font, weight: .medium))
    .lineLimit(1)
    .frame(maxWidth: .infinity, alignment: .leading)
    .mask(
      LinearGradient(
        stops: [.init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
        startPoint: .leading, endPoint: .trailing)
    )
    .padding(
      .trailing, hover || ws.muted.contains(tab.id) || tab.alert != nil ? 17 * grid.scale : 0
    )
    .overlay(alignment: .trailing) {
      if hover {
        Button {
          ws.closeItem(h, tab: tab.id)
        } label: {
          Image(systemName: "xmark").font(.system(size: 10 * grid.scale, weight: .bold)).frame(
            width: 16 * grid.scale, height: 20 * grid.scale)
        }.buttonStyle(.plain).help("Close Tab")
      } else if ws.muted.contains(tab.id) {
        Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary)
      } else if let alert = tab.alert, ws.enabled("notifications.activity.tab_activity"),
        ws.statusEnabled(alert.state, "tabs")
      {
        Status(block: alert)
      }
    }
    .padding(.horizontal, 10).frame(height: grid.row)
    .background {
      if selected || lifted {
        Capsule().fill(ws.selectedTab)
          .shadow(color: .black.opacity(ws.dark ? 0.23 : 0.078), radius: 6, y: 2)
          .overlay(Capsule().stroke(ws.tabStroke.opacity(0.72), lineWidth: 0.6))
          .overlay(Capsule().strokeBorder(.white.opacity(ws.dark ? 0.10 : 0.68), lineWidth: 0.9))
          .overlay {
            if ws.customBackdrop?.highlights == true { EdgeHighlight(radius: grid.row / 2) }
          }
      } else if hover {
        Capsule().fill(ws.ink.opacity(0.05))
      }
    }
  }
  var body: some View {
    appearance.contentShape(Rectangle()).onHover { hovering = $0 }
      .onTapGesture { if !lifted { ws.select(h, tab) } }
      .help(tab.name + " " + tab.path)
      .accessibilityElement(children: .combine).accessibilityLabel(tab.name + " " + tab.path)
      .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
      .contextMenu {
        Button("Rename Tab…") {
          ws.input("Rename Tab", value: tab.label, confirm: "Rename") {
            h.call("session.set_window_label", ["window_id": tab.id, "label": $0])
          }
        }
        Button("New Tab") {
          if let s = h.sessions.first(where: { $0.tabs.contains(where: { $0.id == tab.id }) }) {
            ws.newTab(h, s)
          }
        }
        Button("Move Tab to New Window") { ws.moveToNewWindow(h, tab.id) }
        Menu("Move to Session") {
          ForEach(ws.sidebarSessions(on: h)) { s in
            Button(s.label) {
              h.call("session.transfer_window", ["window_id": tab.id, "to_session_id": s.id])
            }
          }
        }
        Divider()
        Button(ws.muted.contains(tab.id) ? "Unmute Tab" : "Mute Tab") {
          ws.perform("client.tab.mute", ["window_id": tab.id])
        }
        Button(ws.unread.contains(tab.id) ? "Mark as Read" : "Mark as Unread") {
          ws.perform("client.tab.unread", ["window_id": tab.id])
        }
        Button("Close Tab") {
          ws.closeItem(h, tab: tab.id)
        }
      }
      .modifier(SystemTabDrag(enabled: !reordering, id: tab.id))
      .dropDestination(for: String.self) { ids, _ in
        guard let id = ids.first, let session = tab.focused?.session, id != tab.id else {
          return false
        }
        if id.hasPrefix("block:") {
          h.call("saurus.move_to_tab", ["block_id": id, "destination": tab.id])
          return true
        }
        guard id.hasPrefix("window:") else { return false }
        h.call(
          "session.transfer_window",
          ["window_id": id, "to_session_id": session, "before_window_id": tab.id, "focus": true])
        return true
      }
  }
}
struct GroupLine: View {
  let grid: SidebarGrid
  let ink: Color
  let label, icon, plusTitle: String
  let collapsed: Bool
  let toggle, add: () -> Void
  var suppressHover = false
  @State private var hovering = false
  var hover: Bool { hovering && !suppressHover }
  var body: some View {
    HStack(spacing: 6 * grid.scale) {
      if !icon.isEmpty {
        Image(systemName: icon).font(.system(size: 14 * grid.scale, weight: .medium)).frame(
          width: 21 * grid.scale)
      }
      Text(label).font(.system(size: (icon.isEmpty ? 11.5 : 12.5) * grid.scale, weight: .semibold))
        .lineLimit(1)
      Spacer(minLength: 0)
      if hover { IconButton("plus.circle", plusTitle, add) }
      if hover || collapsed {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(
          .system(size: 9 * grid.scale, weight: .bold))
      }
    }
    .padding(.horizontal, 10).frame(height: icon.isEmpty ? grid.row : grid.host)
    .foregroundStyle(ink.opacity(icon.isEmpty ? 0.5 : 0.74))
    .contentShape(Rectangle()).onTapGesture(perform: toggle).onHover { hovering = $0 }
    .accessibilityElement(children: .contain).accessibilityLabel(label)
    .accessibilityAction(named: Text(plusTitle), add)
    .accessibilityAction(
      named: Text((collapsed ? "Expand " : "Collapse ") + (icon.isEmpty ? "Session" : "Host")),
      toggle)
  }
}
struct SidebarUnreadIndicator: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    if !ws.unread.isSubset(of: ws.muted) {
      Circle().fill(Color.accentColor).frame(width: 7, height: 7)
        .overlay(Circle().stroke(ws.chrome, lineWidth: 1))
        .offset(x: -1, y: 1).allowsHitTesting(false)
    }
  }
}

struct Sidebar: View {
  @ObservedObject var ws: Workspace
  @FocusState private var filterFocus: Bool
  @GestureState var tracking = false
  @State var drag: SidebarReorder?
  @State var viewport = SidebarViewport()
  @State var scrollPosition = ScrollPosition(edge: .top)
  @State var dragCancelled = false
  func toggle(_ id: String) { if !ws.collapsed.insert(id).inserted { ws.collapsed.remove(id) } }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 14) {
        Spacer()
        IconButton("sidebar.left", "Hide Sidebar (⌘/)") { ws.showSidebar(false) }
        Menu {
          Button("Command Palette…") { ws.perform("client.palette.toggle") }
          Button("Go to Pane…") { ws.perform("pane.go_to") }
          Button("Switch Session…") { ws.perform("session.switch") }
          Divider()
          Button(ws.activity ? "Show Tabs" : "Show Activity") { ws.activity.toggle() }
          Button("Toggle Tab Style") { ws.perform("client.tab_style.toggle") }
          Button("Terminal Canvas") { ws.perform("canvas.toggle") }
          Divider()
          Button("Settings…") { ws.perform("client.settings") }
        } label: {
          Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).frame(
            width: 24, height: 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More")
        .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
      }.padding(.trailing, 14).padding(.top, 2 * WorkspaceChrome.centerY - SidebarGrid.top).frame(
        height: SidebarGrid.top
      ).background(
        WindowDragArea())
      if ws.filtering {
        HStack(spacing: 5) {
          Image(systemName: "magnifyingglass")
          TextField("Filter Tabs", text: $ws.filter).textFieldStyle(.plain).focused($filterFocus)
            .onAppear { filterFocus = true }
          Button {
            ws.filter = ""
            ws.filtering = false
            ws.focus()
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.buttonStyle(.plain)
        }.padding(6).background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
          .padding(.horizontal, 10)
      }
      if ws.activity {
        HStack {
          Text("Activity").font(.headline)
          Spacer()
          IconButton(
            ws.activityPriority ? "rectangle.stack" : "list.number", "Change Activity Grouping"
          ) { ws.activityPriority.toggle() }
          IconButton("xmark", "Hide Activity") { ws.activity = false }
        }.padding(.horizontal, 15)
      }
      ScrollViewReader { proxy in
        ScrollView {
          // A lazy stack can evict the source session while its row is being
          // dragged. Keep a stable scroll height and gesture owner across groups.
          VStack(alignment: .leading, spacing: ws.sidebarGrid.gap) {
            ForEach(ws.hosts) { h in
              if !ws.hiddenHosts.contains(h.id) {
                if ws.activity && ws.activityPriority { priorities(h) } else { hostSection(h) }
              }
            }
          }.padding(.horizontal, 10)
        }
        .mask {
          VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(
              height: 6)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(
              height: 12)
          }
        }
        .coordinateSpace(name: "sidebarList")
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: SidebarViewport.self) {
          SidebarViewport(visible: $0.visibleRect, height: $0.contentSize.height)
        } action: { old, rect in
          viewport = rect
          if var current = drag {
            current.move(by: current.distance + rect.visible.minY - old.visible.minY)
            drag = current
          }
        }
        .task(id: scrollDirection) { await autoScroll() }
        .onChange(of: tracking) { _, active in
          if !active {
            ws.cancelSidebarDrag = nil
            drag = nil
            dragCancelled = false
          }
        }
        .onDisappear { ws.cancelSidebarDrag = nil }
        .onChange(of: ws.sidebarGrid) { ws.cancelSidebarDrag?() }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
          let size = SidebarGrid.systemSize()
          if ws.systemSidebarSize != size { ws.systemSidebarSize = size }
        }
        .onChange(of: canReorder) { _, allowed in if !allowed { ws.cancelSidebarDrag?() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
          if let window = $0.object as? NSWindow, window === ws.window, drag != nil {
            ws.cancelSidebarDrag?()
          }
        }
        .accessibilityLabel(ws.activity ? "Activity" : "Tabs")
        .scrollIndicators(.hidden)
        .onChange(of: ws.tab?.id) { _, key in if let key { proxy.scrollTo(key) } }
      }
      HStack(spacing: 5) {
        Menu {
          Button("Filter Tabs…") { ws.perform("client.sidebar.filter.focus") }
          Divider()
          ForEach(ws.hosts) { h in
            Button {
              if !ws.hiddenHosts.insert(h.id).inserted { ws.hiddenHosts.remove(h.id) }
            } label: {
              Label(h.label, systemImage: ws.hiddenHosts.contains(h.id) ? "circle" : "checkmark")
            }
          }
          Button("Show All Hosts") { ws.hiddenHosts = [] }
        } label: {
          Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 15))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Filter Hosts")
        Spacer()
        IconButton("rectangle.stack.badge.plus", "New Session (⇧⌘N)") { ws.newSession(ws.host) }
        IconButton("globe", "Add Remote Host") { ws.perform("client.host.add") }
          .overlay(alignment: .bottomLeading) {
            Image(systemName: "plus.circle.fill").font(.system(size: 8))
              .background(ws.chrome, in: Circle()).offset(x: 4, y: -4).allowsHitTesting(false)
          }
      }.padding(.horizontal, 13).frame(height: SidebarGrid.footer)
    }.foregroundStyle(ws.ink)
      .background {
        if ws.customBackdrop == nil && ws.option("interface.appearance.style") != "glass" {
          ws.tabStrip
        }
      }
      .accessibilityElement(children: .contain).accessibilityLabel("Sidebar Tabs")
  }
  @ViewBuilder func priorities(_ h: Host) -> some View {
    ForEach(["blocked", "error", "working", "done", "idle"], id: \.self) { state in
      let tabs = ws.sidebarSessions(on: h).flatMap(\.tabs).filter {
        $0.alert?.state == state
          && (ws.filter.isEmpty || $0.name.localizedCaseInsensitiveContains(ws.filter))
      }
      if !tabs.isEmpty && (state != "idle" || ws.enabled("notifications.activity.idle_in_activity"))
      {
        Text(h.label + " · " + state.capitalized).font(.caption.bold()).foregroundStyle(.secondary)
          .padding(.leading, 10).padding(.top, 8)
        ForEach(tabs) { t in
          TabRow(ws: ws, h: h, tab: t)
          if let message = t.alert?.message.nonempty {
            Text(message).lineLimit(3).font(.caption).foregroundStyle(.secondary).padding(
              .horizontal, 10)
          }
        }
      }
    }
  }
  @ViewBuilder func hostSection(_ h: Host) -> some View {
    GroupLine(
      grid: ws.sidebarGrid, ink: ws.ink,
      label: h.label, icon: h === ws.local ? "laptopcomputer" : h.icon,
      plusTitle: "New Session", collapsed: ws.collapsed.contains(h.id), toggle: { toggle(h.id) },
      add: { ws.newSession(h) }, suppressHover: drag != nil
    )
    .contextMenu {
      Button("New Session") { ws.newSession(h) }.disabled(!h.connected)
      if h !== ws.local {
        HostMenuItems(ws: ws, host: h) {
          ws.hostEditor = HostDraft(
            h.record, sourceHome: h.homeToken.isEmpty ? "" : ws.homeList.endpoint)
        }
      } else if !h.connected && h.bridge == nil {
        Button("Reconnect") { ws.reconnectHost(h) }
      }
    }
    if !ws.collapsed.contains(h.id) {
      if !h.connected {
        Text(h.status).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
          .lineLimit(3)
      }
      ForEach(ws.sidebarSessions(on: h)) { s in
        let matches = s.tabs.filter { t in
          (ws.filter.isEmpty
            || (s.label + " " + t.name + " " + t.path).localizedCaseInsensitiveContains(ws.filter))
            && (!ws.activity
              || (t.alert != nil
                && (t.alert?.state != "idle"
                  || ws.enabled("notifications.activity.idle_in_activity"))))
        }
        if !matches.isEmpty || (!ws.activity && ws.filter.isEmpty) {
          VStack(alignment: .leading, spacing: ws.sidebarGrid.gap) {
            GroupLine(
              grid: ws.sidebarGrid, ink: ws.ink,
              label: s.label, icon: "", plusTitle: "New Tab",
              collapsed: ws.collapsed.contains(s.id),
              toggle: {
                if ws.horizontal, let t = s.tab { ws.select(h, t) } else { toggle(s.id) }
              }, add: { ws.newTab(h, s) }, suppressHover: drag != nil
            )
            .simultaneousGesture(
              reorder(h, s.id, group: true), including: canReorder ? .all : .subviews
            )
            .modifier(shift(h, s.id, group: false))
            .contextMenu {
              Button("New Tab") { ws.newTab(h, s) }
              Button("Rename Session…") {
                ws.input("Rename Session", value: s.label, confirm: "Rename") {
                  h.call("session.set_label", ["session_id": s.id, "label": $0])
                }
              }
              Button("Collapse Others") {
                ws.collapsed = Set(h.sessions.filter { $0.id != s.id }.map(\.id))
              }
              Divider()
              Button("Close Session") {
                ws.closeItem(h, session: s.id)
              }
            }
            .dropDestination(for: String.self) { v, _ in
              guard let id = v.first, id.hasPrefix("window:"),
                h.sessions.contains(where: {
                  $0.id != s.id && $0.tabs.contains(where: { $0.id == id })
                })
              else { return false }
              h.call("session.transfer_window", ["window_id": id, "to_session_id": s.id])
              return true
            }
            if (!ws.horizontal || ws.activity)
              && (!ws.collapsed.contains(s.id) || !ws.filter.isEmpty)
            {
              ForEach(matches) { tab in
                TabRow(
                  ws: ws, h: h, tab: tab, reordering: canReorder, lifted: dragging(h, tab.id),
                  suppressHover: drag != nil
                )
                .simultaneousGesture(
                  reorder(h, tab.id, group: false), including: canReorder ? .all : .subviews
                )
                .modifier(shift(h, tab.id, group: false))
                .id(tab.id)
                if ws.activity, let a = tab.alert {
                  Text(a.message.nonempty ?? a.state.capitalized).lineLimit(3).font(.caption)
                    .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 5)
                }
              }
            }
          }
          .background {
            if dragging(h, s.id) {
              RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.regularMaterial).overlay(
                  ws.chrome.opacity(0.45), in: RoundedRectangle(cornerRadius: 18)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.35), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.21), radius: 11, y: 4)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .padding(-4)
            }
          }
          .modifier(shift(h, s.id, group: true))
          .zIndex(drag?.host == h.id && drag?.origin.session == s.id ? 1 : 0)
        }
      }
    }
  }
}
