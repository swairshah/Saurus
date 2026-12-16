import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

private final class ScrollTestWindow: NSWindow {
  override var isKeyWindow: Bool { true }
  override var canBecomeKey: Bool { true }
}

private final class PaneWheel: NSEvent {
  var point = CGPoint.zero
  var precise = true
  override var type: EventType { .scrollWheel }
  override var locationInWindow: NSPoint { point }
  override var modifierFlags: ModifierFlags { [] }
  override var hasPreciseScrollingDeltas: Bool { precise }
  override var isDirectionInvertedFromDevice: Bool { true }
  override var phase: Phase { precise ? .began : [] }
  override var momentumPhase: Phase { [] }
  override var scrollingDeltaX: CGFloat { 0 }
  override var scrollingDeltaY: CGFloat { precise ? 52 : 1 }
}

private struct ScrollTestTabs: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    if let tab = ws.tab { LayoutView(ws: ws, tab: tab) }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_WHEEL_ADDRESS"] != nil))
@MainActor func scrollImmediatelyAfterTabSwitch() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  ws.updateAppearance()
  let h = Host("wheel", "Lab", try #require(env["SAURUS_WHEEL_ADDRESS"]))
  ws.hosts.append(h)
  let window = ScrollTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 800, height: 540),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  let content = NSHostingView(rootView: ScrollTestTabs(ws: ws).frame(width: 800, height: 540))
  window.contentView = content
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  ws.connect(h)
  defer {
    ws.stop()
    window.orderOut(nil)
  }

  func wait(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  try await wait("tabs") { h.connected && ws.tabOrder.count == 2 }
  let tabs = ws.tabOrder.map(\.1)
  ws.select(h, tabs[0])
  try await wait("first tab") { h.surfaces[ws.block?.id ?? ""]?.ready == true }
  for index in [1, 0] {
    if index == 1 {
      ws.select(h, tabs[index])
    } else {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .control,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false,
          keyCode: 48))
      #expect(ws.handle(event))
    }
    #expect(ws.tab?.id == tabs[index].id)
    let id = try #require(ws.block?.id)
    let surface = try #require(h.surfaces[id])
    // A retained terminal already has READY in memory before SwiftUI has
    // switched the window's content. Check focus at the first mounted frame.
    try await wait("mounted mouse mode") {
      surface.state.attachedPlatformView?.window === window
        && surface.session.readViewportText()?.contains("READY") == true
    }
    let view = try #require(surface.state.attachedPlatformView as? AccessibleTerminal)
    let grid = try #require(surface.state.surfaceSize)
    let wheel = PaneWheel()
    wheel.precise = index == 1
    wheel.point = view.convert(
      CGPoint(
        x: CGFloat(grid.cellWidthPixels) * 14.5 / window.backingScaleFactor,
        y: view.bounds.height - CGFloat(grid.cellHeightPixels) * 6.5 / window.backingScaleFactor),
      to: nil)
    #expect(window.firstResponder === view)
    #expect(!ws.handleSidebarGesture(wheel))
    view.scrollWheel(with: wheel)
    try await wait("wheel report") { surface.session.readViewportText()?.contains("WHEEL") == true }
    let text = try #require(surface.session.readViewportText())
    #expect(text.contains("WHEEL 64 15 7"), "First report \(text.prefix(70))")
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_COPY_ADDRESS"] != nil))
@MainActor func desktopCopyViewport() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  ws.updateAppearance()
  let h = Host("copy", "Lab", try #require(env["SAURUS_COPY_ADDRESS"]))
  ws.hosts.append(h)
  let window = ScrollTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 800, height: 540),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  let content = NSHostingView(rootView: ScrollTestTabs(ws: ws).frame(width: 800, height: 540))
  window.contentView = content
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  ws.connect(h)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func wait(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  func press(_ letter: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: letter,
        charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code))
    #expect(ws.handle(event))
  }
  try await wait("tabs") { h.connected && ws.tabOrder.count == 1 }
  ws.select(h, ws.tabOrder[0].1)
  try await wait("ready") {
    h.surfaces[ws.block?.id ?? ""]?.session.readViewportText()?.contains("READY") == true
  }
  let s = try #require(h.surfaces[ws.block?.id ?? ""])
  h.terminal("write", ["base64": Data("start\n".utf8).base64EncodedString()])
  try await wait("output") {
    s.session.readViewportText()?.contains("workspace > completed") == true
      && (s.state.scrollbar?.total ?? 0) > 110
  }
  let start = ProcessInfo.processInfo.systemUptime
  try press("c", 8, [.command, .shift])
  let live = try #require(ws.copyBuffer)
  print("Copy mode opened synchronously in \((ProcessInfo.processInfo.systemUptime-start)*1000) ms")
  #expect(live.lines[live.cursor.row] == "workspace > completed")
  #expect(live.cursor.col == "workspace > completed".count - 1)
  #expect(live.page == Int(s.state.surfaceSize?.rows ?? 0))
  try press("g", 5)
  #expect(ws.copyBuffer?.cursor.row == 0)
  try await wait("active colors") {
    ws.copyBuffer?.spans(live.cursor.row).first?.style.ink == .rgb(0x0c2238)
  }
  let firstLine = try #require(live.lines.firstIndex { $0.hasPrefix("line 001") })
  try await wait("colors after jumping to history") {
    ws.copyBuffer?.spans(firstLine).first?.style.ink == .index(1)
  }
  #expect(ws.copyBuffer?.cursor.row == 0)
  #expect(ws.copyBuffer?.styledPages.count == 2)
  try press("q", 12)
  #expect(s.state.scrollToRow(5))
  try await wait("scrollbar") { s.state.scrollbar?.offset == 5 }
  let visible = try #require(s.session.readViewportText())
  try press("c", 8, [.command, .shift])
  let scrolled = try #require(ws.copyBuffer)
  #expect(scrolled.top == 5 && scrolled.cursor.row == 5)
  let displayed = scrolled.lines.dropFirst(scrolled.top).prefix(scrolled.page).joined(
    separator: "\n")
  #expect(displayed == visible)
  try press("v", 9, .shift)
  try press("j", 38)
  let expected = visible.components(separatedBy: "\n").prefix(2).joined(separator: "\n") + "\n"
  #expect(ws.copyBuffer?.selected == expected)
  try await wait("scrollback colors") {
    ws.copyBuffer?.spans(scrolled.top).first?.style.ink == .index(1)
  }
  #expect(ws.copyBuffer?.spans(scrolled.top).first?.style.bold == true)
  #expect(ws.copyBuffer?.selected == expected)
  try press("g", 5, .shift)
  #expect(ws.copyBuffer?.cursor.row == scrolled.lines.count - 1)
  try press("q", 12)
  try await Task.sleep(for: .milliseconds(160))
  #expect(ws.copyBuffer == nil)
  #expect(s.state.scrollbar?.offset == 5)
  #expect(s.session.readViewportText() == visible)

  try press("c", 8, [.command, .shift])
  try press("v", 9)
  try press("j", 38)
  let selection = try #require(ws.copyBuffer?.selected)
  #expect(selection.contains("/workspace/milestones/"))
  let original = try #require(ws.copyBuffer?.columns)
  func resize(_ width: CGFloat) {
    content.rootView = ScrollTestTabs(ws: ws).frame(width: width, height: 540)
    window.setContentSize(CGSize(width: width, height: 540))
    content.layoutSubtreeIfNeeded()
  }
  resize(230)
  try await wait("narrow") { (ws.copyBuffer?.columns ?? original) < 38 }
  #expect(ws.copyBuffer?.selected == selection)
  #expect((ws.copyBuffer?.lines.count ?? 0) > scrolled.lines.count)
  h.terminal("write", ["base64": Data("more output\n".utf8).base64EncodedString()])
  try await wait("background output") {
    s.state.surface?.readScreenText()?.contains("more output") == true
  }
  resize(800)
  try await wait("wide") { ws.copyBuffer?.columns == original }
  #expect(ws.copyBuffer?.lines == scrolled.lines)
  #expect(ws.copyBuffer?.selected == selection)
  try press("q", 12)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PROMPTS_ADDRESS"] != nil))
