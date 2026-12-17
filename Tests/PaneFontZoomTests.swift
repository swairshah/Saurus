import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test func paneFontZoomBounds() {
  let normal = PaneFontZoom(base: 18.75, adjusted: nil)
  #expect(normal.target(.increase) == 19.75)
  #expect(normal.target(.decrease) == 17.75)
  #expect(normal.target(.reset) == nil)
  #expect(PaneFontZoom(base: 18.75, adjusted: 14).target(.reset) == 18.75)
  #expect(PaneFontZoom(base: 8.5, adjusted: nil).target(.decrease) == 8)
  #expect(PaneFontZoom(base: 12, adjusted: 8).target(.decrease) == nil)
  #expect(PaneFontZoom(base: 63.5, adjusted: nil).target(.increase) == 64)
  #expect(PaneFontZoom(base: 12, adjusted: 64).target(.increase) == nil)
}

@Test @MainActor func fontShortcutsAffectOnlyTheFocusedTerminal() async throws {
  _ = NSApplication.shared
  let ws = Workspace()
  let host = ws.local
  ws.shortcutOverrides = [:]
  ws.shortcutEdits = []
  ws.prefs = ["terminal.cursor.blink": "off"]
  ws.font = "Menlo"
  ws.size = 12
  ws.updateAppearance()
  #expect(ws.performFontZoom("client.font.increase") == false)
  let panes = ["left", "right"].map { ["block_id": $0, "creator_name": "com.superlogical.terminal"] }
  let tab: Object = [
    "window_id": "split", "focused_block_id": "right",
    "layers": [["layer_id": "tiled", "blocks": panes] as Object],
  ]
  host.sessions = [Session(["session_id": "session", "windows": [tab]])]
  host.active = "session"
  host.connected = true
  host.bridge = Bridge("")
  host.watch(["left", "right"], controller: ws.controller, workspace: ws)
  let left = try #require(host.surfaces["left"])
  let right = try #require(host.surfaces["right"])
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 900, height: 460),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  let root = NSHostingView(rootView: HStack(spacing: 0) {
    TerminalSurfaceView(context: left.state).frame(width: 450, height: 460)
    TerminalSurfaceView(context: right.state).frame(width: 450, height: 460)
  })
  window.contentView = root
  window.orderBack(nil)
  defer {
    window.orderOut(nil)
    window.close()
    host.bridge?.close()
  }
  root.layoutSubtreeIfNeeded()
  func wait(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<180 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "Font zoom \(step), left \(String(describing: left.state.fontSize)), right \(String(describing: right.state.fontSize))", code: 1)
  }
  func press(_ code: UInt16, _ key: String, shift: Bool = false, held: Bool = false) throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command,
      timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: key,
      charactersIgnoringModifiers: key, isARepeat: held, keyCode: code))
    #expect(ws.handle(event))
  }
  try await wait("mount") {
    left.state.fontSize == 12 && right.state.fontSize == 12
      && left.state.surfaceSize != nil && right.state.surfaceSize != nil
  }
  let first = try #require(right.state.surfaceSize)
  let original = try #require(right.state.attachedPlatformView)
  right.session.receive("keep this text")
  try await wait("output") { right.session.readViewportText()?.contains("keep this text") == true }
  #expect(MenuSnapshot(ws).fontZoom?.target(.reset) == nil)
  try press(24, "=")
  try press(24, "=", held: true)
  try press(24, "+", shift: true)
  try await wait("consecutive keys") {
    right.state.fontSize == 15 && (right.state.surfaceSize?.rows ?? first.rows) < first.rows
  }
  #expect(ws.size == 12 && left.state.fontSize == 12)
  #expect(MenuSnapshot(ws).fontZoom?.target(.reset) == 12)
  host.sessions[0].tabs[0].focusPane("left")
  #expect(MenuSnapshot(ws).fontZoom?.target(.reset) == nil)
  try press(27, "-")
  try await wait("left only") { left.state.fontSize == 11 && right.state.fontSize == 15 }
  try press(24, "=")
  #expect(host.fontOverrides == ["right": 15])
  ws.perform("client.setting.terminal.typography.size", ["value": 18.75])
  try await wait("default changed") { left.state.fontSize == 18.75 && right.state.fontSize == 15 }
  host.sessions[0].tabs[0].focusPane("right")
  try press(29, "0")
  try await wait("reset to current default") { right.state.fontSize == 18.75 }
  #expect(host.fontOverrides.isEmpty)
  #expect(ws.performFontZoom("client.font.reset") == false)
  #expect(ws.performFontZoom("client.font.increase", requireKeyWindow: true) == false)
  ws.perform("client.font.increase", ["block_id": "left"])
  try await wait("one fractional step") { right.state.fontSize == 19.75 }
  #expect(left.state.fontSize == 18.75 && ws.size == 18.75)
  #expect(right.state.attachedPlatformView === original)
  #expect(right.session.readViewportText()?.contains("keep this text") == true)

  // Evict the view and mount a new one for the same pane. Reset must
  // remove the initial size override as well as any interactive change.
  window.contentView = nil
  host.watch([], controller: ws.controller, workspace: ws)
  host.watch(["left", "right"], controller: ws.controller, workspace: ws)
  let replacement = try #require(host.surfaces["right"])
  #expect(replacement !== right)
  let remount = NSHostingView(rootView: TerminalSurfaceView(context: replacement.state))
  window.contentView = remount
  remount.layoutSubtreeIfNeeded()
  try await wait("remount") { replacement.state.fontSize == 19.75 }
  try press(29, "0")
  try await wait("reset after eviction") { replacement.state.fontSize == 18.75 }
  ws.perform("client.setting.terminal.typography.size", ["value": 14])
  try await wait("follow after eviction") { replacement.state.fontSize == 14 }
  host.markClosing(["right"], pending: true)
  #expect(MenuSnapshot(ws).fontZoom == nil)
  #expect(ws.performFontZoom("client.font.increase") == false)
}
