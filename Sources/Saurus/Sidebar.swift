import SwiftUI

struct AppTile: View {
  let program: String
  var shellTint = Color(red: 0.48, green: 0.86, blue: 0.53)
  var body: some View {
    let name = program.lowercased()
    let python = name.contains("python") || name.contains("uvicorn")
    let node = ["node", "npm", "bun"].contains(name)
    let tint: Color =
      python ? .blue : node ? .green : name.contains("claude") ? .orange : Color(white: 0.24)
    Group {
      if python || node {
        Image(systemName: python ? "chevron.left.forwardslash.chevron.right" : "hexagon.fill")
      } else {
        Text(">_").font(.system(size: 10, weight: .bold, design: .monospaced)).kerning(-1)
      }
    }
    .font(.system(size: 9, weight: .bold)).foregroundStyle(
      python || node ? .white : shellTint
    )
    .frame(width: 19, height: 16)
    .background(
      LinearGradient(colors: [tint, tint.opacity(0.38)], startPoint: .top, endPoint: .bottom),
      in: RoundedRectangle(cornerRadius: 4)
    )
    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.17), lineWidth: 0.6))
  }
}
struct ProgramIcon: View {
  @ObservedObject var ws: Workspace
  let block: Block
  let selected, focused: Bool
  var body: some View {
    let mode = ws.option("interface.tabs.color")
    let color =
      mode == "always" || selected && (mode == "active_tabs" || mode == "active_panes" && focused)
    let theme = ws.option("interface.tabs.shell_icon_theme")
    let tint =
      theme == "theme_accent"
      ? Color.accentColor : theme == "theme" ? ws.ink : Color(red: 0.48, green: 0.86, blue: 0.53)
    if block.onboarding {
      Image(systemName: "hand.wave").frame(width: 19)
    } else {
      AppTile(program: block.program, shellTint: tint).saturation(color ? 1 : 0)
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
struct TabRow: View {
  @ObservedObject var ws: Workspace
  let h: Host
  let tab: Tab
  @State private var hover = false
  var selected: Bool { ws.host === h && ws.tab?.id == tab.id }
  var body: some View {
    HStack(spacing: 7) {
      let icons = [tab.focused].compactMap { $0 } + tab.blocks.filter { $0.id != tab.focus }
      let maximum = max(0, Int(ws.metric("interface.tabs.count")))
      if maximum > 0 {
        HStack(spacing: -4) {
          ForEach(icons.prefix(maximum)) { icon in
            ProgramIcon(ws: ws, block: icon, selected: selected, focused: icon.id == tab.focus)
          }
        }
      }
      Text(
        ws.enabled("terminal.titles.prefer_generated")
          ? tab.label.nonempty ?? tab.focused?.label.nonempty ?? tab.focused?.program ?? tab.name
          : tab.name
      ).foregroundColor(ws.ink.opacity(selected ? 1 : 0.78))
        + Text(tab.path.isEmpty ? "" : " " + tab.path).foregroundColor(ws.ink.opacity(0.42))
    }
    .font(.system(size: ws.metric("interface.window.sidebar_text_size"), weight: .medium))
    .lineLimit(1)
    .frame(maxWidth: .infinity, alignment: .leading)
    .mask(
      LinearGradient(
        stops: [.init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
        startPoint: .leading, endPoint: .trailing)
    )
    .padding(.trailing, hover || selected || tab.alert != nil ? 17 : 0)
    .overlay(alignment: .trailing) {
      if hover {
        Button {
          h.call(
            "session.close_window",
            ["window_id": tab.id, "undo": true, "keep_session": ws.keepsEmptySession])
        } label: {
          Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(
            width: 16, height: 20)
        }.buttonStyle(.plain).help("Close Tab")
      } else if ws.muted.contains(tab.id) {
        Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary)
      } else if let alert = tab.alert, ws.enabled("notifications.activity.tab_activity"),
        ws.statusEnabled(alert.state, "tabs")
      {
        Status(block: alert)
      } else if ws.unread.contains(tab.id) {
        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
      } else if selected {
        Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundStyle(
          .secondary)
      }
    }
    .padding(.horizontal, 10).frame(height: 30)
    .background {
      if selected {
        Capsule().fill(
          LinearGradient(
            colors: [.primary.opacity(0.17), .primary.opacity(0.065)], startPoint: .top,
            endPoint: .bottom)
        )
        .overlay(Capsule().stroke(.primary.opacity(0.12), lineWidth: 0.5))
      } else if hover {
        Capsule().fill(.primary.opacity(0.065))
      }
    }
    .contentShape(Rectangle()).onHover { hover = $0 }
    .onTapGesture { ws.select(h, tab) }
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
        ForEach(h.sessions) { s in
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
        h.call(
          "session.close_window",
          ["window_id": tab.id, "undo": true, "keep_session": ws.keepsEmptySession])
      }
    }
    .draggable(tab.id)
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
  let label, icon, plusTitle: String
  let collapsed: Bool
  let toggle, add: () -> Void
  @State private var hover = false
  var body: some View {
    HStack(spacing: 6) {
      if !icon.isEmpty {
        Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: 21)
      }
      Text(label).font(.system(size: icon.isEmpty ? 11.5 : 12.5, weight: .semibold)).lineLimit(1)
      Spacer(minLength: 0)
      if hover { IconButton("plus", plusTitle, add) }
      if hover || collapsed {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(
          .system(size: 9, weight: .bold))
      }
    }
    .padding(.horizontal, 10).frame(height: icon.isEmpty ? 26 : 28)
    .foregroundStyle(.primary.opacity(icon.isEmpty ? 0.47 : 0.67))
    .contentShape(Rectangle()).onTapGesture(perform: toggle).onHover { hover = $0 }
    .accessibilityElement(children: .contain)
  }
}
struct Sidebar: View {
  @ObservedObject var ws: Workspace
  @FocusState private var filterFocus: Bool
  func toggle(_ id: String) { if !ws.collapsed.insert(id).inserted { ws.collapsed.remove(id) } }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 9) {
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
      }.padding(.trailing, 14).padding(.top, 5).frame(height: 45).background(WindowDragArea())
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
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(ws.hosts) { h in
              if !ws.hiddenHosts.contains(h.id) {
                if ws.activity && ws.activityPriority { priorities(h) } else { hostSection(h) }
              }
            }
          }.padding(.horizontal, 10)
        }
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
        IconButton("rectangle.stack.badge.plus", "New Session (⌘N)") { ws.newSession(ws.host) }
        IconButton("globe", "Add Remote Host") { ws.perform("client.host.add") }
      }.padding(.horizontal, 13).frame(height: 49)
    }
  }
  @ViewBuilder func priorities(_ h: Host) -> some View {
    ForEach(["blocked", "error", "working", "done", "idle"], id: \.self) { state in
      let tabs = h.sessions.flatMap(\.tabs).filter {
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
      label: h.label, icon: h === ws.local ? "laptopcomputer" : "desktopcomputer",
      plusTitle: "New Session", collapsed: ws.collapsed.contains(h.id), toggle: { toggle(h.id) },
      add: { ws.newSession(h) }
    )
    .contextMenu {
      Button("New Session") { ws.newSession(h) }
      Button("Reconnect") { ws.connect(h) }
      if h !== ws.local {
        Button("Remove Host") { ws.local.call("hosts.remove", ["host_id": h.id]) }
      }
    }
    if !ws.collapsed.contains(h.id) {
      if !h.connected {
        Text(h.status).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
          .lineLimit(3)
      }
      ForEach(h.sessions) { s in
        let matches = s.tabs.filter { t in
          (ws.filter.isEmpty
            || (s.label + " " + t.name + " " + t.path).localizedCaseInsensitiveContains(ws.filter))
            && (!ws.activity
              || (t.alert != nil
                && (t.alert?.state != "idle"
                  || ws.enabled("notifications.activity.idle_in_activity"))))
        }
        if !matches.isEmpty || (!ws.activity && ws.filter.isEmpty) {
          GroupLine(
            label: s.label, icon: "", plusTitle: "New Tab", collapsed: ws.collapsed.contains(s.id),
            toggle: {
              if ws.horizontal, let t = s.tab { ws.select(h, t) } else { toggle(s.id) }
            }, add: { ws.newTab(h, s) }
          )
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
              h.call("session.destroy", ["session_id": s.id, "undo": true])
            }
          }
          .dropDestination(for: String.self) { v, _ in
            guard let id = v.first else { return false }
            h.call("session.transfer_window", ["window_id": id, "to_session_id": s.id])
            return true
          }
          if (!ws.horizontal || ws.activity) && (!ws.collapsed.contains(s.id) || !ws.filter.isEmpty)
          {
            ForEach(matches) { tab in
              TabRow(ws: ws, h: h, tab: tab).id(tab.id)
              if ws.activity, let a = tab.alert {
                Text(a.message.nonempty ?? a.state.capitalized).lineLimit(3).font(.caption)
                  .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 5)
              }
            }
          }
        }
      }
    }
  }
}
