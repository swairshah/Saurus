import AppKit
import Combine
import GhosttyTerminal
import GhosttyTheme
import SwiftUI
import SystemConfiguration

struct Choice: Identifiable {
  var id: String
  var title: String
  var detail = ""
  var icon = "terminal"
  var keywords = ""
  var shortcut = ""
  var subtitle = ""
  var run: () -> Void
}
struct Palette: Identifiable {
  let id = UUID()
  let card = ListCardBounds()
  var title: String
  var text = ""
  var choices = [Choice]()
  var confirm = "Continue"
  var accept: ((String) -> Void)?
  var cancel: (() -> Void)?
  var placeholder = ""
  var pathPicker: PathPicker?
  var checked = Set<String>()
  var multiple: (([String]) -> Void)?
  var requestID = ""
  var promptHostID = ""
  var hostActionToken: String?
  var allowsOther = false
  var renameTarget: RenameTarget?
  var optionReturn: ((String) -> Void)?
  var editsShortcuts = false
  var listMode: ListShortcutMode?
  var sessionPicker: SessionPicker?
  var hostPicker: HostPicker?
  var settingPicker: CommandResults.SettingPicker?
  var commandSelection: CommandResults.Row.ID?
  var isCommandList: Bool {
    editsShortcuts || sessionPicker != nil || hostPicker != nil || settingPicker != nil
  }
  var passesOutsideClicks: Bool { listMode != nil || pathPicker != nil }
}

struct WindowTarget: Hashable, Codable {
  let id: UUID
  let host, tab: String
  // New Window can fall back to the session when its tab disappears.
  // Move Tab to New Window always requires that specific tab.
  var session: String? = nil
}

