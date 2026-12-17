import AppKit
import SwiftUI

extension Workspace {
  var configurationURL: URL {
    let env = ProcessInfo.processInfo.environment
    let path =
      env["SAURUS_CONFIG"]?.nonempty
      ?? ((env["XDG_CONFIG_HOME"]?.nonempty ?? "~/.config") + "/saurus/init.lua")
    return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
  }
}

@MainActor
final class AppPresence: NSObject, NSMenuDelegate {
  static let shared = AppPresence()
  private var item: NSStatusItem?
  private var firstLaunch = true
  private var pressure: DispatchSourceMemoryPressure?
  private(set) var serverPaused = false
  func stopLocalServer(from ws: Workspace) {
    guard !ws.usesRex else { return }
    serverPaused = true
    ws.local.call("server.stop")
  }
  func startLocalServer() {
    serverPaused = false
    for ws in windows.allObjects + [QuickTerminal.workspace].compactMap({ $0 })
    where ws.local.bridge == nil {
      ws.connect(ws.local)
    }
  }
  func disconnectOnQuit() {
    for ws in windows.allObjects + [QuickTerminal.workspace].compactMap({ $0 }) {
      ws.stop()
    }
    Bridge.finishDisconnectsOnQuit()
  }
  private var windows = NSHashTable<Workspace>.weakObjects()
  private var openingSession: Task<Void, Never>?

  // Launch Services can deliver a link before the first window, the home
  // directory, or the saved hosts have connected. Wait for pending work
  // only. A link must never resume a paused host or add a new address.
  func openSessionLink(_ link: SessionLink) {
    openingSession?.cancel()
    openingSession = Task { @MainActor in
      let start = ContinuousClock.now
      do {
        while .now < start.advanced(by: .seconds(15)) {
          try Task.checkCancellation()
          if let ws = current, ws.isRunning {
            let candidates = relatedWindows(ws)
            if try link.open(in: candidates) { return }
            let pending = candidates.contains { window in
              window.homeBusy || window.hosts.contains { !$0.connected && $0.bridge != nil }
            }
            if !pending && .now >= start.advanced(by: .milliseconds(500)) { break }
          }
          try await Task.sleep(for: .milliseconds(50))
        }
        updateNotice("Session not found. Check that its host is connected.")
      } catch is CancellationError {
        return
      } catch {
        updateNotice(error.localizedDescription)
      }
    }
  }
  func relatedWindows(_ source: Workspace) -> [Workspace] {
    var result = [source]
    for ws in windows.allObjects + [QuickTerminal.workspace].compactMap({ $0 })
    where !result.contains(where: { $0 === ws }) && ws.isRunning {
      result.append(ws)
    }
    return result
  }
  // A tab moved to another window remains part of the same server session.
  // Bring the original window forward instead of taking its pane ownership.
  func revealTabOnOtherSpace(from source: Workspace, host: Host, tab: Tab) -> Bool {
    guard source.window?.isKeyWindow == true else { return false }
    for other in windows.allObjects where other !== source && other.isRunning {
      guard other.host.connected, other.host.id == host.id, other.tab?.id == tab.id,
        let window = other.window, !window.isOnActiveSpace, !window.isMiniaturized,
        window.canBecomeKey, window.attachedSheet == nil
      else { continue }
      window.makeKeyAndOrderFront(nil)
      other.focus()
      return true
    }
    return false
  }
  // Each window receives the same snapshots. Only one connected window
  // should play audio or post a system notification for a particular host.
  // A server broadcasts a split to every attached window. Let just one of
  // the windows viewing that session send the corresponding resize requests.
  func balancesSplits(_ source: Workspace, host: String, session: String) -> Bool {
    let candidates = windows.allObjects.filter {
      $0.isRunning && $0.host.connected && $0.host.id == host && $0.host.active == session
    }
    let owner = candidates.first { $0.window?.isKeyWindow == true } ?? candidates.first
    return owner == nil || owner === source
  }

  func presentsActivity(_ source: Workspace, for hostID: String) -> Bool {
    let candidates = windows.allObjects.filter { ws in
      ws.isRunning && ws.hosts.contains { $0.id == hostID && $0.connected }
    }
    let presenter = candidates.first { $0.window?.isKeyWindow == true } ?? candidates.first
    return presenter == nil || presenter === source
  }

