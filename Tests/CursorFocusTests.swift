import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

final class CursorTestWindow: NSWindow {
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
  try await wait("active") { filled() && surface.state.isFocused }
  let grid = try #require(surface.state.surfaceSize)
  let cellWidth = CGFloat(grid.cellWidthPixels) / window.backingScaleFactor
  let left = grid.centeredFrame(scale: window.backingScaleFactor).minX
  try await wait("prompt column") { cursor.frame.minX == left + 7 * cellWidth }
  let frozen = try #require(surface.copySnapshot())
  #expect(frozen.column(frozen.cursor) == 7)
  let bar = cursor.frame
  // A shortcut may arrive from another client while AppKit owns an
  // unfinished composition. Clearing a selection must preserve that text.
  view.setMarkedText(
    "日本語", selectedRange: NSRange(location: 2, length: 0),
    replacementRange: NSRange(location: NSNotFound, length: 0))
  view.selectAll(nil)
  try #require(surface.state.surface?.hasSelection() == true)
  surface.sentTerminalKey()
  #expect(view.hasMarkedText())
  #expect(view.attributedSubstring(forProposedRange: view.markedRange(), actualRange: nil)?.string == "日本語")
  view.unmarkText()
  view.selectAll(nil)
  surface.sentTerminalKey()
  #expect(!view.hasMarkedText() && surface.state.surface?.hasSelection() == false)
  try #require(window.makeFirstResponder(nil))
  try await wait("other pane") { outline() }
  #expect(cursor.frame.width > bar.width)
  display.receive(Data("more output".utf8), replay: false)
  try await wait("inactive output") { outline() && cursor.frame.minX > bar.minX }
  #expect(cursor.frame.minX == left + 18 * cellWidth)
  try #require(window.makeFirstResponder(view))
  try await wait("return to pane") { filled() }
  #expect(cursor.animation(forKey: "cursorGlide") == nil)
  window.active = false
  NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
  try await wait("inactive window") { outline() && !surface.state.isFocused }
  try #require(window.makeFirstResponder(nil))
  try #require(window.makeFirstResponder(view))
  try await Task.sleep(for: .milliseconds(60))
  #expect(window.firstResponder === view)
  #expect(!surface.state.isFocused && outline())
  window.active = true
  NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
  try await wait("active window") { filled() && surface.state.isFocused }
  display.receive(Data("\u{1b}[?25l".utf8), replay: false)
  try await wait("application hides cursor") { cursor.isHidden && !display.blinking }
  surface.sentTerminalKey()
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
  ws.local.surfaces["focus"] = surface
  ws.local.connected = true
  ws.prefs["terminal.cursor.smooth"] = "false"
  ws.prefs["terminal.cursor.corners"] = "false"
  ws.prefs[CursorStroke.key] = "2.25"
  ws.updateAppearance()
  #expect(ws.controller.lastConfigurationIssue == nil)
  #expect(!ws.controller.renderedConfig.contains("adjust-cursor-thickness = 2.25"))
  try await wait("fractional bar on live pane") { filled() && cursor.frame.width == 2.25 }
  ws.style = "underline"
  ws.updateAppearance()
  try await wait("fractional underline") { filled() && cursor.frame.height == 2.25 }
  try #require(window.makeFirstResponder(nil))
  try await wait("fractional outline") { outline() && cursor.borderWidth == 2.25 }
  try #require(window.makeFirstResponder(view))
  ws.prefs[CursorStroke.key] = "1"
  ws.updateAppearance()
  #expect(!ws.customCursor && cursor.superlayer == nil)
  ws.prefs[CursorStroke.key] = "0.5"
  ws.updateAppearance()
  try await wait("thin underline") { filled() && cursor.frame.height == 0.5 }
  window.contentView = nil
  try await wait("detach") { !display.blinking && cursor.isHidden }
}

