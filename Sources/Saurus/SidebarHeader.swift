import SwiftUI

enum SidebarHeaderLayout {
  case compact, medium, full

  init(width: CGFloat) {
    if width >= 228 { self = .full }
    else if width >= 197 { self = .medium }
    else { self = .compact }
  }

  var trailingWidth: CGFloat {
    switch self {
    case .compact: 34
    case .medium: 66
    case .full: 95
    }
  }
}

struct SidebarHeader: View {
  @ObservedObject var ws: Workspace

  @ViewBuilder private var commands: some View {
    Button("Command Palette…") { ws.perform("client.palette.toggle") }
    Button("Go to Pane…") { ws.perform("pane.go_to") }
    Button("Switch Session…") { ws.perform("session.switch") }
    Button("New Tab") { ws.perform("client.tab.new") }
    Divider()
    Button(ws.showsActivity ? "Show Tabs" : "Show Activity") { ws.toggleActivity() }
    Button("Toggle Tab Style") { ws.perform("client.tab_style.toggle") }
    Button("Terminal Canvas") { ws.perform("canvas.toggle") }
    Divider()
    Button("Settings…") { ws.perform("client.settings") }
  }

  private var toggle: some View {
    IconButton(ws.sidebarOnRight ? "sidebar.right" : "sidebar.left",
               ws.shortcutHelp("Hide Sidebar", "client.sidebar.toggle")) {
      ws.showSidebar(false)
    }
  }

  private var activity: some View {
    IconButton(
      "eye",
      ws.shortcutHelp(
        ws.showsActivity ? "Show Tabs" : "Show Activity", "client.sidebar.activity.toggle")
    ) {
      ws.toggleActivity()
    }
    .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
  }

  private var palette: some View {
    IconButton("command", ws.shortcutHelp("Command Palette", "client.palette.toggle")) {
      ws.perform("client.palette.toggle")
    }
    .contextMenu { commands }
  }

  private var add: some View {
    IconButton("plus", ws.shortcutHelp("New Tab", "client.tab.new")) {
      ws.perform("client.tab.new")
    }
  }

  var body: some View {
    GeometryReader { geometry in
      let layout = SidebarHeaderLayout(width: geometry.size.width)
      HStack(spacing: 0) {
        if ws.sidebarOnRight {
          HStack(spacing: 6) {
            add
            palette
            activity
          }.padding(.leading, 11)
          Spacer(minLength: 0)
          toggle.padding(.trailing, 13)
        } else {
          toggle.padding(.leading, WorkspaceChrome.toggleX - 12)
          Spacer(minLength: 0)
          HStack(spacing: 5) {
            if layout == .full {
              activity
              palette
            } else {
              Menu { commands } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold))
                  .frame(width: 24, height: 24)
              }
              .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
              .frame(width: 24, height: 24).help("More").accessibilityLabel("More")
              .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
            }
            if layout != .compact { add }
          }.frame(width: layout.trailingWidth, alignment: .leading)
        }
      }
      .padding(.top, 2 * WorkspaceChrome.centerY - SidebarGrid.top)
      .frame(width: geometry.size.width, height: SidebarGrid.top)
    }
    .frame(height: SidebarGrid.top)
    .background(WindowDragArea())
  }
}
