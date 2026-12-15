import AppKit
import GhosttyTerminal
import GhosttyTheme
import SwiftUI
import UserNotifications

// SwiftPM runs a bare executable. AppKit services, resources and the server
// helper all require the bundle layout. Bootstrap before constructing SwiftUI.
@main
enum SaurusEntryPoint {
  @MainActor static func main() {
    if Bundle.main.bundleURL.pathExtension != "app" {
      guard let executable = Bundle.main.executableURL else { exit(1) }
      let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      let script = project.appendingPathComponent("scripts/build.sh").path
      guard FileManager.default.fileExists(atPath: script) else {
        fputs(
          "Run swift run from the Saurus source checkout, or open the packaged Saurus.app.\n",
          stderr)
        exit(1)
      }
      let args =
        ["/bin/bash", script, "--swift-run", executable.path] + CommandLine.arguments.dropFirst()
      var argv = args.map { strdup($0) } + [nil]
      execv("/bin/bash", &argv)
      perror("Could not launch the development bundle")
      exit(1)
    }
    SaurusApp.main()
  }
}

struct SaurusApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var app
  var body: some Scene {
    WindowGroup("Saurus", id: "workspace", for: WindowTarget.self) { $target in
      RootView(target: target)
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1160, height: 754)
    .commands { DesktopCommands() }
    Window("Saurus Diagnostics", id: "diagnostics") {
      DiagnosticsView()
    }.defaultSize(width: 960, height: 600)
      .restorationBehavior(.disabled)
      .commandsRemoved()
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
    AppPresence.shared.start()
    for name in [NSMenu.didAddItemNotification, NSMenu.didBeginTrackingNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(checkEditMenu(_:)), name: name, object: nil)
    }
    for item in NSApp.mainMenu?.items ?? [] {
      if let menu = item.submenu { installPlainTextPaste(in: menu) }
    }
  }
  @MainActor @objc private func checkEditMenu(_ note: Notification) {
    guard let menu = note.object as? NSMenu, menu.supermenu === NSApp.mainMenu else { return }
    if note.name == NSMenu.didBeginTrackingNotification {
      installPlainTextPaste(in: menu)
    } else if menu.items.contains(where: { $0.action == #selector(NSText.paste(_:)) }) {
      // A focus change can replace the entire SwiftUI menu. Wait for the
      // insertion pass to finish before adding the AppKit responder.
      DispatchQueue.main.async { [weak menu] in
        if let menu, menu.supermenu === NSApp.mainMenu { installPlainTextPaste(in: menu) }
      }
    }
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
// Keep the system window buttons in AppKit's normal unified title bar.
// The app draws the controls beside them in the full-size content view.
enum WorkspaceChrome {
  static let centerY: CGFloat = 26
  static let toggleX: CGFloat = 107
  static let toolbarID = NSToolbar.Identifier("Saurus.Workspace")

  @MainActor static func configure(_ window: NSWindow, quick: Bool) {
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isMovableByWindowBackground = false
    window.toolbarStyle = .unified
    window.tabbingMode = .disallowed
    guard !quick else { return }
    window.titlebarSeparatorStyle = .none
    window.showsToolbarButton = false
    if window.toolbar == nil {
      let toolbar = NSToolbar(identifier: toolbarID)
      toolbar.displayMode = .iconOnly
      toolbar.allowsUserCustomization = false
      window.toolbar = toolbar
    }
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
        ws.applyWindowOpacity()
        WorkspaceChrome.configure(w, quick: ws.isQuick)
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
    !ws.isQuick
      && !ws.inlineSidebarToggle
      && (ws.revealToolbar
        || (!ws.sidebar || ws.horizontal || ws.sidebarOnRight)
          && ws.option("interface.toolbar.auto_hide_toolbar") == "always_show")
  }
  var body: some View {
    ZStack {
      if let style = ws.customBackdrop {
        DesktopBackdrop(style: style, chrome: ws.chrome)
      } else if ws.quickOpacity < 1 {
        Rectangle().fill(.ultraThinMaterial).overlay(ws.chrome.opacity(ws.quickOpacity * 0.5))
          .ignoresSafeArea()
      } else if ws.option("interface.appearance.style") == "glass" {
        Rectangle().fill(.ultraThinMaterial).overlay(ws.chrome.opacity(0.45)).ignoresSafeArea()
      } else {
        ws.chrome.ignoresSafeArea()
      }
      HStack(spacing: 0) {
        if !ws.isQuick && !ws.sidebarOnRight { slidingSidebar }
        VStack(spacing: 0) {
          if topBar && !ws.bottomToolbar {
            TopBar(ws: ws)
          }
          if ws.host.connected {
            if let tab = ws.tab { LayoutView(ws: ws, tab: tab) } else { empty }
          } else {
            VStack(spacing: 12) {
              Text(ws.host.status).foregroundStyle(.secondary)
              if ws.host.bridge == nil {
                Button("Reconnect") { ws.reconnectHost(ws.host) }
              } else if ws.host !== ws.local {
                Button("Cancel") { ws.disconnectHost(ws.host) }
              }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          if topBar && ws.bottomToolbar { TopBar(ws: ws) }
        }.padding(.leading, ws.sidebarOnRight ? 8 : max(0, 8 - ws.sidebarExtent)).padding(
          .trailing, ws.sidebarOnRight ? max(0, 8 - ws.sidebarExtent) : 8
        ).padding(.bottom, topBar && ws.bottomToolbar ? 0 : 8).padding(
          .top, topBar && !ws.bottomToolbar ? 0 : ws.bottomToolbar ? 34 : 8
        )
        .overlay(alignment: ws.bottomToolbar ? .bottom : .top) {
          if !ws.isQuick && !topBar
            && ws.option("interface.toolbar.auto_hide_toolbar") == "on_hover"
          {
            VStack(spacing: 0) {
              if hoverToolbar {
                TopBar(ws: ws).background(.regularMaterial)
              } else {
                Color.clear.frame(height: 7)
              }
            }.contentShape(Rectangle()).onHover { hoverToolbar = $0 }
          }
        }
        if !ws.isQuick && ws.sidebarOnRight { slidingSidebar }
      }
      if ws.customBackdrop?.highlights == true { EdgeHighlight(radius: 16).ignoresSafeArea() }
      if ws.canvas { TerminalCanvas(ws: ws) }
      if ws.activityPopup != nil { ActivityPopup(ws: ws).zIndex(4) }
      if let p = ws.palette {
        if let picker = p.pathPicker {
          PathBrowserView(model: picker).id(p.id).zIndex(5)
        } else {
          PaletteView(ws: ws, model: p).id(p.id).zIndex(5)
        }
      }
      if !ws.notice.isEmpty || !ws.local.configError.isEmpty || !ws.modes.isEmpty
        || !ws.sequence.isEmpty
      {
        ShortcutOverlay(ws: ws)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: ws.noticeAlignment)
          .allowsHitTesting(false)
      }
    }
    .frame(minWidth: ws.isQuick ? 300 : 650, minHeight: ws.isQuick ? 155 : 390)
    .onHover { hover in if ws.isQuick { (ws.window as? QuickPanel)?.controls(hover: hover) } }
    .background(WindowRef(ws: ws))
    .tint(ws.themeAccent).accentColor(ws.themeAccent)
    .sheet(item: $ws.hostEditor) { draft in HostEditor(ws: ws, draft: draft) }
    .ignoresSafeArea(.container, edges: .top)
    .focusedSceneValue(\.currentWorkspace, ws)
    .focusedSceneValue(\.saurusMenus, MenuSnapshot(ws))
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
      let open = openWindow
      let model = ws
      ws.newWindow = { open(id: "workspace") }
      ws.openDiagnostics = { [weak model] in
        guard let model else { return }
        DiagnosticsModel.shared.open(model)
        open(id: "diagnostics")
      }
      ws.openTabWindow = { target in open(id: "workspace", value: target) }
      ws.dark = scheme == .dark
      ws.updateAppearance()
      ws.start()
      if !ws.isQuick { AppPresence.shared.register(ws) }
    }
    .onChange(of: scheme) { _, s in
      ws.dark = s == .dark
      ws.updateAppearance()
      ws.objectWillChange.send()
    }
    .onDisappear { if !ws.isQuick { ws.stop() } }
  }
  var slidingSidebar: some View {
    // Keep the scroll view mounted at its full width. Only the visible
    // portion changes as the terminal resizes under the user's fingers.
    Sidebar(ws: ws)
      .frame(width: ws.width)
      .frame(width: ws.sidebarExtent, alignment: ws.sidebarOnRight ? .trailing : .leading)
      .clipped()
      .contentShape(Rectangle())
      .overlay(alignment: ws.sidebarOnRight ? .leading : .trailing) { sidebarDivider }
      .allowsHitTesting(ws.sidebar && ws.sidebarPreview == nil)
      .accessibilityHidden(!ws.sidebar)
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
  @Environment(\.isEnabled) private var enabled
  @State private var hover = false
  init(_ symbol: String, _ title: String, _ action: @escaping () -> Void) {
    self.symbol = symbol
    self.title = title
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary.opacity(!enabled ? 0.22 : hover ? 0.98 : 0.67))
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
        if !ws.bottomToolbar { Color.clear.frame(width: WorkspaceChrome.toggleX - 8 - 6 - 12) }
        IconButton("sidebar.left", "Toggle Sidebar") { ws.showSidebar(!ws.sidebar) }
          .overlay(alignment: .topTrailing) { if !ws.sidebar { SidebarUnreadIndicator(ws: ws) } }
      }
      if ws.showsHistoryButtons && (ws.horizontal || !ws.sidebar) { HistoryButtons(ws: ws) }
      if ws.horizontal {
        GeometryReader { geo in
          let count = CGFloat(max(1, ws.host.session?.tabs.count ?? 1))
          let width =
            ws.enabled("interface.tab_behavior.fill")
            ? max(90, (geo.size.width - 5 * (count - 1)) / count) : 175
          ScrollView(.horizontal) {
            HStack(spacing: 5) {
              ForEach(ws.host.session?.tabs ?? []) { t in
                TabRow(ws: ws, h: ws.host, tab: t, horizontalBar: true).frame(width: width)
              }
            }
          }.scrollIndicators(.hidden)
        }.frame(height: 30)
      } else {
        Spacer()
      }
      if ws.horizontal {
        IconButton("waveform.path.ecg", "Show Activity (⌘.)") { ws.toggleActivity() }
          .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
      }
      IconButton("plus", "New Tab") { ws.perform("client.tab.new") }
      IconButton("ellipsis", "Command Palette") { ws.perform("client.palette.toggle") }
    }.frame(height: ws.bottomToolbar ? 44 : 2 * WorkspaceChrome.centerY).background(
      WindowDragArea())
  }
}
struct WindowDragArea: NSViewRepresentable {
  final class Drag: NSView {
    override func mouseDown(with event: NSEvent) {
      if event.clickCount == 2 {
        window?.performZoom(nil)
      } else {
        window?.performDrag(with: event)
      }
    }
  }
  func makeNSView(context: Context) -> NSView { Drag() }
  func updateNSView(_ nsView: NSView, context: Context) {}
}

// The unified toolbar and SwiftUI's titlebar-safe-area inset can receive the
// first click instead of WindowDragArea. Handle only the unused title strip.
extension Workspace {
  func handleTitlebarClick(_ event: NSEvent) -> Bool {
    guard event.type == .leftMouseDown, event.clickCount == 2, !isQuick, let window,
      event.window === window, window.styleMask.contains(.resizable),
      !window.styleMask.contains(.fullScreen), window.attachedSheet == nil
    else { return false }
    let p = event.locationInWindow
    let y = window.frame.height - p.y
    guard y >= 0 && y < SidebarGrid.top else { return false }
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      if let button = window.standardWindowButton(kind),
        button.convert(button.bounds, to: nil).insetBy(dx: -3, dy: -3).contains(p)
      {
        return false
      }
    }
    let leftHeader = sidebar && !sidebarOnRight && !horizontal
    let emptyWidth = leftHeader ? max(80, sidebarExtent - 76) : WorkspaceChrome.toggleX - 16
    let blankTop = y < 10 && p.x < (leftHeader ? sidebarExtent - 3 : WorkspaceChrome.toggleX + 16)
    guard blankTop || p.x < emptyWidth else { return false }
    window.performZoom(nil)
    return true
  }
}
