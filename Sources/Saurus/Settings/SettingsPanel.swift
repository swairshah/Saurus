import AppKit
import SwiftUI

@MainActor enum SettingsPanel {
  static var window: NSWindow?
  static func show(_ ws: Workspace, section: String = "General") {
    MenuContext.shared.activate(ws)
    let win =
      window
      ?? NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 740, height: 520),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false)
    win.title = "Settings - " + PageHistory(section).page
    win.titlebarAppearsTransparent = true
    win.titleVisibility = .hidden
    win.minSize = NSSize(width: 740, height: 520)
    win.toolbarStyle = .unified
    win.appearance = ws.appearanceMode.windowAppearance
    win.isReleasedWhenClosed = false
    win.contentView = NSHostingView(rootView: Preferences(ws: ws, section: section))
    if window == nil {
      win.setFrame(
        NSRect(origin: win.frame.origin, size: NSSize(width: 740, height: 520)), display: false)
      win.center()
    }
    window = win
    win.makeKeyAndOrderFront(nil)
  }
}