@Test @MainActor func cursorActionsAndSettings() throws {
  _ = NSApplication.shared
  let saved = UserDefaults.standard.object(forKey: "preferences")
  defer { UserDefaults.standard.set(saved, forKey: "preferences") }
  let ws = Workspace()
  ws.prefs = [:]
  func set(_ name: String, _ args: Object) throws {
    let item = try #require(preferences.first { $0.id == "terminal.cursor." + name })
    try #require(ClientActions.accepts(item.action, args))
    ws.change(item, args)
  }

  #expect(ws.cursorThickness == 1 && !ws.customCursor)
  ws.prefs[CursorStroke.key] = "8"
  #expect(ws.cursorThickness == 3)
  ws.prefs[CursorStroke.key] = "nan"
  #expect(ws.cursorThickness == 1)
  try set("thickness", ["value": 1.3])
  #expect(ws.option(CursorStroke.key) == "1.25")
  try set("thickness", ["increase": 2])
  #expect(ws.cursorThickness == 1.75)
  try set("thickness", ["decrease": 12])
  #expect(ws.cursorThickness == 0.5)
  try set("thickness", ["reset": true])
  #expect(ws.option(CursorStroke.key) == "1" && !ws.customCursor)

  try set("blink", ["value": "fast"])
  try set("interval", ["increase": 1])
  #expect(ws.option("terminal.cursor.blink") == "custom" && ws.metric(CursorTiming.key) == 300)
  try set("interval", ["value": 537.3])
  try set("interval", ["decrease": 2])
  #expect(ws.metric(CursorTiming.key) == 437)
  try set("interval", ["increase": -1])
  #expect(ws.metric(CursorTiming.key) == 387)
  try set("interval", ["value": 9999])
  #expect(ws.metric(CursorTiming.key) == 2000)
  try set("blink", ["value": "off"])
  try set("blink", ["value": "custom"])
  #expect(!ws.blinking && ws.metric(CursorTiming.key) == 0)
  try set("interval", ["reset": true])
  #expect(ws.metric(CursorTiming.key) == 500 && ws.option("terminal.cursor.blink") == "custom")

  try set("shader", ["value": "rainbow"])
  #expect(ws.cursorShaderSelection == "off")
  try set("shaders", [:])
  #expect(ws.cursorShaderSelection == "rainbow")
  ws.cursorShaderSelection = "off"
  #expect(ws.option(CursorShader.effect.id) == "rainbow")
  for effect in CursorShader.effect.options {
    ws.cursorShaderSelection = effect
    #expect(ws.cursorShaderSelection == effect)
  }
  try set("shader", [:])
  #expect(ws.cursorShaderSelection == "warp")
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

private struct FocusTestPanes: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    if let tab = ws.tab { LayoutView(ws: ws, tab: tab) }
  }
}

@MainActor func desktopInputWindow(_ addressKey: String) throws -> (Workspace, Saurus.Host, CursorTestWindow) {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  ws.updateAppearance()
  let host = Host("input", "Lab", try #require(env[addressKey]))
  ws.hosts = [host]
  ws.host = host
  let window = CursorTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 860, height: 320), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  ws.window = window
  window.contentView = NSHostingView(rootView: FocusTestPanes(ws: ws).frame(width: 860, height: 320))
  window.orderBack(nil)
  ws.connect(host)
  return (ws, host, window)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_FOCUS_LAB"] != nil))
@MainActor func desktopFocusReports() async throws {
  let (ws, host, window) = try desktopInputWindow("SAURUS_FOCUS_LAB")
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func wait(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<250 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(label) \(host.status) \(ws.notice)", code: 1)
  }
  try await wait("attach") { host.connected && ws.tab?.blocks.count == 2 }
  let tab = try #require(ws.tab)
  ws.select(host, tab)
  let right = try #require(tab.focused?.id)
  let left = try #require(tab.blocks.first(where: { $0.id != right })?.id)
  try await wait("both panes") {
    [left, right].allSatisfy {
      host.surfaces[$0]?.session.readViewportText()?.contains("READY") == true
    }
  }
  let a = try #require(host.surfaces[left])
  let b = try #require(host.surfaces[right])
  try await wait("initial focus") { b.state.isFocused && !a.state.isFocused }
  ws.select(host, tab, block: left)
  try await wait("left") { a.state.isFocused && !b.state.isFocused && host.pendingTabFocus == nil }
  window.active = false
  NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
  try await wait("background") { !a.state.isFocused && !b.state.isFocused }
  window.active = true
  NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
  try await wait("resume") { a.state.isFocused && !b.state.isFocused }
  ws.select(host, tab, block: right)
  try await wait("right") { b.state.isFocused && !a.state.isFocused && host.pendingTabFocus == nil }
  for id in [left, right] { host.terminal("write", ["data": "!"], block: id) }
  try await wait("markers") {
    [a, b].allSatisfy { $0.session.readViewportText()?.contains("DONE") == true }
  }
}
