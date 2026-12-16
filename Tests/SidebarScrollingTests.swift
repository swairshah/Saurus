import AppKit
import SwiftUI
import Testing

@testable import Saurus

// Let AppKit deliver an actual drag to the sidebar, including an interval
// where the pointer stays still and the original row has left the viewport.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_LONG_REORDER_LAB"] == "1"))
@MainActor func scrollingSidebarReorder() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [SidebarGrid.key: "13"]
  ws.horizontal = false
  ws.dark = false
  ws.width = 167
  let host = Host("lab", "Lab", try #require(env["SAURUS_REORDER_ADDRESS"]))
  ws.hosts = [host]
  ws.host = host
  ws.connect(host)
  defer { ws.stop() }
  func waitFor(_ name: String, test: () -> Bool) async throws {
    for _ in 0..<200 {
      if test() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain: name + " " + ws.notice + " " + host.status + " "
        + host.sessions.map { $0.tabs.map(\.label).joined(separator: ",") }.joined(separator: " / "),
      code: 1)
  }
  try await waitFor("connections") {
    host.connected && host.sessions.count == 2 && host.sessions.first?.tabs.count == 22
  }
  let first = host.sessions[0].tabs
  ws.select(host, first[0])
  try await waitFor("selected") { host.pendingTabFocus == nil && host.tab?.id == first[0].id }
  let height: CGFloat = 414
  let frame = CGRect(x: 0, y: 0, width: 167, height: height)
  let window = NSWindow(
    contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
  let view = NSHostingView(
    rootView: Sidebar(ws: ws).frame(width: 167, height: height).background(ws.chrome))
  window.contentView = view
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  try await Task.sleep(for: .milliseconds(200))
  view.layoutSubtreeIfNeeded()
  func scrollingView(_ v: NSView) -> NSScrollView? {
    if let found = v as? NSScrollView { return found }
    for child in v.subviews { if let match = scrollingView(child) { return match } }
    return nil
  }
  let scroll = try #require(scrollingView(view))
  func event(_ type: NSEvent.EventType, _ y: CGFloat, x: CGFloat = 55) async throws {
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: height - y), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    window.sendEvent(event)
    try await Task.sleep(for: .milliseconds(50))
    view.layoutSubtreeIfNeeded()
  }
  func proof(_ label: String) throws {
    if let dir = env["SAURUS_REORDER_RENDER"] {
      let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: image)
      try image.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: dir).appendingPathComponent(label + ".png"))
    }
  }
  func offset() -> CGFloat { scroll.contentView.bounds.minY }
  func maximum() -> CGFloat {
    (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
  }
  let bottom = height - SidebarGrid.footer - 13
  let top = SidebarGrid.top + 13
  let grid = ws.sidebarGrid
  let firstCenter = SidebarGrid.top + grid.host + grid.gap + grid.pitch + grid.row / 2
  let start = firstCenter + grid.pitch
  // One machine, two session headings and 23 tabs. No inter-host spacer.
  let contentHeight = grid.host + (2 + 23) * grid.pitch
  let viewportHeight = height - SidebarGrid.top - SidebarGrid.footer
  #expect(abs(offset()) < 1)
  #expect(maximum() == contentHeight - viewportHeight)
  try await event(.leftMouseDown, start)
  try await event(.leftMouseDragged, start + 6)
  try await event(.leftMouseDragged, bottom)
  try await waitFor("scroll down") { offset() >= maximum() - 1 }
  try await Task.sleep(for: .milliseconds(250))
  try proof("held-at-bottom")
  try await event(.leftMouseUp, bottom)
  try await waitFor("background tab transfer") { host.sessions.last?.tabs.last?.id == first[1].id }
  #expect(host.tab?.id == first[0].id)
  #expect(abs(offset() - maximum()) < 1)
  try await Task.sleep(for: .milliseconds(320))
  try proof("released")
  try await event(.leftMouseDown, bottom)
  try await event(.leftMouseDragged, bottom - 6)
  try await event(.leftMouseDragged, top)
  try await waitFor("scroll up") { offset() < 1 }
  try await Task.sleep(for: .milliseconds(250))
  try proof("held-at-top")
  try await event(.leftMouseDragged, firstCenter)
  try await event(.leftMouseUp, firstCenter)
  try await waitFor("back at start") { host.sessions.first?.tabs.first?.id == first[1].id }
  #expect(host.tab?.id == first[0].id)
}
