import AppKit
import SwiftUI
import Testing

@testable import Saurus

private func previewTab(_ name: String, _ panes: [Object]) -> Saurus.Tab {
  Saurus.Tab([
    "label": name, "window_id": "tab", "focused_block_id": panes.first?.text("block_id") ?? "",
    "layers": [["layer_id": "layer", "blocks": panes]],
  ])
}

private let shellPreview = previewTab(
  "",
  [
    [
      "block_id": "sh", "program": "zsh", "cwd": "~/work/projects/agent-swarms",
    ]
  ])
private let splitPreview = previewTab(
  "eval side-by-side",
  [
    [
      "block_id": "a", "program": "claude", "state": "working", "status_count": 2,
      "cwd": "/private/tmp/claude-501/s/scratchpad/sbs/ledger-claude",
      "status_rows": [
        [
          "state": "working", "title": "Code-review and Approvals classifier evals",
          "msg": "1 shell still running", "app": "claude",
        ],
        [
          "id": "eval", "state": "working", "title": "Start the first eval run of 18 reviews",
          "effective_app": "claude",
        ],
      ],
    ],
    [
      "block_id": "b", "program": "pi", "state": "done", "title": "Pi - ledger-pi",
      "cwd": "/private/tmp/claude-501/s/scratchpad/sbs/ledger-pi",
    ],
  ])

@Test @MainActor func tabTooltipContents() {
  let ws = Workspace()
  let shell = TabTooltip(ws, host: ws.local, tab: shellPreview)
  #expect(shell.rows.isEmpty)
  #expect(shell.title == TerminalTitle(name: "zsh", path: "~/work/projects/agent-swarms"))
  let split = TabTooltip(ws, host: ws.local, tab: splitPreview)
  #expect(split.title.text == "eval side-by-side")
  #expect(split.rows.map(\.icon) == ["claude-code", "claude-code", "pi"])
  #expect(split.rows.map(\.depth) == [0, 1, 0])
  #expect(split.rows.map(\.state) == ["working", "working", "done"])
  #expect(split.rows.first?.message == "1 shell still running")
  #expect(split.rows.last?.path.hasSuffix("ledger-pi") == true)
  let single = previewTab(
    "",
    [
      [
        "program": "claude", "status_title": "Recent updates", "message": "Recent updates",
        "state": "done", "cwd": "~/work",
      ]
    ])
  let summary = TabTooltip(ws, host: ws.local, tab: single)
  #expect(summary.title.text == "Recent updates")
  #expect(summary.rows.first?.message == "")
  #expect(summary.rows.first?.path == "~/work")
  ws.local.closingBlocks.insert("a")
  #expect(TabTooltip(ws, host: ws.local, tab: splitPreview).rows.count == 1)
}

@Test func tabTooltipPosition() {
  let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
  let card = CGSize(width: 280, height: 130)
  func origin(_ edge: Edge, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
    TabTooltipPlacement(row: CGRect(x: x, y: y, width: 172, height: 30), edge: edge)
      .origin(in: bounds, size: card)
  }
  #expect(origin(.trailing, 10, 70) == CGPoint(x: 186, y: 70))
  #expect(origin(.leading, 618, 70) == CGPoint(x: 334, y: 70))
  #expect(origin(.bottom, 618, 10) == CGPoint(x: 512, y: 44))
  #expect(origin(.top, 80, 560) == CGPoint(x: 80, y: 426))
  #expect(origin(.trailing, 10, 550) == CGPoint(x: 186, y: 462))
}

@Test @MainActor func tabTooltipDwellAndCancellation() {
  let hover = TabTooltipHover()
  let first = UUID()
  let second = UUID()
  let start = ContinuousClock.now
  func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }
  hover.enter(first, at: start)
  hover.revealIfDue(at: at(80))
  #expect(hover.visible == nil)
  hover.leave(first, at: at(80))
  hover.enter(second, at: at(80))
  hover.revealIfDue(at: at(529))
  #expect(hover.visible == nil)
  hover.revealIfDue(at: at(530))
  #expect(hover.visible == second)
  hover.enter(first, at: at(540))
  hover.leave(second, at: at(541))
  hover.revealIfDue(at: at(594))
  #expect(hover.visible == nil)
  hover.revealIfDue(at: at(595))
  #expect(hover.visible == first)
  hover.leave(first, at: at(600))
  hover.enter(second, at: at(950))
  hover.revealIfDue(at: at(1399))
  #expect(hover.visible == nil)
  hover.dismiss()
  hover.revealIfDue(at: at(1500))
  #expect(hover.visible == nil)
}

private final class TooltipWindow: NSWindow {
  var point = CGPoint(x: 330, y: 343)
  override var mouseLocationOutsideOfEventStream: NSPoint { point }
  override var isKeyWindow: Bool { true }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_TOOLTIP_RENDER"] != nil))
@MainActor func tabTooltipWindow() async throws {
  _ = NSApplication.shared
  let dir = URL(
    fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SAURUS_TOOLTIP_RENDER"]))
  let ws = Workspace()
  ws.prefs = [:]
  ws.dark = false
  ws.sidebar = true
  ws.dayTheme = "Buttercream Diner"
  ws.nightTheme = "Charcoal Atelier"
  let window = TooltipWindow(
    contentRect: CGRect(x: 0, y: 0, width: 535, height: 405),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.alphaValue = 0
  window.acceptsMouseMovedEvents = true
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  let long = previewTab(
    "",
    [
      [
        "block_id": "c", "program": "Antigravity", "state": "done",
        "cwd": "~/work/projects/agent-swarms",
        "message": String(
          repeating: "Updated the comparison, ran the integration tests and saved the results. ",
          count: 4),
      ]
    ])
  for (name, tab) in [
    ("split", splitPreview), ("shell", shellPreview), ("long", long), ("dark", splitPreview),
  ] {
    ws.dark = name == "dark"
    let view = NSHostingView(
      rootView: HStack(spacing: 0) {
        ScrollView {
          TabRow(ws: ws, h: ws.local, tab: tab).frame(width: 172).padding(.top, 48)
        }.frame(width: 192).background(ws.tabStrip)
        ws.chrome
      }.frame(width: 535, height: 405).tabTooltips(ws).environment(\.appearsActive, true))
    window.contentView = view
    let responder = window.firstResponder
    try await Task.sleep(for: .milliseconds(180))
    view.layoutSubtreeIfNeeded()
    func move(_ x: CGFloat, entering: Bool = false) throws {
      let event = try #require(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: NSPoint(x: x, y: 405 - 62), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
      window.point = event.locationInWindow
      // The window server does not synthesize tracking events for an invisible window.
      if entering {
        let entered = try #require(
          NSEvent.enterExitEvent(
            with: .mouseEntered, location: window.point, modifierFlags: [],
            timestamp: event.timestamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0,
            userData: nil))
        view.mouseEntered(with: entered)
      }
      window.sendEvent(event)
      view.mouseMoved(with: event)
    }
    try move(330, entering: true)
    try await Task.sleep(for: .milliseconds(45))
    try move(75, entering: true)
    try await Task.sleep(for: .milliseconds(620))
    #expect(ws.tabTooltip.visible != nil, "\(name)")
    #expect(window.firstResponder === responder)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(
      to: dir.appendingPathComponent(name + ".png"))
    try move(name == "shell" ? 163 : 330)
    try await Task.sleep(for: .milliseconds(100))
    #expect(ws.tabTooltip.visible == nil)
    try move(330)
    window.contentView = nil
  }
}