@MainActor func jumpAcrossReplayedAndLivePrompts() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  ws.prefs = [:]
  ws.shortcutOverrides = [:]
  ws.updateAppearance()
  let host = Host("prompts", "Lab", try #require(env["SAURUS_PROMPTS_ADDRESS"]))
  ws.hosts.append(host)
  let window = ScrollTestWindow(
    contentRect: CGRect(x: 0, y: 0, width: 800, height: 540),
    styleMask: .borderless, backing: .buffered, defer: false)
  ws.window = window
  window.contentView = NSHostingView(rootView: ScrollTestTabs(ws: ws).frame(width: 800, height: 540))
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  ws.connect(host)
  defer {
    ws.stop()
    window.orderOut(nil)
  }
  func text() -> String {
    host.surfaces[ws.block?.id ?? ""]?.session.readViewportText() ?? ""
  }
  func wait(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(step) \(host.status) \(ws.notice) \(text().prefix(84))", code: 1)
  }
  func jump(_ previous: Bool) throws {
    let key = previous ? "\u{f700}" : "\u{f701}"
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, characters: key,
      charactersIgnoringModifiers: key, isARepeat: false, keyCode: previous ? 126 : 125))
    try #require(ws.handle(event))
  }

  try await wait("session") { host.connected && ws.tabOrder.count == 1 }
  ws.select(host, ws.tabOrder[0].1)
  for phase in ["saved", "live"] {
    if phase == "live" {
      ws.perform("client.scroll.bottom")
      host.terminal("write", ["data": "next\r"])
    }
    try await wait("\(phase) shell output") { text().contains("end-\(phase)") }
    try jump(true)
    try await wait("\(phase) previous") { text().hasPrefix("\(phase)-prompt-") }
    let first = String(text().prefix(16))
    try jump(true)
    try await wait("\(phase) older") {
      text().hasPrefix("\(phase)-prompt-") && !text().hasPrefix(first)
    }
    try jump(false)
    try await wait("\(phase) next") { text().hasPrefix(first) }
  }
}
