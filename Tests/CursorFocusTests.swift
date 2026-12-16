import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

private final class CursorTestWindow: NSWindow {
  var active = true
  override var isKeyWindow: Bool { active }
  override var canBecomeKey: Bool { true }
}

@Test @MainActor func cursorFollowsPaneAndWindowFocus() async throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.style = "bar"
  ws.prefs = [
    "terminal.cursor.corners": "true", "terminal.cursor.smooth": "true",
    "terminal.cursor.blink": "custom", "terminal.cursor.interval": "2000",
  ]
  ws.updateAppearance()
  let surface = Surface("focus", bridge: Bridge(""), controller: ws.controller)
  surface.preferences(ws)
  let display = surface.display
  let cursor = display.cursor
  #expect(!display.blinking)
  let window = CursorTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 520, height: 240), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  let root = NSHostingView(rootView: TerminalSurfaceView(context: surface.state))
  window.contentView = root
  window.orderBack(nil)
  defer {
    window.orderOut(nil)
    window.close()
  }
  root.layoutSubtreeIfNeeded()
  func wait(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<150 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw NSError(domain: "Cursor focus: \(step)", code: 1)
  }
  try await wait("mount") { surface.state.surfaceSize != nil }
  let view = try #require(surface.state.attachedPlatformView)
  try #require(window.makeFirstResponder(view))
  display.receive(Data("prompt ".utf8), replay: false)
  func filled() -> Bool {
    display.blinking && cursor.superlayer != nil && !cursor.isHidden
      && cursor.backgroundColor != nil && cursor.borderWidth == 0
  }
  func outline() -> Bool {
    !display.blinking && !cursor.isHidden && cursor.backgroundColor == nil
      && cursor.borderColor != nil && cursor.borderWidth > 0
  }
  try await wait("active") { filled() }
  let bar = cursor.frame
  try #require(window.makeFirstResponder(nil))
  try await wait("other pane") { outline() }
  #expect(cursor.frame.width > bar.width)
  display.receive(Data("more output".utf8), replay: false)
  try await wait("inactive output") { outline() && cursor.frame.minX > bar.minX }
  try #require(window.makeFirstResponder(view))
  try await wait("return to pane") { filled() }
  #expect(cursor.animation(forKey: "cursorGlide") == nil)
  window.active = false
  NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
  try await wait("inactive window") { outline() }
  window.active = true
  NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
  try await wait("active window") { filled() }
  display.receive(Data("\u{1b}[?25l".utf8), replay: false)
  try await wait("application hides cursor") { cursor.isHidden && !display.blinking }
  try #require(window.makeFirstResponder(nil))
  try #require(window.makeFirstResponder(view))
  try await Task.sleep(for: .milliseconds(45))
  #expect(cursor.isHidden && !display.blinking)
  display.receive(Data("\u{1b}[?25h".utf8), replay: false)
  try await wait("application restores cursor") { filled() }
  window.contentView = nil
  try await wait("detach") { !display.blinking && cursor.isHidden }
}
