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
  let dark: Bool
  private var width: CGFloat { dark ? 20 : 18 }
  private var height: CGFloat { dark ? 16 : 14 }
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
    let tile = Group {
      if let image = ProgramArtwork.nativeGlyph(name), let palette = ProgramArtwork.colors[name] {
        nativeTile(image, name, palette)
      } else if !(customShell && name == "shell"), let image = ProgramArtwork.image(name) {
        Image(nsImage: image).resizable().interpolation(.high).frame(width: width, height: width)
          .frame(width: width, height: height)
      } else {
        fallback
      }
    }.accessibilityHidden(true)
    if dark {
      tile
    } else {
      let rim = RoundedRectangle(cornerRadius: 5.25, style: .continuous)
      tile.padding(1)
        .background(rim.fill(.white))
        .overlay(rim.inset(by: -0.25).stroke(.black.opacity(0.12), lineWidth: 0.5))
        .compositingGroup()
        .shadow(color: .black.opacity(0.18), radius: 0.55)
    }
  }

  private func nativeTile(_ image: NSImage, _ name: String, _ palette: ProgramArtwork.Palette)
    -> some View
  {
    let shape = RoundedRectangle(cornerRadius: height * (dark ? 0.335 : 0.30), style: .continuous)
      .inset(by: dark ? 0.14 : -0.16)
    let mark = Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
    let tint = name == "shell" && customShell ? shellTint : Color(terminalHex: palette.ink)
    return ZStack {
      shape.fill(ProgramTilePaint.backgrounds[name] ?? AnyShapeStyle(Color(terminalHex: palette.base)))
      shape.fill(
        LinearGradient(stops: [
          .init(color: .white.opacity(0.24), location: 0),
          .init(color: .white.opacity(0.14), location: 0.22),
          .init(color: .white.opacity(0.01), location: 0.52),
          .init(color: .black.opacity(0.005), location: 0.77),
          .init(color: .black.opacity(dark ? 0.07 : 0.035), location: 1),
        ], startPoint: .top, endPoint: .bottom))
      // A fine highlight on the top edge, inside the colored tile.
      shape.inset(by: 0.75).strokeBorder(
        LinearGradient(colors: [.white.opacity(0.24), .clear],
                       startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.2)), lineWidth: 0.75)
      if !dark {
        shape.strokeBorder(.black.opacity(0.14), lineWidth: 0.9)
      }
      ZStack {
        if let base = ProgramTilePaint.silhouettes[name],
          let silhouette = ProgramArtwork.nativeGlyph(name, silhouette: true)
        {
          Color(terminalHex: base).mask(
            Image(nsImage: silhouette).resizable().interpolation(.high).scaledToFit())
        }
        Rectangle().fill(ProgramTilePaint.foregrounds[name] ?? AnyShapeStyle(tint)).mask(mark)
      }
      // The original symbols have their own optical insets.
      // Keep the mark on whole pixels as the light rim comes and goes.
      .frame(width: ProgramArtwork.markSize, height: ProgramArtwork.markSize)
    }
    .frame(width: width, height: height)
  }

  private var fallback: some View {
    glyph.font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
      .frame(width: width, height: height)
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
      Image(systemName: block.methodSymbol).frame(width: 19)
    } else {
      if header, let glyph = ProgramArtwork.image(slug, glyph: true) {
        Image(nsImage: glyph).renderingMode(.template).resizable().interpolation(.high)
          .scaledToFit().frame(width: 14, height: 14).foregroundStyle(ws.ink)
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
          program: block.program, dark: ws.dark, shellTint: tint, slug: slug,
          customShell: theme == "theme_accent" || theme == "theme"
        )
        .saturation(color ? 1 : 0).scaleEffect(header ? 0.84 : 1)
      }
    }
  }
}
struct ProgramIndicator: View {
  static func completionColor(dark: Bool) -> Color {
    Color(terminalHex: dark ? "91a7bd" : "669ad1")
  }

  let reason: UnreadReason
  let dark: Bool
  let background: Color
  var scale: CGFloat = 1

  private var color: Color {
    switch reason {
    case .program("done"): return Self.completionColor(dark: dark)
    case .program("blocked"): return .orange
    case .program("error"): return .red
    default: return .accentColor
    }
  }
  private var label: String {
    switch reason {
    case .program("done"): return "Finished"
    case .program(let state): return state.capitalized
    case .manual: return "Unread"
    }
  }

