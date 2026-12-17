import AppKit
import SwiftUI

struct QuickPlacement {
  var edge: String
  var width: CGFloat
  var height: CGFloat

  func frame(in bounds: CGRect) -> CGRect {
    let w = min(bounds.width, max(300, (bounds.width * width / 100).rounded()))
    let h = min(bounds.height, max(155, (bounds.height * height / 100).rounded()))
    let x =
      edge == "left" ? bounds.minX : edge == "right" ? bounds.maxX - w : floor(bounds.midX - w / 2)
    let y =
      edge == "bottom" ? bounds.minY : edge == "top" ? bounds.maxY - h : floor(bounds.midY - h / 2)
    return CGRect(x: x, y: y, width: w, height: h)
  }
}

extension Workspace {
  func quick(_ key: String) -> String { option("interface.quick_terminal." + key) }
  var compactPanes: Bool { option("interface.panes.density") == "compact" }
  var quickOpacity: Double {
    guard isQuick, quick("style") == "custom" else { return 1 }
    return 1 - max(0, min(100, metric("interface.quick_terminal.transparency"))) / 100
  }
  var quickPosition: QuickPlacement {
    QuickPlacement(
      edge: quick("pin_to"), width: metric("interface.quick_terminal.width"),
      height: metric("interface.quick_terminal.height"))
  }
  func configureQuickHost(_ source: Host) {
    isQuick = true
    sidebar = false
    horizontal = false
    if source.id != local.id && !source.address.isEmpty {
      host = Host(source.id, source.label, source.activeAddress)
      host.record = source.record
      host.homeToken = source.homeToken
      host.rexToken = source.rexToken
      hosts = [local, host]
    }
    headers = quick("toolbar") == "always_show"
    updateAppearance()
  }
}

@MainActor final class QuickPanel: NSPanel {
  weak var model: Workspace?
  override var canBecomeKey: Bool { true }
  override func resignKey() {
    super.resignKey()
    guard hidesOnDeactivate else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.isVisible, !self.isKeyWindow, self.attachedSheet == nil,
        self.childWindows?.contains(where: \.isKeyWindow) != true,
        !NSApp.windows.contains(where: { $0 is NSOpenPanel && $0.isVisible })
      else { return }
      self.orderOut(nil)
    }
  }
  override func performClose(_ sender: Any?) { orderOut(sender) }
  override func close() { orderOut(nil) }
  func controls(hover: Bool) {
    let mode = model?.quick("toolbar")
    let hidden = mode == "hidden" || (mode == "on_hover" && !hover)
    for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
      standardWindowButton(kind)?.isHidden = hidden
    }
  }
}

@MainActor enum QuickTerminal {
  private(set) static var panel: QuickPanel?
  private(set) static var workspace: Workspace?
  private static weak var owner: Workspace?

  private static func display(_ source: Workspace) -> NSScreen? {
    let active = NSApp.mainWindow?.screen ?? source.window?.screen ?? NSScreen.main
    switch source.quick("open_on") {
    case "menu_bar": return NSScreen.screens.first ?? active
    case "active_window": return active
    default:
      let mouse = NSEvent.mouseLocation
      return NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? active
    }
  }

  static func forget(_ retired: Host) {
    guard let model = workspace, model.host.id == retired.id,
      retired.endpoints.contains(model.host.address) || retired.activeAddress == model.host.address
    else { return }
    panel?.orderOut(nil)
    model.stop()
    panel?.contentView = nil
    panel = nil
    workspace = nil
  }

  static func sync(_ source: Workspace, key: String) {
    guard let model = workspace, let panel else { return }
    model.prefs = source.prefs
    if key == "general.client.remote_control" { model.updateRemoteControl() }
    if key == AppearanceMode.key { model.applyAppearanceMode() }
    if key == "interface.quick_terminal.host" && model.host.id != source.quick("host") {
      // Hide the old surface immediately so keystrokes can't go to the wrong host.
      panel.orderOut(nil)
      model.stop()
      panel.contentView = nil
      self.panel = nil
      workspace = nil
      return
    }
    if key == "terminal.titles.prefer_generated" { model.updateTitle() }
    if key.hasPrefix("interface.quick_terminal.") { configure(panel, model) }
    if Workspace.affectsSurface(key) || key.hasPrefix("interface.quick_terminal.") {
      model.updateAppearance()
    }
    if key.hasPrefix("interface.quick_terminal.") {
      if let frame = (key.hasSuffix(".open_on") ? display(source) : panel.screen)?.visibleFrame {
        panel.setFrame(model.quickPosition.frame(in: frame), display: true)
      }
    }
  }

  private static func configure(_ w: QuickPanel, _ model: Workspace) {
    w.hidesOnDeactivate = model.quick("close_on_focus_loss") == "true"
    w.sharingType = model.quick("hide_sharing") == "true" ? .none : .readOnly
    w.isOpaque = model.surfaceOpacity == 1
    w.backgroundColor = w.isOpaque ? .windowBackgroundColor : .clear
    model.headers = model.quick("toolbar") == "always_show"
    w.controls(hover: false)
  }

  static func toggle(_ source: Workspace) {
    if let panel, panel.isVisible && !panel.isMiniaturized {
      panel.orderOut(nil)
      return
    }
    let source = source.isQuick ? (owner ?? source) : source
    let target = source.quick("host")
    guard let host = source.hosts.first(where: { $0.id == target }) else {
      source.show("Quick Terminal host unavailable. Choose a host in Interface settings.")
      return
    }
    guard let bounds = display(source)?.visibleFrame else { return }
    let rect = source.quickPosition.frame(in: bounds)
    owner = source
    if workspace?.host.id != host.id || workspace?.host.address != host.activeAddress {
      workspace?.stop()
      panel?.contentView = nil
      panel = nil
      workspace = nil
    }
    if panel == nil {
      let w = QuickPanel(
        contentRect: rect,
        styleMask: [
          .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView,
          .nonactivatingPanel,
        ],
        backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      w.level = .floating
      w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      let model = Workspace(hostPreferences: source.hostPreferences)
      model.configureQuickHost(host)
      w.model = model
      workspace = model
      panel = w
      configure(w, model)
      w.contentView = NSHostingView(rootView: RootView(ws: model))
    }
    guard let panel, let model = workspace else { return }
    model.shortcutOverrides = source.shortcutOverrides
    model.shortcutEdits = source.shortcutEdits
    model.prefs = source.prefs
    model.applyAppearanceMode()
    if panel.isMiniaturized { panel.deminiaturize(nil) }
    panel.setFrame(rect, display: true)
    panel.makeKeyAndOrderFront(nil)
    panel.controls(hover: false)
    if model.host.connected && model.host.active.isEmpty { model.openQuickSession() }
    model.focus()
  }
}
