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
  let original = try #require(cursor.backgroundColor)
  display.receive(Data("\u{1b}[2 q\u{1b}]12;#36".utf8), replay: false)
  display.receive(Data("CC72\u{7}".utf8), replay: false)
  let green = NSColor(Color(terminalHex: "36CC72", wide: ws.wideGamut)).cgColor
  try await wait("steady block in the application color") {
    !display.blinking && cursor.frame.width > bar.width && cursor.backgroundColor == green
  }
  ws.prefs["terminal.cursor.force"] = "true"
  surface.preferences(ws)
  try await wait("force only changes the shape") {
    cursor.frame.width == bar.width && !display.blinking && cursor.backgroundColor == green
  }
  display.receive(Data("\u{1b}[?12h\u{1b}]112\u{1b}\\".utf8), replay: false)
  try await wait("blink and reset color") { filled() && cursor.backgroundColor == original }
  display.receive(Data("\u{1b}[?12l".utf8), replay: false)
  #expect(!display.blinking)
  display.receive(Data("\u{1b}[3 q".utf8), replay: false)
  try await wait("blinking underline request") { filled() }
  display.setExited(true)
  display.receive(Data("\u{1b}cfinal output\u{1b}[?25h".utf8), replay: true)
  display.focusChanged()
  try await Task.sleep(for: .milliseconds(60))
  #expect(cursor.isHidden && !display.blinking)
  #expect(surface.session.readViewportText()?.contains("final output") == true)
  display.setExited(false)
  try await wait("restarted pane") { filled() }
  window.contentView = nil
  try await wait("detach") { !display.blinking && cursor.isHidden }
}

@Test @MainActor func cometGlowsAroundShortMovesAndCleansUp() async throws {
  let parent = CALayer()
  let cell = CGRect(x: 40, y: 40, width: 10, height: 22)
  for delta in [CGPoint(x: 10, y: 0), CGPoint(x: 0, y: -22)] {
    TerminalDisplay.trail(
      from: cell.offsetBy(dx: delta.x, dy: delta.y), to: cell, on: parent, style: "comet")
    let glow = try #require(parent.sublayers?.last as? CAGradientLayer)
    #expect(glow.type == .radial && glow.frame.contains(cell.insetBy(dx: -4, dy: -4)))
    #expect(glow.position == CGPoint(x: cell.midX, y: cell.midY))
    #expect(glow.animation(forKey: "fade") != nil)
  }
  try await Task.sleep(for: .milliseconds(350))
  #expect(parent.sublayers?.isEmpty != false)
}
