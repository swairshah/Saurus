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
        .deletingLastPathComponent()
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
  @State private var localServer = LocalServerLaunch.current.immediate
  var body: some Scene {
    WindowGroup("Saurus", id: "workspace", for: WindowTarget.self) { $target in
      Group {
        if let localServer {
          RootView(target: target, localServer: localServer)
        } else {
          ProgressView("Checking Rex Server…")
            .task { localServer = await LocalServerLaunch.current.result }
        }
      }
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .onOpenURL { url in
          // A cold launch into a folder or session already has a destination.
          _ = HostPreferences().beginFirstWorkspace()
          app.openURLs([url])
        }
    }
    .handlesExternalEvents(matching: ["*"])
    .windowStyle(.hiddenTitleBar)
    .defaultSize(WorkspaceChrome.initialSize(in: NSScreen.main?.visibleFrame.size ?? .zero))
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
    let info = response.notification.request.content.userInfo
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
      let id = info["block"] as? String
    {
      let host = info["host"] as? String
      DispatchQueue.main.async { AppPresence.shared.openNotification(id, host: host) }
    }
    completionHandler()
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    NSWindow.allowsAutomaticWindowTabbing = false
    installFolderServices()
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
  func applicationWillTerminate(_ notification: Notification) {
    PortForwards.shared.stopAll()
    AppPresence.shared.disconnectOnQuit()
  }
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
  // Fresh Rex windows occupy 80% of the usable height. Fit the measured
  // aspect ratio to narrower displays before rounding to whole points.
  static func initialSize(in visible: CGSize) -> CGSize {
    guard visible.width > 0, visible.height > 0 else { return CGSize(width: 1098, height: 707) }
    let aspect: CGFloat = 1.5527
    let height = min(visible.height, visible.width / aspect) * 0.8
    return CGSize(width: (height * aspect).rounded(), height: height.rounded())
  }

  static let centerY: CGFloat = 26
  static let tabCenter: CGFloat = 23
  static let toggleX: CGFloat = 107
  static let compactTabCenter: CGFloat = 20
  static let compactSidebarCenter: CGFloat = 19
  static let toolbarID = NSToolbar.Identifier("Saurus.Workspace")

  @MainActor static func configure(_ window: NSWindow, quick: Bool, compactCenter: CGFloat?) {
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isMovableByWindowBackground = false
    window.toolbarStyle = compactCenter == nil ? .unified : .unifiedCompact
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
    if let compactCenter { alignTabControls(in: window, center: compactCenter) }
  }

  // Move the native buttons together, keeping their system spacing.
  @MainActor static func alignTabControls(in window: NSWindow, center: CGFloat) {
    guard window.toolbarStyle == .unifiedCompact, window.toolbar?.identifier == toolbarID,
      !window.styleMask.contains(.fullScreen), let close = window.standardWindowButton(.closeButton)
    else { return }
    let box = close.convert(close.bounds, to: nil)
    let dx = center - box.midX
    let dy = window.frame.height - center - box.midY
    guard abs(dx) > 0.25 || abs(dy) > 0.25 else { return }
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      guard let button = window.standardWindowButton(kind), let parent = button.superview else { continue }
      let rect = button.convert(button.bounds, to: nil).offsetBy(dx: dx, dy: dy)
      button.setFrameOrigin(parent.convert(rect, from: nil).origin)
    }
  }
}

extension Workspace {
  var compactButtonCenter: CGFloat? {
    let tabsAbove = horizontal && !bottomToolbar
    if compactPanes {
      return tabsAbove ? WorkspaceChrome.compactTabCenter : WorkspaceChrome.compactSidebarCenter
    }
    return tabsAbove ? WorkspaceChrome.tabCenter : nil
  }
  var toolbarHeight: CGFloat { bottomToolbar ? 44 : 2 * (compactButtonCenter ?? WorkspaceChrome.centerY) }
  var sidebarHeaderHeight: CGFloat { compactPanes ? 33 : SidebarGrid.top }
  var tabHeight: CGFloat { compactPanes ? 28 : 30 }
}

