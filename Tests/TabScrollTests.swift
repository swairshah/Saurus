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
  defer { ws.stop(); window.orderOut(nil) }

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
      let event = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .control,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false,
        keyCode: 48))
      #expect(ws.handle(event))
    }
    #expect(ws.tab?.id == tabs[index].id)
    let id = try #require(ws.block?.id)
    let surface = try #require(h.surfaces[id])
    try await wait("mouse mode") { surface.session.readViewportText()?.contains("READY") == true }
    let view = try #require(surface.state.attachedPlatformView as? AccessibleTerminal)
    let grid = try #require(surface.state.surfaceSize)
    let wheel = PaneWheel()
    wheel.precise = index == 1
    wheel.point = view.convert(CGPoint(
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