  func openNotification(_ id: String, host: String?) {
    let candidates = windows.allObjects + [QuickTerminal.workspace].compactMap { $0 }
    DesktopNotifications.open(id, host: host, in: candidates.filter(\.isRunning))
  }

  private weak var lastActive: Workspace?
  var current: Workspace? {
    windows.allObjects.first(where: { $0.window?.isKeyWindow == true })
      ?? (lastActive?.isRunning == true ? lastActive : nil)
      ?? windows.allObjects.first(where: { $0.window?.isVisible == true })
      ?? windows.allObjects.first
  }
  private var saved: [String: String] {
    UserDefaults.standard.dictionary(forKey: "preferences") as? [String: String] ?? [:]
  }
  func updateNotice(_ text: String) { current?.show(text) }
  func start() {
    // A workspace can register and disconnect without launching the app.
    // Never leave an unstarted dispatch source for that instance to release.
    guard pressure == nil else { return }
    let pressure = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main)
    pressure.setEventHandler { [weak self] in
      guard let self else { return }
      for ws in windows.allObjects + [QuickTerminal.workspace].compactMap({ $0 }) {
        for h in ws.hosts { h.releaseParkedTabs() }
      }
    }
    pressure.activate()
    self.pressure = pressure
    _ = ServerBuild.included
    Updates.shared.launch()
    GlobalShortcuts.shared.load(
      UserDefaults.standard.dictionary(forKey: "shortcuts") as? [String: String] ?? [:])
    NotificationCenter.default.addObserver(
      self, selector: #selector(windowEvent(_:)),
      name: NSWindow.willCloseNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(windowEvent(_:)),
      name: NSWindow.didBecomeKeyNotification, object: nil)
    apply()
  }
  func register(_ ws: Workspace) {
    windows.add(ws)
    if ws.window?.isKeyWindow == true { lastActive = ws }
    guard firstLaunch else { return }
    firstLaunch = false
    if saved["interface.launch.show_window"] == "false" {
      DispatchQueue.main.async { [weak ws] in
        ws?.window?.orderOut(nil)
        self.policy()
      }
    }
  }
  func syncShortcuts(_ ws: Workspace) {
    UserDefaults.standard.set(ws.shortcutOverrides, forKey: "shortcuts")
    UserDefaults.standard.set(try? JSONEncoder().encode(ws.shortcutEdits), forKey: "shortcutEdits")
    if !ws.isQuick {
      QuickTerminal.workspace?.shortcutOverrides = ws.shortcutOverrides
      QuickTerminal.workspace?.shortcutEdits = ws.shortcutEdits
    }
    for other in windows.allObjects where other !== ws {
      other.shortcutOverrides = ws.shortcutOverrides
      other.shortcutEdits = ws.shortcutEdits
    }
  }
  func sync(_ ws: Workspace, key: String) {
    QuickTerminal.sync(ws, key: key)
    for other in windows.allObjects where other !== ws {
      other.prefs = ws.prefs
      if key == AppearanceMode.key { other.applyAppearanceMode() }
      if key == "interface.toolbar.layout" {
        other.horizontal = ws.horizontal
        other.sidebar = ws.sidebar
      }
      if key == "interface.panes.headers" { other.headers = ws.headers }
      if key == "general.client.remote_control" { other.updateRemoteControl() }
      if key == "general.client.label" { other.updateClientLabel() }
      if key == "terminal.titles.prefer_generated" { other.updateTitle() }
      if Workspace.affectsSurface(key) {
        other.updateAppearance()
      }
    }
  }
  @objc private func windowEvent(_ notification: Notification) {
    if notification.name == NSWindow.didBecomeKeyNotification,
      let window = notification.object as? NSWindow,
      let ws = windows.allObjects.first(where: { $0.window === window })
    {
      lastActive = ws
    }
    if saved["interface.app_icon.show_app_icon"] == "menu_bar_only" {
      DispatchQueue.main.async { self.policy() }
    }
  }
  private func policy() {
    let hide =
      item != nil && saved["interface.app_icon.show_app_icon"] == "menu_bar_only"
      && !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain })
    let desired: NSApplication.ActivationPolicy = hide ? .accessory : .regular
    if NSApp.activationPolicy() != desired { NSApp.setActivationPolicy(desired) }
  }
  func apply() {
    let choice = saved["interface.app_icon.selection"] ?? "default"
    NSApp.applicationIconImage = Self.icon(choice)
    if (saved["interface.app_icon.show_app_icon"] ?? "dock_only") != "dock_only" {
      if item == nil {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(
          systemSymbolName: "terminal", accessibilityDescription: "Saurus")
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        item = status
      }
    } else if let item {
      NSStatusBar.system.removeStatusItem(item)
      self.item = nil
    }
    policy()
  }
  func about() {
    guard let version = current?.serverVersion else {
      NSApp.orderFrontStandardAboutPanel(nil)
      return
    }
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let text = NSAttributedString(
      string: version.headline + "\n" + version.summary,
      attributes: [
        .paragraphStyle: style, .font: NSFont.systemFont(ofSize: 11),
        .foregroundColor: NSColor.labelColor,
      ])
    NSApp.orderFrontStandardAboutPanel(options: [.credits: text])
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    populate(menu, version: current?.serverVersion)
  }
  func populate(_ menu: NSMenu, version: ServerVersion?) {
    menu.removeAllItems()
    func item(_ title: String, _ action: Selector) {
      menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
    }
    item("Open Saurus", #selector(reveal))
    item("Toggle Quick Terminal", #selector(quick))
    menu.addItem(.separator())
    if let version {
      item(version.headline, #selector(serverSettings))
      menu.addItem(withTitle: version.summary, action: nil, keyEquivalent: "").isEnabled = false
      if version.server == .saurus { item("Pair Device with QR Code…", #selector(pairDevice)) }
      menu.addItem(.separator())
    }
    item("Settings…", #selector(settings))
    menu.addItem(.separator())
    item("Quit Saurus", #selector(quit))
  }
  @objc func pairDevice() {
    reveal()
    current?.perform("client.pair_device")
  }
  @objc func serverSettings() {
    reveal()
    if let ws = current { SettingsPanel.show(ws, section: "Server") }
  }
  func toggle() {
    if NSApp.isActive && current?.window?.isVisible == true { NSApp.hide(nil) } else { reveal() }
  }
  @objc func reveal() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate()
    if let w = current?.window {
      if w.isMiniaturized { w.deminiaturize(nil) }
      w.makeKeyAndOrderFront(nil)
    } else {
      NSApp.sendAction(#selector(NSDocumentController.newDocument(_:)), to: nil, from: nil)
    }
  }
  @objc func quick() { if let ws = current { QuickTerminal.toggle(ws) } else { reveal() } }
  @objc func settings() {
    reveal()
    if let ws = current { SettingsPanel.show(ws) }
  }
  @objc func quit() { NSApp.terminate(nil) }

  static func icon(_ name: String) -> NSImage {
    if name == "default" {
      // Launch Services can still have the old icon cached after a rebuild.
      if let url = Bundle.main.url(forResource: "Saurus", withExtension: "icns"),
        let image = NSImage(contentsOf: url)
      {
        return image
      }
      return NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }
    let choices: [String: ([NSColor], String)] = [
      "bright": ([.systemPink, .systemOrange], "chevron.right"),
      "twilight": ([.systemIndigo, .systemPurple], "moon.stars.fill"),
      "vibe": ([.systemPink, .systemOrange, .systemTeal], "chevron.right.2"),
      "shell": ([.systemBlue, .systemCyan], "terminal.fill"),
      "spook": ([.systemPurple, .black], "sparkles"),
    ]
    let (colors, symbol) = choices[name] ?? ([.darkGray, .black], "terminal")
    return NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
      let path = NSBezierPath(roundedRect: rect.insetBy(dx: 50, dy: 50), xRadius: 92, yRadius: 92)
      NSGradient(colors: colors)?.draw(in: path, angle: 42)
      let mark = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(
          .init(pointSize: 210, weight: .bold).applying(.init(paletteColors: [.white])))
      if let mark {
        let size = mark.size
        let scale = 238 / max(size.width, size.height)
        let w = size.width * scale
        let h = size.height * scale
        mark.draw(in: NSRect(x: 256 - w / 2, y: 256 - h / 2, width: w, height: h))
      }
      return true
    }
  }
}