struct WindowRef: NSViewRepresentable {
  let ws: Workspace
  final class WindowProbe: NSView {
    weak var workspace: Workspace?
    private var pendingAlignment = false
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
      center.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: nil)
      center.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
      if let window {
        for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification] {
          center.addObserver(self, selector: #selector(realign), name: name, object: window)
        }
        if let close = window.standardWindowButton(.closeButton) {
          close.postsFrameChangedNotifications = true
          center.addObserver(self, selector: #selector(controlsMoved),
                             name: NSView.frameDidChangeNotification, object: close)
        }
      }
      attach()
    }
    private var center: CGFloat { workspace?.compactButtonCenter ?? WorkspaceChrome.tabCenter }
    @objc private func realign(_ notification: Notification) {
      if let window { WorkspaceChrome.alignTabControls(in: window, center: center) }
    }
    // AppKit can restore the compact toolbar insets after the first layout
    // without resizing the window. Wait until all three buttons have moved.
    @objc private func controlsMoved(_ notification: Notification) {
      guard !pendingAlignment, let window, window.toolbarStyle == .unifiedCompact else { return }
      pendingAlignment = true
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self else { return }
        defer { self.pendingAlignment = false }
        guard let window, window === self.window else { return }
        WorkspaceChrome.alignTabControls(in: window, center: self.center)
      }
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      // AppKit can deliver this during SwiftUI layout. Resolve the latest
      // window appearance after that pass, including inactive and quick windows.
      DispatchQueue.main.async { [weak self] in
        guard let self, let w = self.window, let ws = self.workspace, ws.window === w else { return }
        ws.refreshAppearanceMode()
      }
    }
    func attach() {
      guard let w = window, let ws = workspace, ws.window !== w else { return }
      ws.window = w
      DispatchQueue.main.async { [weak w, weak ws] in
        guard let w, let ws, ws.window === w else { return }
        ws.applyAppearanceMode()
        ws.applyWindowOpacity()
        WorkspaceChrome.configure(w, quick: ws.isQuick, compactCenter: ws.compactButtonCenter)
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
  init(ws: Workspace? = nil, target: WindowTarget? = nil, localServer: LocalServer = .saurus) {
    let preferences = HostPreferences(localServer: localServer)
    _ws = StateObject(wrappedValue: ws ?? Workspace(
      target: target ?? preferences.lastWindow, hostPreferences: preferences))
  }
  @Environment(\.openWindow) var openWindow
  @State private var hoverToolbar = false
  var topBar: Bool {
    !ws.isQuick
      && !ws.usesPaneTitleBar
      && (ws.revealToolbar
        || (!ws.sidebar || ws.horizontal || ws.sidebarOnRight)
          && ws.option("interface.toolbar.auto_hide_toolbar") == "always_show")
  }
  var body: some View {
    let menus = MenuSnapshot(ws)
    let inset = ws.paneMargin
    ZStack {
      ws.workspaceBackdrop
      HStack(spacing: 0) {
        if !ws.isQuick && !ws.sidebarOnRight { SlidingSidebar(ws: ws) }
        VStack(spacing: 0) {
          if topBar && !ws.bottomToolbar {
            TopBar(ws: ws)
          }
          if ws.host.connected {
            if let tab = ws.tab {
              LayoutView(ws: ws, tab: tab)
                // In compact mode the outer stroke falls beyond the window.
                .padding(ws.compactPanes ? -1 : 0)
                .overlay(alignment: .top) {
                  if ws.compactPanes && topBar && !ws.bottomToolbar {
                    ws.ink.opacity(0.09).frame(height: 1).allowsHitTesting(false)
                  }
                }
            } else if ws.host.openingGuide {
              ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
              empty
            }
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
        }.padding(.leading, ws.sidebarOnRight ? inset : max(0, inset - ws.sidebarLayoutWidth)).padding(
          .trailing, ws.sidebarOnRight ? max(0, inset - ws.sidebarLayoutWidth) : inset
        ).padding(.bottom, topBar && ws.bottomToolbar ? 0 : inset).padding(
          .top, topBar && !ws.bottomToolbar ? 0 : ws.bottomToolbar ? 34 : inset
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
        if !ws.isQuick && ws.sidebarOnRight { SlidingSidebar(ws: ws) }
      }
      if ws.customBackdrop?.highlights == true { EdgeHighlight(radius: 16).ignoresSafeArea() }
      if ws.canvas { TerminalCanvas(ws: ws) }
      if ws.activityPopup != nil { ActivityPopup(ws: ws).zIndex(4) }
      if let p = ws.palette {
        if let picker = p.pathPicker {
          PathBrowserView(model: picker, card: p.card).id(p.id).zIndex(5)
        } else {
          PaletteView(ws: ws, model: p).id(p.id).zIndex(5)
        }
      }
      if !ws.notice.isEmpty || ws.controlNotice != nil || !ws.local.configError.isEmpty || !ws.modes.isEmpty
        || !ws.sequence.isEmpty
      {
        ShortcutOverlay(ws: ws)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: ws.noticeAlignment)
          .allowsHitTesting(ws.showsKeyHints || ws.noticeLink != nil)
          .zIndex(ws.showsKeyHints ? 6 : 0)
      }
    }
    .frame(minWidth: ws.isQuick ? 300 : 650, minHeight: ws.isQuick ? 155 : 390)
    .tabTooltips(ws)
    .closeConfirmation(ws)
    .onHover { hover in if ws.isQuick { (ws.window as? QuickPanel)?.controls(hover: hover) } }
    .background(WindowRef(ws: ws))
    .tint(ws.themeAccent).accentColor(ws.themeAccent)
    .sheet(isPresented: $ws.showingPairDevice) { PairDeviceSheet(ws: ws, settings: ws.serverSettings) }
    .sheet(item: $ws.hostEditor) { draft in HostEditor(ws: ws, draft: draft) }
    .ignoresSafeArea(.container, edges: .top)
    .focusedSceneValue(\.currentWorkspace, ws)
    .focusedSceneValue(\.saurusMenus, menus)
    .onChange(of: ws.compactButtonCenter) { _, center in
      guard !ws.isQuick, let window = ws.window else { return }
      window.toolbarStyle = center == nil ? .unified : .unifiedCompact
      if let center { WorkspaceChrome.alignTabControls(in: window, center: center) }
    }
    .onChange(of: menus) { _, new in MenuContext.shared.update(new, from: ws) }
    .onChange(of: ws.block?.id) { _, _ in ws.endSequence() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
      notification in
      if let window = notification.object as? NSWindow, window === ws.window { ws.endSequence() }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
      notification in
      guard let window = notification.object as? NSWindow, window === ws.window else { return }
      MenuContext.shared.activate(ws)
      ws.acknowledgeCurrentActivity()
      ws.rememberWindow()
      if let block = ws.block, ws.host.connected {
        ws.refreshAppearanceMode()
        if ws.host.surfaces[block.id]?.ready == true {
          ws.host.subscribeReadyPanes(activating: block.id)
        }
      }
    }
    .onAppear {
      let open = openWindow
      let model = ws
      ws.openWorkspaceWindow = { open.workspace($0) }
      ws.openDiagnostics = { [weak model] in
        guard let model else { return }
        DiagnosticsModel.shared.open(model)
        open(id: "diagnostics")
      }
      ws.applyAppearanceMode()
      ws.start(offerOnboarding: true)
      if ws.window?.isKeyWindow == true { MenuContext.shared.activate(ws) }
      if !ws.isQuick { AppPresence.shared.register(ws) }
    }
    .onDisappear { if !ws.isQuick { ws.stop() } }
  }
  var empty: some View {
    VStack(spacing: 14) {
      Image(systemName: "rectangle.stack").font(.system(size: 32)).foregroundStyle(.tertiary)
      if let session = ws.host.session, !ws.isQuick, session.tabs.isEmpty {
        Text(verbatim: session.label).font(.title3.bold()).lineLimit(1)
        Button("New Tab") { ws.newTab(ws.host, session) }.buttonStyle(.borderedProminent)
      } else {
        Text("No Open Sessions").font(.title3.bold())
        Button("New Session") { ws.newSession(ws.host) }.buttonStyle(.borderedProminent)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
      ws.background, in: RoundedRectangle(cornerRadius: 10))
  }
}

struct IconButton: View {
  let symbol, title: String
  let action: () -> Void
  @Environment(\.controlSize) private var controlSize
  @Environment(\.isEnabled) private var enabled
  @State private var hover = false
  init(_ symbol: String, _ title: String, _ action: @escaping () -> Void) {
    self.symbol = symbol
    self.title = title
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      let small = controlSize == .small
      Image(systemName: symbol).font(.system(size: small ? 11 : 13, weight: .medium))
        .foregroundStyle(.primary.opacity(!enabled ? (small ? 0.45 : 0.22) : hover ? 0.98 : 0.67))
        .frame(width: 24, height: 24).contentShape(Rectangle())
        .background(.primary.opacity(hover ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(.plain).onHover { hover = $0 }.help(title).accessibilityLabel(title)
  }
}
struct HorizontalTabs: View {
  @ObservedObject var ws: Workspace
  static let gap: CGFloat = 1

  // Reserve a full hit target even when the strip needs to scroll. Keep the
  // same width for every tab so a new process title can't move its neighbours.
  static func width(available: CGFloat, count: Int, fill: Bool) -> CGFloat {
    guard count > 0 else { return 0 }
    let share = (available - CGFloat(count - 1) * gap) / CGFloat(count)
    return max(64, fill ? share : min(240, share))
  }

  var body: some View {
    let tabs = ws.host.session?.tabs ?? []
    let selected = Set(ws.tabSelection?.ids ?? [ws.tab?.id].compactMap { $0 })
    GeometryReader { geo in
      let width = Self.width(
        available: geo.size.width, count: tabs.count, fill: ws.enabled("interface.tab_behavior.fill"))
      ScrollViewReader { reader in
        ScrollView(.horizontal) {
          HStack(spacing: Self.gap) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
              TabRow(ws: ws, h: ws.host, tab: tab, horizontalBar: true)
                .frame(width: width)
                .overlay(alignment: .leading) {
                  if index > 0, !selected.contains(tab.id), !selected.contains(tabs[index - 1].id) {
                    Rectangle().fill(ws.ink.opacity(0.15)).frame(width: Self.gap, height: 18)
                      .offset(x: -Self.gap).allowsHitTesting(false)
                  }
                }
                .id(tab.id)
            }
          }
        }.scrollIndicators(.hidden).scrollClipDisabled()
          .onChange(of: ws.tab?.id, initial: true) { _, id in
            if let id { reader.scrollTo(id) }
          }
          .onChange(of: geo.size.width) { _, _ in
            if let id = ws.tab?.id { reader.scrollTo(id) }
          }
      }
      .mask(Rectangle().padding(.vertical, -8))
    }.frame(height: ws.tabHeight)
  }
}
// Keep the window backdrop, pane headers and terminal content at their own
// opacities. Only the navigation controls fade when the window loses focus.
struct NavigationOpacity: ViewModifier {
  @Environment(\.appearsActive) private var active

  func body(content: Content) -> some View {
    // Blend overlapping layers (such as a badge and its backing) once.
    content.compositingGroup().opacity(active ? 1 : 0.5)
  }
}

struct TopBar: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    HStack(spacing: 6) {
      if ws.horizontal {
        if !ws.bottomToolbar { Color.clear.frame(width: 80) }
        IconButton("rectangle.stack", ws.shortcutHelp("Change Session", "session.switch")) {
          ws.perform("session.switch")
        }
        .padding(.trailing, 12)
        .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
      } else if !ws.sidebar || ws.sidebarOnRight {
        if !ws.bottomToolbar { Color.clear.frame(width: WorkspaceChrome.toggleX - 8 - 6 - 12) }
        IconButton("sidebar.left", "Toggle Sidebar") { ws.showSidebar(!ws.sidebar) }
          .overlay(alignment: .topTrailing) { if !ws.sidebar { SidebarUnreadIndicator(ws: ws) } }
      }
      if ws.showsHistoryButtons && (ws.horizontal || !ws.sidebar) { HistoryButtons(ws: ws) }
      if ws.horizontal {
        HorizontalTabs(ws: ws).padding(.trailing, 9)
      } else {
        Spacer()
      }
      if ws.horizontal {
        IconButton("eye", ws.shortcutHelp("Show Activity", "client.sidebar.activity.toggle")) {
          ws.toggleActivity()
        }
          .background(ListCardAnchor(card: ws.toolbarActivityButton).allowsHitTesting(false))
          .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
        IconButton("command", ws.shortcutHelp("Command Palette", "client.palette.toggle")) {
          ws.perform("client.palette.toggle")
        }
        .background(ListCardAnchor(card: ws.toolbarPaletteButton).allowsHitTesting(false))
        .padding(.horizontal, 4)
      }
      IconButton("plus", ws.shortcutHelp("New Tab", "client.tab.new")) { ws.perform("client.tab.new") }
      if !ws.horizontal {
        IconButton("ellipsis", "Command Palette") { ws.perform("client.palette.toggle") }
          .background(ListCardAnchor(card: ws.toolbarPaletteButton).allowsHitTesting(false))
      }
    }.padding(.trailing, ws.horizontal ? 3 : 0)
    .frame(height: ws.toolbarHeight)
    .background(WindowDragArea())
    .modifier(NavigationOpacity())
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

// AppKit can reserve the first press in a unified title bar for window
// activation or dragging. Only handle the actual overflow button and
// double-clicks on the unused title strip.
extension Workspace {
  func handleTitlebarClick(_ event: NSEvent) -> Bool {
    guard event.type == .leftMouseDown, !isQuick, let window,
      event.window === window, window.attachedSheet == nil
    else { return false }
    let p = event.locationInWindow
    let y = window.frame.height - p.y
    guard y >= 0 && y < (horizontal ? toolbarHeight : sidebarHeaderHeight) else { return false }
    if event.clickCount == 1, sidebar, let more = window.contentView?.superview?.hitTest(p) as? SidebarMoreButton,
      more.workspace === self, more.isEnabled
    {
      more.showMenu()
      return true
    }
    guard event.clickCount == 2, window.styleMask.contains(.resizable),
      !window.styleMask.contains(.fullScreen) else { return false }
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      if let button = window.standardWindowButton(kind),
        button.convert(button.bounds, to: nil).insetBy(dx: -3, dy: -3).contains(p)
      {
        return false
      }
    }
    let leftHeader = sidebar && !sidebarOnRight && !horizontal
    let layout = SidebarHeaderLayout(width: sidebarExtent)
    let emptyWidth = leftHeader ? sidebarExtent - layout.trailingWidth - 4 : WorkspaceChrome.toggleX - 16
    if leftHeader && abs(p.x - WorkspaceChrome.toggleX) < 15 && y >= 10 { return false }
    let blankTop = y < 10 && p.x < (leftHeader ? sidebarExtent - 3 : WorkspaceChrome.toggleX + 16)
    guard blankTop || p.x < emptyWidth else { return false }
    window.performZoom(nil)
    return true
  }
}
