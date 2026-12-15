import AppKit
import GhosttyTerminal
import GhosttyTheme
import SwiftUI
import UserNotifications

@main
struct SaurusApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var app
  var body: some Scene {
    WindowGroup("Saurus", id: "workspace", for: WindowTarget.self) { $target in
      RootView(target: target)
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1160, height: 754)
    .commands {
      CommandGroup(replacing: .appSettings) { MenuAction("Settings…", "client.settings", ",") }
      CommandGroup(replacing: .newItem) {
        NewWorkspaceButton()
        MenuAction("Move Tab to New Window", "client.tab.move_to_new_window")
        MenuAction("Close Window", "client.window.close", "w", [.shift, .command])
        MenuAction("New Session", "session.new", "n", .command)
        MenuAction("New Tab", "client.tab.new", "t")
        MenuAction("Reopen Closed Pane or Tab", "session.undo_close", "t", [.command, .shift])
        Divider()
        MenuAction("Toggle Quick Terminal", "client.quick_terminal.toggle")
        MenuAction("Add Remote Host…", "client.host.add")
        MenuAction("Forward Port…", "client.host.forward_port")
        MenuAction("Close Port Forward…", "client.host.close_port_forward")
        MenuAction("Open Configuration File", "config.edit")
        MenuAction("Reload Configuration", "config.reload")
      }
      CommandGroup(after: .toolbar) {
        MenuAction("Command Palette…", "client.palette.toggle", "p", [.command, .shift])
        MenuAction("Switch Session…", "session.switch", "k")
        MenuAction("Go to Pane…", "pane.go_to", "p")
        MenuAction("Find…", "client.find.open", "f")
        MenuAction("Quick Look", "client.quick_look", "y")
        Divider()
        MenuAction("Toggle Sidebar", "client.sidebar.toggle", "/")
        MenuAction("Toggle Activity", "client.sidebar.activity.toggle", ".")
        MenuAction("Toggle Tab Style", "client.tab_style.toggle", "s", [.command, .shift])
        MenuAction("Terminal Canvas", "canvas.toggle", "o", [.command, .shift])
        Divider()
        MenuAction("Increase Font Size", "client.font.increase", "=")
        MenuAction("Decrease Font Size", "client.font.decrease", "-")
        MenuAction("Reset Font Size", "client.font.reset", "0")
      }
      CommandMenu("Pane") {
        MenuAction("Split Pane Right", "pane.split.right", .rightArrow, [.shift, .command])
        MenuAction("Split Pane Down", "pane.split.down", .downArrow, [.shift, .command])
        MenuAction("Float Pane", "pane.float", .return, [.option, .command])
        MenuAction("Zoom Pane", "pane.zoom", .return, [.shift, .command])
        MenuAction("Balance Panes", "pane.balance")
        MenuAction("Rename Pane…", "pane.rename")
        MenuAction("Close Pane", "pane.close", "w")
      }
    }
  }
}
struct NewWorkspaceButton: View {
  @Environment(\.openWindow) var openWindow
  var body: some View {
    Button("New Window") { openWindow(id: "workspace") }.keyboardShortcut(
      "n", modifiers: [.shift, .command])
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let id = response.notification.request.content.userInfo["block"] as? String {
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: Notification.Name("SaurusOpenBlock"), object: id)
      }
    }
    completionHandler()
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    NSWindow.allowsAutomaticWindowTabbing = false
    NSApp.setActivationPolicy(.regular)
  }
  func applicationWillTerminate(_ notification: Notification) { PortForwards.shared.stopAll() }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
struct WorkspaceKey: FocusedValueKey { typealias Value = Workspace }
extension FocusedValues {
  var currentWorkspace: Workspace? {
    get { self[WorkspaceKey.self] }
    set { self[WorkspaceKey.self] = newValue }
  }
}
struct MenuAction: View {
  @FocusedValue(\.currentWorkspace) private var ws
  let label, action: String
  let shortcut: KeyEquivalent?
  let mods: EventModifiers
  init(
    _ label: String, _ action: String, _ shortcut: KeyEquivalent? = nil,
    _ mods: EventModifiers = .command
  ) {
    self.label = label
    self.action = action
    self.shortcut = shortcut
    self.mods = mods
  }
  var body: some View {
    Button(label) { ws?.perform(action) }.keyboardShortcut(
      shortcut.map { KeyboardShortcut($0, modifiers: mods) })
  }
}

