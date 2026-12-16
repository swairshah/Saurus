import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_MOUSE_ADDRESS"] != nil))
@MainActor func desktopMouseReports() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let host = Host("mouse", "Mouse", try #require(env["SAURUS_MOUSE_ADDRESS"]))
  ws.hosts.append(host)
  ws.host = host
  ws.connect(host)
  defer { ws.stop() }
  func waitFor(_ step: String, _ ready: () -> Bool) async throws {
    for _ in 0..<500 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(step) \(host.status) \(ws.notice)", code: 1)
  }
  try await waitFor("connection") { host.connected && host.sessions.first?.tabs.count == 2 }
  let tabs = try #require(host.sessions.first?.tabs)
  let target = try #require(tabs.first { $0.focus == env["SAURUS_MOUSE_BLOCK"] })
  ws.select(host, target)
  let block = try #require(ws.block)
  let surface = try #require(host.surfaces[block.id])
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 680, height: 280),
    styleMask: .borderless, backing: .buffered, defer: false)
  let root = NSHostingView(
    rootView: TerminalSurfaceView(context: surface.state)
      .frame(width: 680, height: 280)
      .onReceive(surface.state.$surfaceSize.compactMap { $0 }) { size in
        if size.columns > 1 && size.rows > 1 { host.attached(block.id, surface) }
      })
  window.contentView = root
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  root.layoutSubtreeIfNeeded()
  try await waitFor("terminal") {
    surface.ready && surface.state.surfaceSize != nil && surface.state.attachedPlatformView != nil
  }
  let view = try #require(surface.state.attachedPlatformView as? AccessibleTerminal)
  surface.state.onOpenURL = { _, _ in true }
  host.terminal("write", ["data": "a"], block: block.id)
  try await waitFor("fixture") {
    surface.session.readViewportText()?.contains("click here") == true
  }
  let grid = try #require(surface.state.surfaceSize)
  func send(_ type: NSEvent.EventType, _ column: Int, _ row: Int) throws {
    let point = view.convert(
      NSPoint(
        x: (CGFloat(column) + (type == .leftMouseDown ? 0.25 : 0.75))
          * CGFloat(grid.cellWidthPixels) / window.backingScaleFactor,
        y: view.bounds.height - (CGFloat(row) + 0.5) * CGFloat(grid.cellHeightPixels)
          / window.backingScaleFactor
      ), to: nil)
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
    )
    #expect(view.pointerCell(event) == TerminalViewportCell(column: column, row: row))
    switch type {
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    case .leftMouseUp: view.mouseUp(with: event)
    default: Issue.record("unexpected mouse event")
    }
  }

  try send(.leftMouseDown, 0, 0)
  #expect(view.pointerGesture != nil)
  try send(.leftMouseDragged, 2, 0)
  try send(.leftMouseDragged, 4, 0)
  try send(.leftMouseUp, 4, 0)
  let region = try #require(surface.state.selectionRegion)
  #expect(region.topLeft.column == 0)
  #expect(region.bottomRight.column == 4)
  try send(.leftMouseDown, 2, 1)
  try send(.leftMouseUp, 2, 1)

  host.terminal("write", ["data": "b"], block: block.id)
  try await waitFor("capture") { surface.state.isMouseCaptured }
  try send(.leftMouseDown, 3, 0)
  #expect(view.pointerGesture == nil)
  try send(.leftMouseUp, 3, 0)
  try await waitFor("mouse bytes") {
    !surface.state.isMouseCaptured && surface.session.readViewportText()?.contains("captured") == true
  }

  // Switching tabs before mouse-up must not commit a stale gesture.
  try send(.leftMouseDown, 1, 0)
  #expect(view.pointerGesture != nil)
  try send(.leftMouseDragged, 6, 0)
  ws.select(host, try #require(tabs.first { $0.id != target.id }))
  #expect(host.tab?.id != target.id)
  try send(.leftMouseUp, 6, 0)
}

@Test @MainActor func mouseSelectionEndpoints() throws {
  func single(_ column: Int, _ row: Int, rectangle: Bool = false, clipped: Bool = false)
    -> TerminalSelectionRegion
  {
    let cell = TerminalViewportCell(column: column, row: row)
    return TerminalSelectionRegion(
      topLeft: cell, bottomRight: cell, columns: 8, rows: 3,
      isRectangle: rectangle, isClippedAtTop: clipped)
  }
  let word = try #require(TerminalPointerGesture.endpoints(single(3, 0)))
  #expect(word.0 == TerminalViewportCell(column: 4, row: 0))
  #expect(word.1 == TerminalViewportCell(column: 3, row: 0))
  let edge = try #require(TerminalPointerGesture.endpoints(single(7, 0)))
  #expect(edge.0 == TerminalViewportCell(column: 0, row: 1))
  #expect(edge.1 == TerminalViewportCell(column: 7, row: 0))
  #expect(TerminalPointerGesture.endpoints(single(7, 2)) == nil)
  #expect(TerminalPointerGesture.endpoints(single(2, 0, rectangle: true)) == nil)
  #expect(TerminalPointerGesture.endpoints(single(0, 1, clipped: true)) == nil)
}