@MainActor
final class Workspace: ObservableObject {
  let controller = TerminalController()
  let preview = TerminalPreview()
  let tabTooltip = TabTooltipHover()
  let local: Host
  var usesRex: Bool { hostPreferences.localServer == .rex }
  var hosts: [Host] = []
  @Published var homeList = HomeDirectory()
  @Published var homeBusy = false
  @Published var homeError = ""
  var homeRequest = 0
  var lastLocalHosts = [Object]()
  let hostPreferences: HostPreferences
  let helperURL: URL?
  let hostDragPrefix = UUID().uuidString + ":"
  var isRunning: Bool { monitor != nil }
  let serverSettings = LocalServerSettings()
  @Published var showingPairDevice = false
  @Published var hostEditor: HostDraft?
  var host: Host {
    didSet {
      if oldValue !== host { cancelSessionAction() }
      if oldValue !== host, oldValue.terminalLaunch != nil { oldValue.cancelSelectionRequest() }
    }
  }
  var tab: Tab? {
    // An absent or closed quick session must never display another session's shell.
    if isQuick { return host.sessions.first(where: { $0.id == host.active })?.tab }
    // Don't briefly mount and resize the server's default terminal while
    // the new walkthrough is being created.
    if host.openingGuide { return nil }
    return host.tab
  }
  var block: Block? { tab?.focused }
  var surface: TerminalViewState? { host.surfaces[block?.id ?? ""]?.state }
  weak var window: NSWindow?
  // Measured content only, excluding sidebar, toolbar and window insets.
  var paneAreaSize: CGSize = .zero
  var launchCell: TerminalLaunch.Cell?
  @Published var prefs =
    UserDefaults.standard.dictionary(forKey: "preferences") as? [String: String] ?? [:]
  @Published var shortcutOverrides =
    UserDefaults.standard.dictionary(forKey: "shortcuts") as? [String: String] ?? [:]
  @Published var shortcutEdits = ShortcutEdit.load()
  @Published var pendingClose: CloseReview? {
    didSet { if pendingClose != nil { endFind(restoreFocus: false) } }
  }
  @Published var tabSelection: TabSelection?
  @Published var mutedByHost: [String: Set<String>] = [:]
  var muted: Set<String> { mutedByHost[host.id] ?? [] }
  @Published var unread = Set<String>()
  @Published var unreadPanes = [PaneAddress: UnreadReason]()
  var playActivitySound: (String, Float) -> Void = { ActivitySound.play($0, volume: $1) }
  var openForwards = PortForwards.shared
  var confirmOpen: (NSAlert) -> Bool = { $0.runModal() == .alertSecondButtonReturn }
  var notifications = DesktopNotifications()
  var completedPanes = Set<PaneAddress>()
  @Published var activityPriority = true {
    didSet { if activity && oldValue != activityPriority { recordLocation() } }
  }
  @Published var paletteStep = 0
  @Published var paletteConfirm = 0
  @Published var revealHeaders = false
  @Published var revealToolbar = false
  var isQuick = false
  var openDiagnostics: (() -> Void)?
  var openWorkspaceWindow: ((WindowTarget?) -> Void)?
  private var pendingTarget: WindowTarget?
  var sessionAction: SessionAction?
  func rememberWindow() {
    guard isRunning, window?.isKeyWindow == true, pendingTarget == nil,
      let target = currentWindowTarget else { return }
    hostPreferences.rememberWindow(target)
  }
  @Published var collapsed = Set<String>()
  @Published var hostFilter: SidebarHostFilter
  @Published var systemSidebarSize = SidebarGrid.systemSize()
  @Published var scrollerStyle = NSScroller.preferredScrollerStyle
  @Published var sidebar = true
  @Published var activity = false {
    didSet {
      if oldValue != activity {
        tabSelection = nil
        recordLocation()
      }
    }
  }
  @Published var horizontal = true {
    didSet {
      if oldValue != horizontal {
        activityPopup = nil
        activity = false
        endTabFilter()
      }
    }
  }
  let activityCard = ListCardBounds()
  let keyHintsCard = ListCardBounds()
  let sidebarPaletteButton = ListCardBounds()
  let toolbarPaletteButton = ListCardBounds()
  let toolbarActivityButton = ListCardBounds()
  @Published var activityPopup: ActivityPopupState? {
    didSet {
      if activityPopup != nil { endFind(restoreFocus: false) }
      if (oldValue == nil) != (activityPopup == nil) { endSequence() }
    }
  }
  @Published var filterFocusRequest = 0
  @Published var filter = "" { didSet { if oldValue != filter { tabSelection = nil } } }
  @Published var filtering = false {
    didSet { if filtering { endFind(restoreFocus: false) } }
  }
  @Published var copyBuffer: CopyBuffer? {
    didSet {
      if search && copyBuffer?.snapshotID != findPanel?.snapshotID {
        endFind(restoreFocus: false)
      }
    }
  }
  @Published var palette: Palette? {
    didSet {
      if palette != nil { endFind(restoreFocus: false) }
      if oldValue?.id != palette?.id { endSequence() }
    }
  }
  var listMode: ListShortcutMode? {
    if let palette { return palette.listMode }
    return activityPopup == nil ? nil : .activity
  }
  var findPanel: TerminalFindPanel?
  @Published var search = false
  private(set) var noticeLink: URL?
  private var noticeGeneration = 0
  @Published var notice = "" {
    didSet { if notice.isEmpty { noticeLink = nil } }
  }
  @Published private(set) var controlNotice: String?
  private var dismissControlNotice: Task<Void, Never>?
  @Published var reloadingConfiguration: ConfigurationReload?
  @Published var configurationIssues = [ConfigurationIssue]()
  @Published var modes: [(String, Bool)] = []
  @Published var sequence = ShortcutSequence()
  @Published var explicitHints = false
  var showsKeyHints: Bool {
    !sequence.isEmpty && (explicitHints || enabled("terminal.keyboard.sequence_hints"))
  }
  @Published var canvas = false {
    didSet { if canvas { endFind(restoreFocus: false) } }
  }
  let canvasKeys = PassthroughSubject<String, Never>()
  let setupKeys = PassthroughSubject<Int, Never>()
  @Published var size: Double = UserDefaults.standard.double(forKey: "fontSize")
  @Published var font =
    UserDefaults.standard.string(forKey: "font") ?? Workspace.preferredTerminalFont
  @Published var customThemes = ThemeFile.load()
  @Published var nightTheme =
    UserDefaults.standard.string(forKey: "nightTheme") ?? UserDefaults.standard.string(
      forKey: "theme") ?? TerminalSchemes.defaultDark
  @Published var dayTheme = UserDefaults.standard.string(forKey: "dayTheme") ?? TerminalSchemes.defaultLight
  @Published var headers = !UserDefaults.standard.bool(forKey: "hideHeaders")
  var blinking: Bool { metric(CursorTiming.key) > 0 }
  @Published var style = UserDefaults.standard.string(forKey: "cursor") ?? "block"
  @Published var width = SidebarWidth.initial(in: .standard)
  @Published var dark = true
  private var initial = true
  private var offerOnboarding = false
  private var monitor: Any?
  var forwardedPresses = [UInt16: ForwardedPress]()
  var nonRepeatingPresses = Set<UInt16>()
  private var retries = [String: Int]()
  var paneNavigation = PaneNavigation()
  var restoringNavigation = false
  var sidebarGesture = SidebarGesture()
  var cancelSidebarDrag: (() -> Void)?
  @Published var sidebarPreview: CGFloat?
  var sidebarExtent: CGFloat { sidebarPreview ?? (sidebar ? width : 0) }
  var usesPaneTitleBar: Bool {
    !isQuick && !horizontal && headers && !revealToolbar
      && tab?.layers.first?.floating == false && tab?.blocks.contains(where: \.onboarding) == false
      && option("interface.toolbar.auto_hide_toolbar") == "always_show"
  }
  var inlineSidebarToggle: Bool { usesPaneTitleBar && !sidebarOnRight }
  var recentCloses = [ClosedTab]()
  private var selectedBefore: PaneAddress?
  init(
    target: WindowTarget? = nil, hostPreferences: HostPreferences = HostPreferences(),
    helperURL: URL? = nil
  ) {
    self.helperURL = helperURL
    self.hostPreferences = hostPreferences
    local = Host("local", "This Mac", hostPreferences.localServer.address)
    mutedByHost = hostPreferences.mutedTabs
    hostFilter = hostPreferences.sidebarFilter
    pendingTarget = target
    host = local
    hosts = [local]
    if size == 0 { size = TerminalTypography.defaultSize }
    let placement = ToolbarLayout.restore(prefs[ToolbarLayout.key], defaults: .standard)
    prefs[ToolbarLayout.key] = placement
    horizontal = placement == "above" || placement == "below"
    sidebar = !horizontal
    dark = appearanceMode.isDark(in: NSApp?.effectiveAppearance)
    NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)
      .map { _ in NSScroller.preferredScrollerStyle }
      .removeDuplicates().assign(to: &$scrollerStyle)
    updateAppearance()
  }
  // New attachments always get a theme in refresh(). Existing panes only need
  // another set_theme request when the palette or the active scheme changes.
  private var lastAppearance: (dark: Bool, definition: GhosttyThemeDefinition)?
  func updateAppearance() {
    findPanel?.updateColors(self)
    controller.setColorScheme(dark ? .dark : .light)
    let current = definition(dark: dark)
    let publishTheme = lastAppearance?.dark != dark || lastAppearance?.definition != current
    lastAppearance = (dark, current)
    // AppKit and SwiftUI can deliver an earlier system appearance after a
    // manual switch. The workspace owns the selection and already observes
    // system changes. Keep the renderer and set_theme on the same palette.
    let palette = current.toTerminalConfiguration()
    _ = controller.setTheme(TerminalTheme(light: palette, dark: palette))
    let padding = panePadding
    var config = TerminalConfiguration().fontFamily(font).fontSize(Float(size))
      .cursorStyle(TerminalCursorStyle(rawValue: style) ?? .block).cursorStyleBlink(false)
      .windowPaddingX(padding.nativeX).windowPaddingY(padding.nativeY)
      .custom("window-padding-balance", "equal")
      .custom("window-padding-color", padding.color)
    applyWindowOpacity()
    // SwiftUI paints the program background once behind each pane. The
    // shared renderer keeps default cells clear so changing focus can fade
    // just that background without fading ANSI colors or reloading Ghostty.
    config = config.backgroundOpacity(0)
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    config = config.minimumContrast(textContrast)
      // Ask even for Allow so the app can reject reads from background panes.
      .custom("clipboard-read", clipboardAccess == .deny ? "deny" : "ask")
      // Ghostty takes an integer offset in device pixels. Keep its normal
      // cursor at the default width and let TerminalDisplay draw custom strokes.
      .custom("adjust-cursor-thickness", scale > 1 ? "1" : "0")
      .cursorOpacity(customCursor ? 0 : 1)
      .custom("adjust-cell-height", option("terminal.typography.line_height") + "%")
      .custom("adjust-cell-width", characterSpacing)
      .custom(
        "copy-on-select", enabled("terminal.selection.copy_on_select") ? "clipboard" : "false"
      )
      .custom(
        "font-synthetic-style", enabled("terminal.advanced_fonts.synthesize") ? "true" : "false")
    if !enabled("terminal.advanced_fonts.ligatures") {
      config = config.custom("font-feature", "-liga").custom("font-feature", "-calt")
    }
    if let alt = terminalOptionKey.ghosttyValue {
      config = config.custom("macos-option-as-alt", alt)
    }
    let selectedFace = typeface
    if option("terminal.typography.style").nonempty != nil || font.hasPrefix("Iosevka") {
      config = config.custom("font-style", selectedFace.style)
    }
    if let weight = selectedFace.weightOverride {
      config = config.custom("font-variation", "wght=\(weight)")
    }
    for face in option("terminal.advanced_fonts.fallback_fonts").split(separator: ",") {
      let family = face.trimmingCharacters(in: .whitespacesAndNewlines)
      if !family.isEmpty { config = config.fontFamily(family) }
    }
    config = config.fontThicken(enabled("terminal.advanced_fonts.smoothing"))
    let styles = TerminalFontStyles(self, typeface: selectedFace)
    for (suffix, face) in [
      ("bold", styles.boldFace), ("italic", styles.italicFace), ("bold-italic", styles.combinedFace),
    ] {
      if let face { config = config.custom("font-style-" + suffix, face) }
    }
    config = config.custom("bold-color", boldUsesBrightColors ? "bright" : "")
    config = config.custom(
      "window-colorspace", enabled("terminal.colors.display_p3") ? "display-p3" : "srgb")
    for part in ["foreground", "background"] {
      let role = option("terminal.selection." + part)
      if role != "theme" {
        config = config.custom("selection-" + part, role.replacingOccurrences(of: "_", with: "-"))
      }
    }
    _ = controller.setTerminalConfiguration(config)
    updateTitle()
    for h in hosts where h.connected {
      for surface in h.surfaces.values { surface.preferences(self) }
      if publishTheme { sendTheme(h, to: Set(h.surfaces.keys)) }
    }
    let defaults = UserDefaults.standard
    for (key, val) in [
      "fontSize": size, "font": font, "nightTheme": nightTheme, "dayTheme": dayTheme,
      "blink": blinking, "cursor": style,
      "hideHeaders": isQuick ? defaults.bool(forKey: "hideHeaders") : !headers,
    ] as Object {
      defaults.set(val, forKey: key)
    }
  }
  func start(offerOnboarding: Bool = false) {
    guard monitor == nil else { return }
    self.offerOnboarding = offerOnboarding && !usesRex && !isQuick && pendingTarget == nil
    signal(SIGPIPE, SIG_IGN)
    installEventMonitor()
    connect(local)
    if isQuick && host !== local { connect(host) }
  }
  func installEventMonitor() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [
      .keyDown, .keyUp, .swipe, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown,
    ]) {
      [weak self] event in
      guard let self else { return event }
      if let panel = self.findPanel, event.window === panel {
        if event.type == .keyUp { return self.releaseForwardedKey(event) ? nil : event }
        guard event.type == .keyDown else { return event }
        return self.handle(event) ? nil : event
      }
      guard event.window == self.window else { return event }
      self.tabTooltip.dismiss()
      if self.pendingClose != nil && event.type != .keyDown && event.type != .keyUp { return event }
      if event.type != .keyDown && event.type != .keyUp && self.showsKeyHints
        && self.keyHintsCard.contains(event)
      {
        // Scrolling a long list of hints must not swipe the sidebar or
        // dismiss an underlying palette when a scroll bar is clicked.
        return event
      }
      if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
        self.endSequence()
        self.dismissListIfOutside(event)
        return self.handleTitlebarClick(event) ? nil : event
      }
      if event.type == .keyUp {
        return self.releaseForwardedKey(event) || self.host.terminalLaunch?.release(event) == true
          ? nil : event
      }
      if event.type != .keyDown { return self.handleSidebarGesture(event) ? nil : event }
      guard self.handle(event) else { return event }
      return nil
    }
  }
  func stop() {
    dismissControlNotice?.cancel()
    controlNotice = nil
    sessionAction = nil
    endFind(restoreFocus: false)
    pendingClose = nil
    cancelSidebarDrag = nil
    endSequence()
    forwardedPresses.removeAll()
    nonRepeatingPresses.removeAll()
    reloadingConfiguration = nil
    preview.close()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    homeRequest += 1
    homeBusy = false
    for h in hosts { h.detach("Disconnected") }
    if !isQuick {
      hosts = [local]
      lastLocalHosts = []
      homeList = HomeDirectory()
      host = local
    }
  }
  func retryFromStart(_ h: Host) {
    retries[h.id] = 0
    connect(h)
  }
  func connect(_ h: Host) {
    guard h.bridge == nil else { return }
    if h === local && usesRex && !LocalServerLaunch.privateSocket(HostEndpoint.localRexPath) {
      disconnected(h, "Rex Server is offline. Start it in Rex or change the local server in Settings.")
      return
    }
    if (h === local && AppPresence.shared.serverPaused)
      || (h !== local && hostPreferences.paused.contains(h.id))
    {
      h.status = h === local ? "Stopped" : "Disconnected"
      return
    }
    if !hostPreferences.accepted(h.approvalToken) {
      h.status = "Ready to connect"
      return
    }
    h.connectionGeneration &+= 1
    let token = h.tokenForConnection()
    let endpoint = token.isEmpty ? h.address : h.activeAddress
    // An implicit HTTPS port can land on different servers. The bundled
    // helper reports the winner before it reads the subscription. Legacy
    // SSH helpers still need the subscription before their first reply.
    let waitForServerPort = endpoint.hasPrefix("https://") && URLComponents(string: endpoint)?.port == nil
    let pipe = Bridge(endpoint, helperURL: helperURL, agent: SSHAgent(prefs))
    h.bridge = pipe
    h.status = "Connecting…"
    objectWillChange.send()
    do {
      try pipe.start(
        recoveryToken: token,
        receive: { [weak self, weak h, weak pipe] msg in
          guard let self, let h, let pipe, h.bridge === pipe else { return }
          self.receive(msg, h)
          if waitForServerPort && msg.text("type") == "saurus.recovery" { self.subscribe(h) }
        },
        ended: { [weak self, weak h, weak pipe] problem in
          if let self, let h, let pipe, h.bridge === pipe { self.disconnected(h, problem) }
        })
      if !waitForServerPort { subscribe(h) }
    } catch { disconnected(h, error.localizedDescription) }
  }

  private func subscribe(_ h: Host) {
    var subscription: Object = [
      "label": clientLabel,
      "remote_control": enabled("general.client.remote_control"),
      "terminal_notifications": true, "selection_expiry": true, "state_deltas": true,
      "completion_previews": true, "action_replies": true,
      "actions": h === local
        ? Self.offeredActions : Self.offeredActions.filter { $0.text("name") == "client.url.open" },
    ]
    if h === local { subscription["shortcut_defaults"] = ShortcutBindings.serverDefaults }
    if h === local && usesRex && !isQuick { subscription["local_hosts"] = true }
    // Only the selected remote needs a display while the sidebar loads.
    // All other hosts stay on their control connections until selection.
    if (h !== local || usesRex) && (h === host || pendingTarget?.host == h.id) {
      let target = pendingTarget?.host == h.id ? pendingTarget : nil
      subscription["prepare_selected"] = true
      // Start a fresh terminal as soon as its real layout arrives. Keep
      // existing titles and agent state intact across a live reconnect.
      subscription["layout_first"] = h.sessions.isEmpty
      subscription["startup_window_id"] = target?.tab ?? h.tab?.id
      subscription["preferred_session_id"] = target?.session ?? h.active.nonempty
    }
    // The helper can request these views alongside the saved tab. An
    // empty explicit list disables the server's normal initial selection.
    if h !== local || usesRex {
      let current = h.sessionsEndpoint == h.activeAddress
      let known = current && !h.sessions.isEmpty
        ? h.sessions.map(\.id) : hostPreferences.sessionHints(for: h)
      if !known.isEmpty {
        subscription["attach_session_ids"] = known
        if subscription["preferred_session_id"] == nil && current {
          subscription["preferred_session_id"] = h.active.nonempty
        }
      }
    }
    h.call("saurus.subscribe", subscription)
  }
  func disconnected(_ h: Host, _ issue: String) {
    if host === h { endFind(restoreFocus: false) }
    if palette?.promptHostID == h.id { dismiss(cancel: false) }
    h.detach(issue.nonempty ?? "Disconnected", unexpected: true)
    if h === local { serverSettings.refresh(h) }
    let failedGeneration = h.connectionGeneration
    objectWillChange.send()
    if h === local && AppPresence.shared.serverPaused {
      h.status = "Stopped"
      return
    }
    let n = (retries[h.id] ?? 0) + 1
    retries[h.id] = n
    if let delay = h.retryDelay(attempt: n, local: h === local) {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak h] in
        guard let self, let h, self.monitor != nil, h.bridge == nil,
          h.connectionGeneration == failedGeneration,
          self.hosts.contains(where: { $0 === h })
        else { return }
        if h.endpoints.count > 1 { h.nextEndpoint() }
        self.connect(h)
      }
    }
  }
  func receive(_ msg: Object, _ h: Host) {
    switch msg.text("type") {
    case "saurus.perform_expired":
      if h === local, sessionAction?.id == msg.text("call_id") { sessionAction = nil }
    case "saurus.recovery":
      h.rememberConnection(msg)
    case "saurus.background_output":
      let id = msg.text("block_id")
      if !h.watching.contains(id) && h.hasPane(id) { h.unseenOutput.insert(id) }
    case "saurus.completion_preview":
      h.rememberPreview(msg)
    case "saurus.preview_expired":
      h.expirePreview(token: msg.text("token"))
    case "output", "replay":
      let id = msg.text("block_id")
      h.discardPreview(block: id)
      guard let surface = h.surfaces[id] else { return }
      if let buffered = surface.initialScreen?.append(msg) {
        if !buffered { disconnected(h, "Terminal display could not finish resizing. Reconnecting…") }
        return
      }
      guard let bytes = Data(base64Encoded: msg.text("data")) else { return }
      let replay = msg.text("type") == "replay"
      if !replay && !bytes.isEmpty && !h.watching.contains(id) { h.unseenOutput.insert(id) }
      let wasAlternate = surface.display.alternateScreen
      // Hidden terminals already had a server responder. Append a deferred
      // batch to the retained parser without answering those queries twice.
      let answered = h.serverReplies || msg["deferred"] as? Bool == true
      surface.receive(bytes, replay: replay, serverReplies: answered)
      // A shell was free to reflow on the owner's grid. A full-screen
      // program started in that same pane now needs the foreground grid.
      // The replacement replay must never cause a second handoff.
      if !replay, !wasAlternate, surface.display.alternateScreen, h === host,
        surface.ready, block?.id == id, window?.isKeyWindow != false
      {
        h.subscribeReadyPanes(activating: id)
      }
    case "response":
      if let reply = h.routes.removeValue(forKey: msg.text("id")) {
        reply(msg)
        return
      }
      let handler = h.replies.removeValue(forKey: msg.text("id"))
      if let error = msg.object("error").text("message").nonempty {
        show(error)
      } else {
        handler?(msg.object("payload"))
      }
    case "perform":
      if h === local, msg["external"] as? Bool != true || enabled("general.client.remote_control") {
        performQueuedActions([msg])
      }
    case "prompt": prompt(msg, h)
    case "event":
      let event = msg.object("payload")
      let data = event.object("payload")
      switch event.text("type") {
      case "session_event": receiveTerminalNotification(data, from: h)
      case "client_perform_requested": performRequest(data, h)
      case "client_call_requested": routeRequest(data, from: h)
      case "client_prompt_requested": prompt(data, h)
      case "client_prompt_ended":
        if palette?.promptHostID == h.id && palette?.requestID == data.text("call_id") {
          dismiss(cancel: false)
        }
      default: break
      }
    case "state":
      guard let snapshot = h.desktopSnapshots.read(msg) else {
        // Never substitute an empty directory for a missed update. A new
        // subscription always begins with a complete snapshot.
        disconnected(h, "Session updates arrived out of order. Reconnecting…")
        return
      }
      h.usesPublicBridge = msg["public_bridge"] as? Bool == true
      h.supportsActionReplies = h.usesPublicBridge || msg["action_replies"] as? Bool == true
      h.serverReplies = h.usesPublicBridge || msg["terminal_replies"] as? Bool == true
      h.supportsTabPreparation = msg["prepare_tab"] as? Bool == true
      h.sizesOnWatch = msg["sizes_on_watch"] as? Bool == true
      h.supportsTerminalNotifications = msg["terminal_notifications"] as? Bool == true
      h.supportsSelectionRanges = msg["selection_ranges"] as? Bool == true
      let s = msg.object("state")
      let previous = h.sessions
      let priorTabs = Dictionary(previous.flatMap(\.tabs).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
      h.sessions = snapshot.sessions.map { row in
        var session = row
        for i in session.tabs.indices {
          let prior = priorTabs[session.tabs[i].id]
          if let prior, h.pendingTabFocus?.tab == prior.id,
            session.tabs[i].blocks.contains(where: { $0.id == prior.focus })
          {
            session.tabs[i].focus = prior.focus
            session.tabs[i].zoom = prior.zoom
            session.tabs[i].tiledZoom = prior.tiledZoom
          }
          session.tabs[i].inheritPaneOrder(from: prior)
        }
        return session
      }
      h.reconcileTabOrders()
      if (h !== local || usesRex) && (!h.connected || !previous.elementsEqual(h.sessions, by: { $0.id == $1.id })) {
        hostPreferences.rememberSessions(h.usesPublicBridge ? h.sessions.map(\.id) : [], for: h)
      }
      h.sessionsEndpoint = h.activeAddress
      if !isQuick && !keepsEmptySession, let bridge = h.bridge {
        for empty in h.newlyEmptySessions(previous: previous) {
          // Another window may already have removed it. A stale cleanup is
          // harmless and must never replace the next pane with an error.
          let token = UUID().uuidString
          h.routes[token] = { _ in }
          bridge.send("saurus.close_empty_session", [
            "session_id": empty.id, "revision": empty.revision,
          ], id: token)
        }
      }
      h.dividerMoves.reconcile(h.sessions)
      h.reconcileLayerBounds()
      for (block, queue) in h.uploads where !queue.attached {
        queue.stop()
        h.uploads[block] = nil
      }
      if !h.closingBlocks.isEmpty || !h.fontOverrides.isEmpty {
        let live = Set(h.sessions.flatMap(\.tabs).flatMap(\.blocks).map(\.id))
        h.closingBlocks.formIntersection(live)
        h.fontOverrides = h.fontOverrides.filter { live.contains($0.key) }
      }
      let lostLastTab = h.reconcileSelection(
        previous: previous, defaultSession: s.text("active_session_id"), quick: isQuick)
      if h === host, let tab, let prior = priorTabs[tab.id], prior.focus != tab.focus,
        let raised = tab.obscuredFocus
      {
        h.call("session.raise_layer", ["layer_id": raised])
      }
      let resume = lostLastTab && h === host && pendingTarget == nil
      if let target = pendingTarget, target.host == h.id {
        pendingTarget = nil
        if h.restoreWindow(target) {
          host = h
        } else if target.session == nil {
          show("The tab is no longer available.")
        }
      }
      autobalance(h, priorTabs: priorTabs)
      activityChanges(previous, h, successfulExits: Set(msg["successful_exits"] as? [String] ?? []))
      h.statusMethod = msg["extended_status"] as? Bool == true ? "saurus.status" : "server.status"
      if h === local && !sequence.isEmpty
        && h.config.text("key_revision") != snapshot.config.text("key_revision")
      {
        endSequence()
      }
      h.config = snapshot.config
      h.configError = msg.text("config_error")
      let justConnected = !h.connected
      h.connected = true
      if justConnected && h === local { readServerVersion() }
      if justConnected && msg["live_programs"] as? Bool != true { followLegacyPrograms(h) }
      h.status = ""
      retries[h.id] = 0
      if h === local && !isQuick {
        reconcileHosts(
          s.rows("hosts") + h.config.object("hosts").values.compactMap { $0 as? Object })
        let loadingHome = justConnected && (HomeDirectory.configured || homeList.remote)
        if loadingHome { requestHome() }
        resolveWindowHost(waitingForDirectory: loadingHome || homeBusy)
      }
      if !isQuick && h !== local && (justConnected || previous.isEmpty) && !h.sessions.isEmpty {
        PortForwards.shared.restore(h, ws: self)
      }
      if isQuick && h === host && !h.active.isEmpty
        && previous.contains(where: { $0.id == h.active })
        && !h.sessions.contains(where: { $0.id == h.active })
      {
        h.active = ""
        window?.orderOut(nil)
      }
      if initial && (isQuick ? h === host : h === local) {
        initial = false
        if isQuick {
          openQuickSession()
        } else if offerOnboarding && hostPreferences.beginFirstWorkspace() {
          createGuide()
        } else if h.sessions.isEmpty && pendingTarget == nil {
          newSession(h)
        }
      }
      if resolveSessionAction() { return }
      if resume && !waitingToReopen && resumeAfterLastTab() { return }
      refresh()
    default: break
    }
  }
  func resolveWindowHost(waitingForDirectory: Bool) {
    guard let target = pendingTarget, target.host != local.id else { return }
    // Avoid taking ownership of a local terminal on the way to a saved
    // remote. Never resume a host the user explicitly paused.
    if let remote = hosts.first(where: { $0.id == target.host }), remote.bridge != nil {
      host = remote
    } else if !waitingForDirectory {
      pendingTarget = nil
      // The directory can finish after the initial local snapshot. If the
      // saved host no longer exists, finish normal first-window setup now.
      if !initial && host === local && local.connected && local.sessions.isEmpty {
        newSession(local)
      }
    }
  }
  func reconcileHosts(_ saved: [Object]) {
    var next = [local]
    lastLocalHosts = saved
    for spec in homeList.merged(saved + hostPreferences.macRows) {
      let token = spec.text("home_token")
      let id = spec.text("host_id")
      let address = HostEndpoint.normalized(spec.text("address"))
      guard !id.isEmpty, !address.isEmpty, !next.contains(where: { $0.id == id }) else { continue }
      let endpoints = (spec["endpoints"] as? [String] ?? [address]).map(HostEndpoint.normalized)
      if usesRex && endpoints.contains(where: HostEndpoint.isLocalRex) { continue }
      let rexToken = token.isEmpty ? hostPreferences.rexToken(id, endpoints) : ""
      var record =
        spec["record"] as? Object ?? [
          "id": id, "label": spec.text("label"), "endpoints": endpoints,
        ]
      record["endpoints"] = endpoints
      if let existing = hosts.first(where: {
        $0.id == id && token == $0.homeToken && rexToken == $0.rexToken
          && endpoints.contains($0.address)
      }) {
        existing.label = spec.text("label")
        existing.record = record
        next.append(existing)
      } else {
        let h = Host(id, spec.text("label"), address)
        h.record = record
        h.homeToken = token
        h.rexToken = rexToken
        retries[id] = 0
        if host.id == id { host = h }
        next.append(h)
        connect(h)
      }
    }
    for old in hosts where !next.contains(where: { $0 === old }) {
      old.detach("Disconnected")
      PortForwards.shared.stop(hostID: old.id)
      QuickTerminal.forget(old)
      if old === host { host = local }
    }
    hosts = hostPreferences.sorted(next)
  }
  func refresh(selectingTab: Bool = false) {
    if let range = tabSelection, !range.matches(host) { tabSelection = nil }
    let active = tab
    let panes = active.map { $0.layers.flatMap($0.displayedPanes(in:)) } ?? []
    let ids = Set(panes.filter { !$0.onboarding && !$0.plugin }.map(\.id))
    for h in hosts where h.connected {
      let next: Set<String> = h === host ? ids : []
      let added = next.subtracting(h.surfaces.keys)
      h.watchGuides(h === host ? panes : [])
      h.watch(next, controller: controller, workspace: self, selectingTab: selectingTab && h === host)
      sendTheme(h, to: added)
    }
    for pane in panes { host.surfaces[pane.id]?.display.setExited(pane.exited) }
    objectWillChange.send()
    let key = block?.id ?? ""
    let address = PaneAddress(host: host.id, block: key)
    recordLocation()
    if let findPanel, findPanel.state !== surface { endFind(restoreFocus: false) }
    if selectedBefore != address {
      selectedBefore = address
      rememberWindow()
      // Focusing an existing split through the keyboard, palette or Lua
      // does not remount the view. It may have entered full screen while
      // another pane was focused and still be using a different grid.
      if let pane = host.surfaces[key], pane.ready, pane.display.alternateScreen,
        window?.isKeyWindow != false
      {
        host.subscribeReadyPanes(activating: key)
      }
      unreadPanes.removeValue(forKey: address)
      if let id = active?.id {
        unread.remove(id)
        updateBadge()
      }
      if sequence.mode == "copy" { endSequence() }
      copyBuffer = nil
      endFind(restoreFocus: false)
      focus()
    }
    host.deliverLaunchInput()
    updateTitle()
  }
  func updateTitle() {
    let title = [tab.map { displayTitle($0).text }, host.session?.label].compactMap { $0 }.joined(separator: " - ")
    window?.title = title.nonempty ?? "Saurus"
  }
  func focus() {
    guard pendingClose == nil && palette == nil && activityPopup == nil && !filtering && !search && !canvas else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pendingClose == nil, self.palette == nil, self.activityPopup == nil, !self.search, !self.filtering, !self.canvas else {
        return
      }
      // A parked tab can already have its grid and will not get another
      // initial resize callback. Flush early input once its view is back.
      if let pane = self.host.terminalLaunch?.pane, pane == self.block?.id,
        let view = self.surface?.attachedPlatformView, view.window === self.window,
        view.acquireProgrammaticFocus()
      {
        self.host.deliverLaunchInput()
      } else {
        self.surface?.requestFocus()
      }
    }
  }
  func moveToNewWindow(_ h: Host, _ id: String) {
    guard let openWorkspaceWindow,
      let session = h.sessions.first(where: { $0.tabs.contains(where: { $0.id == id }) })
    else { return }
    let target = WindowTarget(id: UUID(), host: h.id, tab: id)
    let open = { [weak h] in
      h?.releaseParkedTabs(windowID: id)
      openWorkspaceWindow(target)
    }
    if h === host && tab?.id == id {
      if let next = session.tabs.first(where: { $0.id != id })
        ?? h.sessions.first(where: { $0.id != session.id && $0.label != "Quick Terminal" })?.tab
      {
        select(h, next)
      } else {
        // Keep the original window useful without changing the running terminal.
        newTab(h, session, completion: open)
        return
      }
    }
    open()
  }
  func selectEmptySession(_ h: Host, _ session: Session) {
    guard !isQuick, session.label != "Quick Terminal",
      h.sessions.contains(where: { $0.id == session.id && $0.tabs.isEmpty }) else { return }
    cancelSessionAction()
    pendingTarget = nil
    h.cancelSelectionRequest()
    tabSelection = nil
    host = h
    canvas = false
    revealHost(h)
    collapsed.remove(h.id)
    collapsed.remove(session.id)
    h.active = session.id
    refresh()
  }
  func select(_ h: Host, _ tab: Tab, block: String? = nil, restoringZoom: Bool? = nil) {
    let target = block ?? tab.focused?.id ?? tab.focus
    guard h.hasPane(target),
      let i = h.sessions.firstIndex(where: { $0.tabs.contains { $0.id == tab.id } }),
      let j = h.sessions[i].tabs.firstIndex(where: { $0.id == tab.id }),
      h.sessions[i].tabs[j].blocks.contains(where: { $0.id == target }) else { return }
    cancelSessionAction()
    let changedTab = host !== h || h.tab?.id != tab.id
    pendingTarget = nil
    let changedPane = h.sessions[i].tabs[j].focus != target
    h.cancelSelectionRequest()
    tabSelection = nil
    host = h
    canvas = false
    h.active = h.sessions[i].id
    h.sessions[i].active = tab.id
    let wasZoomed = h.sessions[i].tabs[j].zoom == target
    h.sessions[i].tabs[j].focusPane(target, restoringZoom: restoringZoom)
    unreadPanes.removeValue(forKey: PaneAddress(host: h.id, block: target))
    unread.remove(tab.id)
    updateBadge()
    if let bridge = h.bridge, changedPane || (restoringZoom ?? wasZoomed) != wasZoomed {
      let token = UUID().uuidString
      h.pendingTabFocus = (token, tab.id)
      h.routes[token] = { [weak self, weak h] message in
        guard let h, h.pendingTabFocus?.token == token else { return }
        h.pendingTabFocus = nil
        if h.hasPane(target), let error = message.object("error").text("message").nonempty {
          self?.show(error)
          h.call("saurus.state") { [weak self, weak h] state in
            if let h { self?.receive(state, h) }
          }
        }
      }
      if let zoomed = restoringZoom {
        bridge.send("session.zoom_block", ["block_id": target, "zoom": zoomed], id: token)
      } else {
        bridge.send("session.focus_block", ["block_id": target], id: token)
      }
      if changedPane, let raised = h.sessions[i].tabs[j].obscuredFocus {
        h.call("session.raise_layer", ["layer_id": raised])
      }
    } else if changedTab, h.supportsTabPreparation, let bridge = h.bridge {
      // Speculative probes are optional. The watch handles a closed or stale pane.
      let token = UUID().uuidString
      h.routes[token] = { _ in }
      bridge.send("saurus.prepare_tab", ["block_id": target], id: token)
    }
    refresh(selectingTab: changedTab)
    // SwiftUI replaces the tab's native view on the next turn. Until then
    // the responder still belongs to the previous tab, even when reusing a view.
    if changedTab, let window, h.watching.contains(target), let pane = h.surfaces[target],
      !pane.ready || pane.state.attachedPlatformView?.window !== window
        || window.firstResponder !== pane.state.attachedPlatformView
    {
      h.holdTerminalInput(for: target)
    }
    focus()
  }
  func showControlNotice(requester: Object, title: String) {
    // The caller supplies its label. Keep it to one line and the action
    // title local. Arguments can contain pasted text, paths or URLs.
    let info = requester.object("info")
    let label = [info.text("label"), info.text("name")].lazy.compactMap { value in
      value.components(separatedBy: .controlCharacters.union(.newlines))
        .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).nonempty
    }.first ?? "Another client"
    let message = "\(label.prefix(48)): \(title)"
    if controlNotice != message { controlNotice = message }
    dismissControlNotice?.cancel()
    let deadline = ContinuousClock.now + .seconds(2)
    dismissControlNotice = Task { [weak self] in
      try? await Task.sleep(until: deadline, clock: .continuous)
      if !Task.isCancelled { self?.controlNotice = nil }
    }
  }

  func show(_ text: String, copyLink: URL? = nil) {
    noticeGeneration += 1
    let generation = noticeGeneration
    noticeLink = copyLink
    notice = text
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      if self?.noticeGeneration == generation { self?.notice = "" }
    }
  }
  func openQuickSession() {
    let h = host
    if let quick = h.sessions.first(where: { $0.label == "Quick Terminal" }) {
      h.active = quick.id
    } else {
      newSession(h, "Quick Terminal")
    }
  }
  func newSession(_ h: Host, _ label: String = "") {
    guard h.connected else {
      show("Connect to \(h.label) before creating a session.")
      return
    }
    guard let layout = terminalLayout(on: h, directory: option("terminal.new_sessions.default_folder"))
    else { return }
    pendingTarget = nil
    host = h
    revealHost(h)
    collapsed.remove(h.id)
    h.openTerminal(
      "session.create",
      [
        "label": label,
        "initial_windows": [
          ["layout": layout]
        ],
      ]
    )
  }
  func newTab(_ h: Host, _ s: Session, cwd: String? = nil, completion: (() -> Void)? = nil) {
    guard let layout = terminalLayout(on: h, directory: cwd?.nonempty ?? s.tab?.focused?.cwd)
    else { return }
    pendingTarget = nil
    host = h
    collapsed.remove(s.id)
    h.openTerminal("session.new_window", ["session_id": s.id, "focus": true, "layout": layout],
                   completion: completion)
  }
  func input(
    _ title: String, value: String = "", confirm: String = "Continue",
    accept: @escaping (String) -> Void
  ) {
    palette = Palette(title: title, text: value, confirm: confirm, accept: accept)
  }
  func dismiss(cancel: Bool = true) {
    let p = palette
    palette = nil
    if cancel { p?.cancel?() }
    focus()
  }
  // Public prompts carry the action name and a connection-local question ID.
  // Only a current palette or shortcut invocation in this window may present
  // its own questions with Remote Control off. Never trust a claimed origin.
  private func hostActionToken(for message: Object, on source: Host) -> String? {
    guard source !== local, source === host, source.connected, !source.label.isEmpty,
      !message.text("call_id").isEmpty, let name = message.text("action").nonempty
    else { return nil }
    let matches = source.pendingHostActions.filter { _, request in
      request.action == name && request.session == source.session?.id && request.block == block?.id
    }
    return matches.count == 1 ? matches.keys.first : nil
  }

  func prompt(_ msg: Object, _ h: Host) {
    let legacy = msg.text("call_id").isEmpty
    let id = msg.text(legacy ? "request_id" : "call_id")
    guard !id.isEmpty else { return }
    let opts = msg.object(legacy ? "options" : "prompt")
    let kind = legacy ? msg.text("kind") : opts.text("kind")
    let actionToken = hostActionToken(for: msg, on: h)
    guard palette == nil, activityPopup == nil, !isQuick || window?.isVisible == true,
      h === local || actionToken != nil || enabled("general.client.remote_control"),
      var p = Palette.question(
        kind: kind, options: opts, requestID: id, hostID: h.id,
        sender: h === local ? "" : h.label,
        reply: { [weak h] result in
          if let actionToken, h?.pendingHostActions[actionToken] == nil { return }
          if legacy {
            var value: Any = NSNull()
            if let text = result["text"] as? String {
              value = kind == "input" ? text as Any : ["text": text]
            } else if let ids = result["ids"] as? [String] {
              value = opts["multiple"] as? Bool == true ? ids as Any : ids.first ?? ""
            }
            h?.call("client.reply", ["request_id": id, "value": value])
          } else {
            h?.call("client.reply", ["call_id": id, "result": result])
          }
        })
    else {
      if legacy {
        h.call("client.reply", ["request_id": id, "error": "busy"])
      } else {
        h.call(
          "client.reply",
          [
            "call_id": id,
            "error": [
              "code": "not_supported", "message": "Cannot present the prompt in this window",
            ],
          ])
      }
      return
    }
    p.hostActionToken = actionToken
    palette = p
    let token = p.id
    let timeout =
      legacy ? opts["timeout"] as? Double ?? 300 : (msg["timeout_ms"] as? Double ?? 300000) / 1000
    DispatchQueue.main.asyncAfter(deadline: .now() + min(3600, max(1, timeout))) { [weak self] in
      if self?.palette?.id == token { self?.dismiss(cancel: false) }
    }
  }
  func endSequence() {
    if !sequence.isEmpty { sequence = ShortcutSequence() }
    if explicitHints { explicitHints = false }
  }
}
extension Host {
  // Read the Mac's display name locally. Foundation's hostName can wait for
  // DNS, which would hold up the first terminal on an offline Mac.
  static var currentName: String {
    if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty {
      return name
    }
    var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
    guard gethostname(&buffer, buffer.count - 1) == 0 else { return "This Mac" }
    return buffer.withUnsafeBufferPointer { pointer in
      String(validatingCString: pointer.baseAddress!)?.nonempty ?? "This Mac"
    }
  }
}