struct WindowRef: NSViewRepresentable {
  let ws: Workspace
  final class WindowProbe: NSView {
    weak var workspace: Workspace?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attach()
    }
    func attach() {
      guard let w = window, let ws = workspace, ws.window !== w else { return }
      ws.window = w
      DispatchQueue.main.async { [weak w, weak ws] in
        guard let w, let ws, ws.window === w else { return }
        let scheme = ws.option("interface.appearance.scheme")
        if scheme != "auto" {
          w.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
        }
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = false
        w.toolbarStyle = .unified
        w.tabbingMode = .disallowed
        ws.updateTitle()
      }
    }
  }
  func makeNSView(context: Context) -> WindowProbe {
    let probe = WindowProbe(frame: .zero)
    probe.workspace = ws
    return probe
  }
  func updateNSView(_ probe: WindowProbe, context: Context) {
    probe.workspace = ws
    probe.attach()
  }
}
struct RootView: View {
  @StateObject var ws: Workspace
  init(ws: Workspace? = nil, target: WindowTarget? = nil) {
    _ws = StateObject(wrappedValue: ws ?? Workspace(target: target))
  }
  @Environment(\.colorScheme) var scheme
  @Environment(\.openWindow) var openWindow
  @State private var startWidth: CGFloat?
  @State private var hoverToolbar = false
  var topBar: Bool {
    ws.revealToolbar
      || (!ws.sidebar || ws.horizontal || ws.sidebarOnRight)
        && ws.option("interface.toolbar.auto_hide_toolbar") == "always_show"
  }
  var body: some View {
    ZStack {
      if ws.option("interface.appearance.style") == "glass" {
        Rectangle().fill(.ultraThinMaterial).overlay(ws.chrome.opacity(0.45)).ignoresSafeArea()
      } else {
        ws.chrome.ignoresSafeArea()
      }
      HStack(spacing: 0) {
        if ws.sidebar && !ws.sidebarOnRight {
          Sidebar(ws: ws)
            .frame(width: ws.width)
            .overlay(alignment: .trailing) { sidebarDivider }
        }
        VStack(spacing: 0) {
          if topBar {
            TopBar(ws: ws)
          }
          if ws.host.connected {
            if let tab = ws.tab { LayoutView(ws: ws, tab: tab) } else { empty }
          } else {
            VStack(spacing: 12) {
              Text(ws.host.status).foregroundStyle(.secondary)
              Button("Reconnect") { ws.connect(ws.host) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }.padding(.leading, ws.sidebarOnRight || !ws.sidebar ? 8 : 0).padding(
          .trailing, ws.sidebarOnRight && ws.sidebar ? 0 : 8
        ).padding(.bottom, 8).padding(
          .top, topBar ? 0 : 8
        )
        .overlay(alignment: .top) {
          if !topBar && ws.option("interface.toolbar.auto_hide_toolbar") == "on_hover" {
            VStack(spacing: 0) {
              if hoverToolbar {
                TopBar(ws: ws).background(.regularMaterial)
              } else {
                Color.clear.frame(height: 7)
              }
            }.contentShape(Rectangle()).onHover { hoverToolbar = $0 }
          }
        }
        if ws.sidebar && ws.sidebarOnRight {
          Sidebar(ws: ws).frame(width: ws.width).overlay(alignment: .leading) { sidebarDivider }
        }
      }
      if ws.canvas { TerminalCanvas(ws: ws) }
      if let p = ws.palette { PaletteView(ws: ws, model: p).id(p.id).zIndex(5) }
      if !ws.notice.isEmpty || !ws.local.configError.isEmpty || !ws.modes.isEmpty
        || (!ws.sequence.isEmpty && ws.enabled("terminal.keyboard.sequence_hints"))
      {
        Group {
          Text(
            ws.notice.nonempty ?? ws.local.configError.nonempty ?? ws.sequence.nonempty ?? ws.modes
              .last?.0 ?? ""
          )
          .font(.system(size: 12, weight: .medium)).padding(10).background(
            .regularMaterial, in: Capsule()
          ).padding(16)
          .onTapGesture { ws.notice = "" }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: ws.noticeAlignment)
          .allowsHitTesting(false)
      }
    }
    .frame(minWidth: 650, minHeight: 390)
    .background(WindowRef(ws: ws))
    .ignoresSafeArea(.container, edges: .top)
    .focusedSceneValue(\.currentWorkspace, ws)
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("SaurusOpenBlock"))) {
      if let id = $0.object as? String { ws.openBlock(id) }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
      notification in
      if let window = notification.object as? NSWindow, window === ws.window, let block = ws.block,
        ws.host.connected
      {
        ws.host.call("session.focus_block", ["block_id": block.id])
      }
    }
    .onAppear {
      ws.newWindow = { openWindow(id: "workspace") }
      ws.openTabWindow = { target in openWindow(id: "workspace", value: target) }
      ws.dark = scheme == .dark
      ws.controller.setColorScheme(ws.dark ? .dark : .light)
      ws.start()
    }
    .onChange(of: scheme) { _, s in
      ws.dark = s == .dark
      ws.controller.setColorScheme(ws.dark ? .dark : .light)
      ws.updateAppearance()
      ws.objectWillChange.send()
    }
    .onDisappear { ws.stop() }
  }
  var sidebarDivider: some View {
    Color.clear.frame(width: 5).contentShape(Rectangle())
      .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
      .gesture(
        DragGesture(minimumDistance: 1).onChanged { v in
          if startWidth == nil { startWidth = ws.width }
          ws.width = min(
            460,
            max(150, (startWidth ?? ws.width) + (ws.sidebarOnRight ? -1 : 1) * v.translation.width))
        }.onEnded { _ in
          startWidth = nil
          UserDefaults.standard.set(ws.width, forKey: "sidebarWidth")
        })
  }
  var empty: some View {
    VStack(spacing: 14) {
      Image(systemName: "rectangle.stack").font(.system(size: 32)).foregroundStyle(.tertiary)
      Text("No Open Sessions").font(.title3.bold())
      Button("New Session") { ws.newSession(ws.host) }.buttonStyle(.borderedProminent)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
      ws.background, in: RoundedRectangle(cornerRadius: 10))
  }
}

struct IconButton: View {
  let symbol, title: String
  let action: () -> Void
  @State private var hover = false
  init(_ symbol: String, _ title: String, _ action: @escaping () -> Void) {
    self.symbol = symbol
    self.title = title
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary.opacity(hover ? 0.98 : 0.72))
        .frame(width: 24, height: 24).contentShape(Rectangle())
        .background(.primary.opacity(hover ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain).onHover { hover = $0 }.help(title).accessibilityLabel(title)
  }
}
struct TopBar: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    HStack(spacing: 6) {
      if !ws.sidebar || ws.sidebarOnRight {
        Color.clear.frame(width: 78)
        IconButton("sidebar.left", "Toggle Sidebar") { ws.showSidebar(!ws.sidebar) }
      }
      if ws.horizontal {
        GeometryReader { geo in
          let count = CGFloat(max(1, ws.host.session?.tabs.count ?? 1))
          let width =
            ws.enabled("interface.tab_behavior.fill")
            ? max(90, (geo.size.width - 5 * (count - 1)) / count) : 175
          ScrollView(.horizontal) {
            HStack(spacing: 5) {
              ForEach(ws.host.session?.tabs ?? []) { t in
                TabRow(ws: ws, h: ws.host, tab: t).frame(width: width)
              }
            }
          }.scrollIndicators(.hidden)
        }.frame(height: 30)
      } else {
        Spacer()
      }
      IconButton("plus", "New Tab") { ws.perform("client.tab.new") }
      IconButton("ellipsis", "Command Palette") { ws.perform("client.palette.toggle") }
    }.frame(height: 44).background(WindowDragArea())
  }
}
struct WindowDragArea: NSViewRepresentable {
  final class Drag: NSView {
    override func mouseDown(with event: NSEvent) {
      if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
    }
  }
  func makeNSView(context: Context) -> NSView { Drag() }
  func updateNSView(_ nsView: NSView, context: Context) {}
}