  var body: some View {
    let done = reason == .program("done")
    Circle()
      .fill(color)
      .frame(width: 7 * scale, height: 7 * scale)
      .overlay(Circle().stroke(background, lineWidth: scale))
      .offset(x: scale, y: done ? 0 : -scale)
      .accessibilityLabel(label)
      .allowsHitTesting(false)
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
      case "idle": Circle().stroke(.secondary).frame(width: 7, height: 7)
      default: EmptyView()
      }
    }.help(block.message.nonempty ?? block.state.capitalized)
  }
}
struct TabIconStack<Icon: View>: View {
  let count: Int
  var horizontal = false
  @ViewBuilder var icon: (Int) -> Icon
  var body: some View {
    let total = min(max(count, 0), 3)
    if total > 0 {
      ZStack {
        ForEach((0..<total).reversed(), id: \.self) { index in
          let step = CGFloat(index) - CGFloat(total - 1) / 2
          icon(index)
            .compositingGroup()
            .shadow(color: index + 1 < total ? .black.opacity(0.28) : .clear, radius: 0.65, y: -0.5)
            .offset(x: horizontal ? step * 6 : 0, y: -step * (horizontal ? 1 : 3))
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
  @State private var overClose = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var hover: Bool { hovering && !lifted && !suppressHover }
  var selected: Bool {
    ws.host === h && (ws.tab?.id == tab.id || ws.rangeIncluding(h, tab.id) != nil)
  }
  var title: TerminalTitle { ws.displayTitle(tab) }
  var appearance: some View {
    let indicator = ws.tabIndicator(h, tab)
    let trailing = ws.trailingActivity(h, tab)
    let animate = !lifted && !reordering && ws.animatedAttention(trailing, on: h, reduceMotion: reduceMotion)
    let icons = tab.iconBlocks
    let count = min(max(0, Int(ws.metric("interface.tabs.count"))), icons.count)
    let compactSidebar = !horizontalBar && ws.compactPanes
    // In the strip, reserve space for exposed tiles. Sidebar labels always
    // align regardless of how many panes are on the stack.
    let stackWidth: CGFloat = max(20, 19 + 6 * CGFloat(count - 1))
    let iconWidth = horizontalBar ? stackWidth + (ws.compactPanes ? 0 : 4) : grid.iconWidth
    return HStack(spacing: horizontalBar ? 8 : compactSidebar ? 5 : 7) {
      TabIconStack(count: count, horizontal: horizontalBar) { index in
        let icon = icons[index]
        ProgramIcon(ws: ws, block: icon, selected: selected, focused: icon.id == tab.focus, host: h)
      }.scaleEffect(grid.iconWidth / 20)
        .offset(x: horizontalBar && ws.compactPanes ? 2 : 0)
        .modifier(AttentionBounce(enabled: animate, scale: grid.scale))
        .frame(
          width: count > 0 ? iconWidth : indicator == nil ? nil : 8 * grid.scale,
          height: 22 * grid.scale
        )
        .overlay(alignment: count > 0 ? .topTrailing : .center) {
          if let indicator {
            ProgramIndicator(reason: indicator, dark: ws.dark,
                             background: selected ? ws.selectedTab : ws.tabStrip, scale: grid.scale)
          }
        }
      Color.clear.frame(height: 22 * grid.scale).overlay(alignment: .leading) {
        if animate, let message = trailing?.message.nonempty {
          ActivityMessage(text: message, animate: true)
            .foregroundStyle(ws.ink.opacity(selected ? 1 : 0.86))
            .accessibilityHint(title.name)
        } else {
          (Text(title.name).foregroundColor(ws.ink.opacity(selected ? 1 : 0.70))
            + Text(title.path.isEmpty ? "" : " " + title.path).foregroundColor(
              ws.ink.opacity(selected ? 0.60 : 0.42)))
            .fixedSize(horizontal: true, vertical: false)
        }
      }.clipped().offset(y: -1).padding(.leading, count == 0 && indicator == nil ? 4 : 0)
    }
    .font(.system(size: grid.font))
    .lineLimit(1)
    .frame(maxWidth: .infinity, alignment: .leading)
    .mask(
      LinearGradient(
        stops: [.init(color: .black, location: animate ? 0.96 : 0.75), .init(color: .clear, location: 1)],
        startPoint: .leading, endPoint: .trailing)
    )
    .padding(
      .trailing, hover || ws.isMuted(tab.id, on: h) || trailing != nil ? 17 * grid.scale : 0
    )
    .overlay(alignment: .trailing) {
      if hover {
        Button {
          ws.closeTabs(h, including: tab.id)
        } label: {
          Image(systemName: "xmark").font(.system(size: 10 * grid.scale, weight: .bold))
            .foregroundStyle(ws.ink.opacity(0.72))
            .frame(width: 16 * grid.scale, height: 20 * grid.scale)
        }.buttonStyle(.plain)
          .onHover { overClose = $0 }.onDisappear { overClose = false }
          .help(ws.rangeIncluding(h, tab.id) == nil ? "Close Tab" : "Close Selected Tabs")
      } else if ws.isMuted(tab.id, on: h) {
        Image(systemName: "speaker.slash.fill").font(.caption2).foregroundStyle(.secondary)
      } else if let trailing {
        Status(block: trailing)
      }
    }
    .padding(.leading, compactSidebar ? 8 : 10).padding(.trailing, 10)
    .frame(height: horizontalBar ? ws.tabHeight : grid.row)
    .background {
      if selected || lifted {
        Capsule().fill(ws.selectedTab)
          .shadow(color: .black.opacity(ws.dark ? 0.04 : 0.078), radius: 6, y: 2)
          .overlay {
            if ws.dark {
              Capsule().stroke(.black.opacity(0.38), lineWidth: 0.6)
            } else {
              Capsule().stroke(ws.tabStroke.opacity(0.72), lineWidth: 0.6)
              Capsule().strokeBorder(.white.opacity(0.68), lineWidth: 0.9)
            }
          }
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
      .gesture(
        TapGesture().modifiers(.shift).exclusively(before: TapGesture())
          .onEnded { gesture in
            guard !lifted else { return }
            switch gesture {
            case .first: ws.extendSelection(h, through: tab)
            case .second: ws.select(h, tab)
            }
          }
      )
      .background {
        if hover && !overClose && (horizontalBar || ws.sidebar && ws.sidebarPreview == nil) {
          TabTooltipAnchor(ws: ws, hover: ws.tabTooltip, host: h, tab: tab, horizontal: horizontalBar)
        }
      }
      .closeAnchor(
        ws, h, .tab(tab.id),
        edge: horizontalBar ? (ws.bottomToolbar ? .top : .bottom)
          : (ws.sidebarOnRight ? .leading : .trailing))
      .accessibilityElement(children: .combine).accessibilityLabel(title.text)
      .accessibilityValue(tab.alert.map { $0.message.nonempty ?? $0.state } ?? "")
      .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
      .contextMenu {
        if let range = ws.rangeIncluding(h, tab.id) {
          SelectedTabsMenu(ws: ws, range: range)
        } else {
          let source = ws.tabSession(tab.id, on: h)
          Button("Rename Tab…") {
            ws.rename(.tab(tab.id), on: h)
          }
          if let source {
            CopySessionLink(ws: ws, link: SessionLink(session: source.id, window: tab.id))
          }
          Divider()
          Button(ws.isMuted(tab.id, on: h) ? "Unmute Tab" : "Mute Tab") {
            ws.muteTabs([tab.id], on: h, muted: !ws.isMuted(tab.id, on: h))
          }
          Button(ws.tabUnread(h, tab) ? "Mark as Read" : "Mark as Unread") {
            ws.markTab(h, tab)
          }
          Divider()
          Button(horizontalBar ? "Move Tab Left" : "Move Tab Up") {
            ws.stepTab(tab.id, on: h, forward: false)
          }.disabled(source?.adjacentMove(tab.id, forward: false) == nil)
          Button(horizontalBar ? "Move Tab Right" : "Move Tab Down") {
            ws.stepTab(tab.id, on: h, forward: true)
          }.disabled(source?.adjacentMove(tab.id, forward: true) == nil)
          let destinations = ws.sidebarSessions(on: h).filter { $0.id != source?.id }
          Menu("Move to Session") {
            ForEach(destinations) { session in
              Button(session.label) { ws.transferTab(tab.id, on: h, to: session.id) }
            }
          }.disabled(destinations.isEmpty)
          Divider()
          Button("Close Tab") {
            ws.closeItem(h, tab: tab.id)
          }
        }
      }
      .modifier(SystemTabDrag(enabled: !reordering, id: tab.id))
      .dropDestination(for: String.self) { ids, _ in
        guard let id = ids.first, let session = tab.focused?.session, id != tab.id else {
          return false
        }
        if id.hasPrefix("block:") {
          h.openTab("saurus.move_to_tab", ["block_id": id, "destination": tab.id])
          return true
        }
        guard id.hasPrefix("window:") else { return false }
        if let range = ws.rangeIncluding(h, id) {
          guard !range.ids.contains(tab.id) else { return false }
          ws.moveRange(range, to: session, before: tab.id)
          return true
        }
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
  let toggle: () -> Void
  let add: (() -> Void)?
  var suppressHover = false
  @State private var hovering = false
  var hover: Bool { hovering && !suppressHover }
  var body: some View {
    HStack(spacing: 6 * grid.scale) {
      if !icon.isEmpty {
        Image(systemName: icon).font(.system(size: 11.5 * grid.scale, weight: .medium))
          .frame(width: 16 * grid.scale)
          .padding(.trailing, 6 * grid.scale).padding(.top, grid.hostLabelInset)
      }
      Text(label).font(.system(size: (icon.isEmpty ? 11.5 : 12.5) * grid.scale, weight: .semibold))
        .lineLimit(1)
        .padding(.top, icon.isEmpty ? 0 : grid.hostLabelInset)
      Spacer(minLength: 0)
      if hover, let add { IconButton("plus.circle", plusTitle, add) }
      if hover || collapsed {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(
          .system(size: 9 * grid.scale, weight: .bold))
      }
    }
    .padding(.horizontal, 10).frame(height: icon.isEmpty ? grid.heading : grid.host)
    .foregroundStyle(ink.opacity(icon.isEmpty ? 0.5 : 0.70))
    .contentShape(Rectangle()).onTapGesture(perform: toggle).onHover { hovering = $0 }
    .accessibilityElement(children: .contain).accessibilityLabel(label)
    .accessibilityActions {
      if let add { Button(plusTitle, action: add) }
    }
    .accessibilityAction(
      named: Text((collapsed ? "Expand " : "Collapse ") + (icon.isEmpty ? "Session" : "Host")),
      toggle)
  }
}
struct SidebarUnreadIndicator: View {
  @ObservedObject var ws: Workspace
  var offset = CGSize(width: -1, height: 1)
  var body: some View {
    if ws.attentionCount() > 0 {
      let blue = ProgramIndicator.completionColor(dark: ws.dark)
      Circle().fill(blue)
        .overlay(Circle().fill(LinearGradient(
          colors: [.white.opacity(0.16), .black.opacity(0.10)], startPoint: .top, endPoint: .bottom)))
        .overlay(Circle().strokeBorder(LinearGradient(
          colors: [.white.opacity(0.45), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
          lineWidth: 1))
        .frame(width: 7, height: 7)
        .background(Circle().fill(ws.chrome).padding(-1))
        .offset(offset).allowsHitTesting(false)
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
  @State var showDisconnected = false
  @State private var scrolling = false
  func toggle(_ id: String) { if !ws.collapsed.insert(id).inserted { ws.collapsed.remove(id) } }
  var body: some View {
    VStack(spacing: 0) {
      // In a full-size title bar the scroll view extends its native hit area
      // to the top of the window, even above the first visible row.
      SidebarHeader(ws: ws).zIndex(1)
      if ws.filtering {
        HStack(spacing: 5) {
          Image(systemName: "magnifyingglass")
          TextField("Filter Tabs", text: $ws.filter).textFieldStyle(.plain).focused($filterFocus)
            .onAppear { filterFocus = true }
            .onChange(of: ws.filterFocusRequest) { filterFocus = true }
          Button {
            ws.endTabFilter()
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.buttonStyle(.plain)
        }.padding(6).background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
          .padding(.horizontal, 10)
      }
      if ws.activity && !ws.sidebarOnRight && SidebarHeaderLayout(width: ws.width) != .full {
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
            hostList(SidebarHosts(ws))
          }.padding(.horizontal, 10)
        }
        .mask {
          if ws.scrollerStyle == .legacy {
            Rectangle()
          } else {
            VStack(spacing: 0) {
              LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(
                height: 6)
              Rectangle()
              LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(
                height: 12)
            }
          }
        }
        .coordinateSpace(name: "sidebarList")
        .onScrollPhaseChange { _, phase in scrolling = phase.isScrolling }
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
        .onChange(of: ws.hostFilter) { ws.cancelSidebarDrag?() }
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
        .scrollIndicators(.automatic, axes: .vertical)
        .onChange(of: ws.tab?.id) { _, key in
          if !ws.activity, let key { proxy.scrollTo(key) }
        }
        .onChange(of: ws.activity ? ws.block?.id : nil) { _, key in
          if let key { proxy.scrollTo(PaneAddress(host: ws.host.id, block: key), anchor: .center) }
          else if let tab = ws.tab { proxy.scrollTo(tab.id, anchor: .center) }
        }
      }
      let history = ws.showsHistoryButtons && !ws.horizontal
      HStack(spacing: history ? 2 : 5) {
        SidebarFilterButton(ws: ws)
        if history { HistoryButtons(ws: ws) }
        Spacer(minLength: 0)
        IconButton("rectangle.stack.badge.plus", ws.shortcutHelp("New Session", "session.new")) {
          ws.newSession(ws.host)
        }
        IconButton("globe", "Add Remote Host") { ws.perform("client.host.add") }
          .overlay(alignment: .bottomLeading) {
            Image(systemName: "plus.circle.fill").font(.system(size: 8))
              .background(ws.tabStrip, in: Circle()).offset(x: 4, y: -4).allowsHitTesting(false)
          }
      }.padding(.horizontal, history ? 10 : 13).frame(height: SidebarGrid.footer)
    }.foregroundStyle(ws.ink)
      .modifier(NavigationOpacity())
      .accessibilityElement(children: .contain).accessibilityLabel("Sidebar Tabs")
  }
  @ViewBuilder func hostSection(_ section: SidebarHosts.Section, separated: Bool) -> some View {
    let h = section.host
    let sessions = section.sessions
    // A filter can leave one visible machine in a multi-host workspace.
    // Only omit the heading when This Mac really is the sole server.
    let showHost = h !== ws.local || !h.connected || ws.hosts.count > 1
    let collapsed = showHost && ws.collapsed.contains(h.id) && ws.filter.isEmpty
    if showHost {
      GroupLine(
        grid: ws.sidebarGrid, ink: ws.ink,
        label: h.label, icon: h === ws.local ? "laptopcomputer" : h.icon,
        plusTitle: "New Session", collapsed: collapsed,
        toggle: { toggle(h.id) },
        add: h.connected ? { ws.newSession(h) } : nil, suppressHover: drag != nil || scrolling
      )
      .contextMenu { hostCommands(h) }
      .padding(.top, separated ? ws.sidebarGrid.hostSpacing : 0)
    }
    if !collapsed {
      hostStatus(h, empty: sessions.isEmpty)
      ForEach(sessions) { s in
        VStack(alignment: .leading, spacing: ws.sidebarGrid.gap) {
          GroupLine(
            grid: ws.sidebarGrid, ink: ws.ink,
            label: s.label, icon: "", plusTitle: "New Tab",
            collapsed: ws.collapsed.contains(s.id) && ws.filter.isEmpty,
            toggle: {
              if !ws.horizontal { toggle(s.id) }
              else if let t = s.tab { ws.select(h, t) }
              else { ws.selectEmptySession(h, s) }
            }, add: { ws.newTab(h, s) }, suppressHover: drag != nil || scrolling
          )
          .simultaneousGesture(
            reorder(h, s.id, group: true), including: canReorder ? .all : .subviews
          )
          .modifier(shift(h, s.id, group: false))
          .closeAnchor(ws, h, .session(s.id), edge: ws.sidebarOnRight ? .leading : .trailing)
          .contextMenu {
            Button("New Tab") { ws.newTab(h, s) }
            Button("Rename Session…") {
              ws.rename(.session(s.id), on: h)
            }
            CopySessionLink(ws: ws, link: SessionLink(session: s.id))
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
            if let range = ws.rangeIncluding(h, id) {
              ws.moveRange(range, to: s.id)
            } else {
              h.call("session.transfer_window", ["window_id": id, "to_session_id": s.id])
            }
            return true
          }
          if !ws.horizontal
            && (!ws.collapsed.contains(s.id) || !ws.filter.isEmpty)
          {
            if s.tabs.isEmpty {
              Button {
                ws.newTab(h, s)
              } label: {
                HStack(spacing: 7) {
                  Image(systemName: "plus").frame(width: ws.sidebarGrid.iconWidth)
                  Text("New Tab")
                }
                .font(.system(size: ws.sidebarGrid.font, weight: .medium))
                .foregroundStyle(ws.ink.opacity(0.7)).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: ws.sidebarGrid.row).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityLabel("New Tab in \(s.label)")
            }
            ForEach(s.tabs) { tab in
              TabRow(
                ws: ws, h: h, tab: tab, reordering: canReorder, lifted: dragging(h, tab.id),
                suppressHover: drag != nil || scrolling
              )
              .simultaneousGesture(
                reorder(h, tab.id, group: false), including: canReorder ? .all : .subviews
              )
              .modifier(shift(h, tab.id, group: false))
              .id(tab.id)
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
