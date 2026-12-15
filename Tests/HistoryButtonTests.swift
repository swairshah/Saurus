import AppKit
import SwiftUI
import Testing

@testable import Saurus

@MainActor private final class HistoryProbe: HistoryButton {
  var presented: NSMenu?
  override func showHistory() { presented = historyMenu() }
}

extension WorkspaceInteractionTests {
  @Test @MainActor func historyButtonsPressAndHold() async throws {
    let ws = activityFixture()
    #expect(!ws.showsHistoryButtons)
    let key = "interface.toolbar.navigation_buttons"
    #expect(ws.choices().contains { $0.id == "client.setting." + key })
    ws.prefs[key] = "true"
    #expect(ws.showsHistoryButtons)
    ws.dark = false
    ws.dayTheme = "Buttercream Diner"
    let h = ws.local
    let tab = try #require(h.tab)
    ws.select(h, tab, block: "build")
    ws.select(h, tab, block: "review")
    ws.showActivity()
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 150, height: 466), styleMask: .borderless,
      backing: .buffered, defer: false)
    let view = NSHostingView(rootView: Sidebar(ws: ws).frame(width: 150, height: 466))
    window.contentView = view
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(100))
    view.layoutSubtreeIfNeeded()
    func buttons(in root: NSView) -> [HistoryButton] {
      if let button = root as? HistoryButton { return [button] }
      return root.subviews.flatMap { buttons(in: $0) }
    }
    let buttons = buttons(in: view)
    #expect(buttons.count == 2)
    let back = try #require(buttons.first { !$0.forward })
    let next = try #require(buttons.first { $0.forward })
    #expect(back.isEnabled && !next.isEnabled)
    #expect(back.historyMenu().items.count == 3)
    #expect(back.historyMenu().items[1].title.contains("Codex"))
    func event(_ type: NSEvent.EventType, over btn: NSButton) throws -> NSEvent {
      let point = btn.convert(CGPoint(x: btn.bounds.midX, y: btn.bounds.midY), to: nil)
      return try #require(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1))
    }
    window.sendEvent(try event(.leftMouseDown, over: back))
    window.sendEvent(try event(.leftMouseUp, over: back))
    try await Task.sleep(for: .milliseconds(70))
    view.layoutSubtreeIfNeeded()
    #expect(!ws.activity && next.isEnabled)
    if let path = ProcessInfo.processInfo.environment["SAURUS_HISTORY_PROOF"] {
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    window.sendEvent(try event(.leftMouseDown, over: next))
    window.sendEvent(try event(.leftMouseUp, over: next))
    #expect(ws.activity && ws.block?.id == "review")
    let probe = HistoryProbe(frame: CGRect(x: 0, y: 120, width: 22, height: 24))
    probe.workspace = ws
    view.addSubview(probe)
    probe.mouseDown(with: try event(.leftMouseDown, over: probe))
    try await Task.sleep(for: .milliseconds(480))
    let menu = try #require(probe.presented)
    probe.mouseUp(with: try event(.leftMouseUp, over: probe))
    #expect(ws.activity && ws.block?.id == "review")
    menu.performActionForItem(at: 1)
    #expect(ws.block?.id == "build" && !ws.activity)
    #expect(next.historyMenu().items.last?.title.contains("Activity") == true)
  }
}
