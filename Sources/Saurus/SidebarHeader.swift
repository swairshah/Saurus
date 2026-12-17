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
    case .compact: 38
    case .medium: 68
    case .full: 98
    }
  }
}

// Give AppKit a real button and anchor in the draggable title bar. The
// overflow only lists controls that didn't fit at the current sidebar width.
private struct SidebarMore: NSViewRepresentable {
  let ws: Workspace
  let layout: SidebarHeaderLayout
  let hovered: Bool

  func makeNSView(context: Context) -> SidebarMoreButton {
    let button = SidebarMoreButton()
    button.bezelStyle = .regularSquare
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More")?
      .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
    button.toolTip = "More"
    button.setAccessibilityLabel("More")
    button.target = button
    button.action = #selector(SidebarMoreButton.showMenu)
    return button
  }

  func updateNSView(_ button: SidebarMoreButton, context: Context) {
    button.workspace = ws
    button.layoutMode = layout
    button.contentTintColor = NSColor(ws.ink.opacity(hovered ? 0.98 : 0.67))
  }
}

final class SidebarMoreButton: NSButton {
  weak var workspace: Workspace?
  var layoutMode = SidebarHeaderLayout.compact

  // A borderless NSButton still reserves space for its bezel and limits
  // the height of the native hit area inside the SwiftUI frame.
  override var alignmentRectInsets: NSEdgeInsets { .init() }
  override var intrinsicContentSize: NSSize { NSSize(width: 28, height: 28) }
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func overflowMenu() -> NSMenu {
    let menu = NSMenu()
    func add(_ title: String, _ symbol: String, _ command: String) {
      let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      // Keep the same symbols as the expanded toolbar when AppKit hides
      // menu images by default. Older SDKs display the assigned image.
      #if compiler(>=6.4)
      if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
      #endif
      item.representedObject = command
      item.target = self
    }
    add("Activity", "eye", "client.sidebar.activity.toggle")
    add("Command Palette", "command", "client.palette.toggle")
    if layoutMode == .compact { add("New Tab", "plus", "client.tab.new") }
    return menu
  }

  @objc private func choose(_ item: NSMenuItem) {
    guard let action = item.representedObject as? String else { return }
    workspace?.perform(action)
  }

  override func mouseDown(with event: NSEvent) {
    if isEnabled { showMenu() }
  }

  @objc func showMenu() {
    // popUp anchors the content. The rounded system menu extends five
    // points above its first row, which would cover the bottom of More.
    var edge = isFlipped ? bounds.maxY : bounds.minY
    if #available(macOS 26, *) { edge += isFlipped ? 5 : -5 }
    let anchor = NSPoint(x: bounds.minX, y: edge)
    overflowMenu().popUp(positioning: nil, at: anchor, in: self)
  }
}

private struct SidebarCommandButton: View {
  let symbol: String
  let title: String
  var selected = false
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary.opacity(hovered || selected ? 0.98 : 0.67))
        .frame(width: 28, height: 28).contentShape(Rectangle())
        .background(.primary.opacity(hovered ? 0.10 : 0), in: Circle())
    }
    .buttonStyle(.plain).onHover { hovered = $0 }
    .help(title).accessibilityLabel(title)
  }
}

struct SidebarHeader: View {
  @ObservedObject var ws: Workspace
  @State private var hoveringMore = false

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

  // Keep the dot next to the glyph when the eye collapses into More.
  private var badge: some View {
    SidebarUnreadIndicator(ws: ws, offset: CGSize(width: 8, height: -4.5))
  }

  private var activity: some View {
    SidebarCommandButton(
      symbol: ws.showsActivity ? "eye.fill" : "eye",
      title: ws.shortcutHelp(
        ws.showsActivity ? "Show Tabs" : "Show Activity", "client.sidebar.activity.toggle"),
      selected: ws.showsActivity
    ) {
      ws.toggleActivity()
    }
    .overlay { if !ws.showsActivity { badge } }
    .contextMenu {
      Button("Group by Priority") { ws.showActivity(priority: true) }
      Button("Group by Session") { ws.showActivity(priority: false) }
    }
  }

  private var palette: some View {
    SidebarCommandButton(
      symbol: "command", title: ws.shortcutHelp("Command Palette", "client.palette.toggle")
    ) {
      ws.perform("client.palette.toggle")
    }
    .background(ListCardAnchor(card: ws.sidebarPaletteButton).allowsHitTesting(false))
    .contextMenu { commands }
  }

  private var add: some View {
    SidebarCommandButton(symbol: "plus", title: ws.shortcutHelp("New Tab", "client.tab.new")) {
      ws.perform("client.tab.new")
    }
  }

  var body: some View {
    GeometryReader { geometry in
      let layout = SidebarHeaderLayout(width: geometry.size.width)
      HStack(spacing: 0) {
        if ws.sidebarOnRight {
          HStack(spacing: 2) {
            add
            palette
            activity
          }.padding(.leading, 9)
          Spacer(minLength: 0)
          toggle.padding(.trailing, 13)
        } else {
          toggle.padding(.leading, WorkspaceChrome.toggleX - 12)
          Spacer(minLength: 0)
          HStack(spacing: 2) {
            if layout == .full {
              activity
              palette
            } else {
              SidebarMore(ws: ws, layout: layout, hovered: hoveringMore)
                .frame(width: 28, height: 28)
                .background(ws.ink.opacity(hoveringMore ? 0.10 : 0), in: Circle())
                .onHover { hoveringMore = $0 }
                .overlay { badge }
            }
            if layout != .compact { add }
          }.frame(width: layout.trailingWidth, alignment: .leading)
        }
      }
      .padding(.top, 2 * (ws.compactButtonCenter ?? WorkspaceChrome.centerY) - ws.sidebarHeaderHeight)
      .frame(width: geometry.size.width, height: ws.sidebarHeaderHeight)
    }
    .frame(height: ws.sidebarHeaderHeight)
    .background(WindowDragArea())
  }
}
