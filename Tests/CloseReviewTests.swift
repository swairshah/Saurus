import AppKit
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func closeReviewChecksOnlyTheRequestedWork() throws {
  let ws = activityFixture()
  let h = ws.local
  ws.closeItem(h, pane: "shell")
  #expect(ws.pendingClose == nil)
  ws.closeItem(h, tab: "tools")
  #expect(ws.pendingClose == nil)
  ws.closeItem(h, tab: "main")
  let review = try #require(ws.pendingClose)
  #expect(review.programs.map(\.id) == ["build", "review"])
  #expect(review.programs.map(\.reason) == ["Working", "Blocked"])
  ws.closeItem(h, session: "work")
  #expect(ws.pendingClose?.id == review.id)
  #expect(ws.handle(try activityKey("\r", 36, .command)))
  #expect(ws.pendingClose?.id == review.id && h.closingBlocks.isEmpty)
  ws.visitClosingProgram("review")
  #expect(ws.pendingClose == nil && ws.block?.id == "review")
  #expect(ws.recentCloses.isEmpty)
  ws.markPane(h, "quiet", unread: true)
  ws.closeItem(h, session: "work")
  #expect(ws.pendingClose?.programs.map(\.reason) == ["Working", "Blocked", "Unread"])
  ws.cancelClose()
  h.sessions = [activitySession(["", "done", "error", "idle"])]
  ws.perform("pane.close_others", ["block_id": "shell"])
  #expect(ws.pendingClose?.programs.map(\.reason) == ["Done", "Failed"])
}

@Test @MainActor func closeReviewRejectsReplacedOrExpandedGroups() throws {
  let ws = activityFixture()
  let h = ws.local
  ws.extendSelection(h, through: h.sessions[0].tabs[1])
  ws.closeTabs(h, including: "tools")
  let review = try #require(ws.pendingClose)
  #expect(review.title == "Close 2 Tabs?")
  ws.cancelClose()
  #expect(ws.tabSelection?.ids == ["main", "tools"])
  ws.closeTabs(h, including: "tools")
  #expect(review.scopes.map(\.target) == [.tab("tools"), .tab("main")])
  ws.markPane(h, "quiet", unread: true)
  ws.confirmClose()
  #expect(ws.pendingClose?.programs.first?.id == "quiet")
  h.sessions[0].tabs.removeLast()
  ws.confirmClose()
  #expect(ws.pendingClose == nil && ws.notice.contains("changed"))
  ws.notice = ""
  ws.closeItem(h, session: "work")
  h.sessions = [activitySession()]
  ws.confirmClose()
  #expect(ws.pendingClose == nil && ws.notice.contains("changed"))
  ws.notice = ""
  ws.closeItem(h, pane: "review")
  h.connectionGeneration += 1
  ws.confirmClose()
  #expect(ws.pendingClose == nil && ws.notice.contains("changed"))
  #expect(h.closingBlocks.isEmpty && ws.recentCloses.isEmpty)
}

@Test @MainActor func closeReviewClearsHiddenOutputOnVisit() throws {
  let ws = activityFixture()
  let h = ws.local
  let tools = h.sessions[0].tabs[1]
  ws.receive(["type": "saurus.background_output", "block_id": "quiet"], h)
  ws.receive(["type": "saurus.background_output", "block_id": "removed"], h)
  #expect(h.unseenOutput == ["quiet"])
  ws.closeItem(h, tab: tools.id)
  #expect(ws.pendingClose?.programs.map(\.reason) == ["New output"])
  ws.visitClosingProgram("quiet")
  #expect(ws.block?.id == "quiet" && h.unseenOutput.isEmpty)
  ws.closeItem(h, tab: tools.id)
  #expect(ws.pendingClose == nil)
  h.unseenOutput.insert("quiet")
  let prior = h.sessions
  h.sessions[0].tabs.removeLast()
  ws.activityChanges(prior, h)
  #expect(h.unseenOutput.isEmpty)
}

@Test @MainActor func closeReviewAppearance() throws {
  let ws = activityFixture()
  let h = ws.local
  ws.dayTheme = "Buttercream Diner"
  ws.nightTheme = "Charcoal Atelier"
  ws.closeItem(h, tab: "main")
  let review = try #require(ws.pendingClose)
  for dark in [false, true] {
    ws.dark = dark
    let content = HStack(spacing: 0) {
      TabRow(ws: ws, h: h, tab: h.sessions[0].tabs[0]).appearance.frame(width: 165)
        .closeAnchor(ws, h, .tab("main"), edge: .trailing)
      Spacer()
    }
    .padding(12).frame(width: 475, height: 205, alignment: .topLeading)
    .background(ws.tabStrip)
    .closeConfirmation(ws)
    .environment(\.colorScheme, dark ? .dark : .light)
    let renderer = ImageRenderer(content: content)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width == 950 && image.height == 410)
    let card = NSHostingView(rootView: CloseReviewCard(ws: ws, review: review, height: 155))
    #expect(card.fittingSize.width == 270 && card.fittingSize.height <= 155)
    if let output = ProcessInfo.processInfo.environment["SAURUS_ACTIVITY_PROOF"] {
      let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: output + (dark ? "-close-dark.png" : "-close-light.png")))
    }
  }
}

extension WorkspaceInteractionTests {
  @Test @MainActor func clickThroughCloseReview() async throws {
    let ws = activityFixture()
    let h = ws.local
    ws.closeItem(h, tab: "main")
    let frame = CGRect(x: 0, y: 0, width: 600, height: 350)
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    ws.window = window
    let content = TabRow(ws: ws, h: h, tab: h.sessions[0].tabs[0])
      .frame(width: 166).padding(12)
      .frame(width: frame.width, height: frame.height, alignment: .topLeading)
      .background(ws.tabStrip)
      .closeConfirmation(ws)
    window.contentView = NSHostingView(rootView: content)
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(110))
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let mouse = try #require(NSEvent.mouseEvent(
        with: type, location: NSPoint(x: 257, y: frame.height - 68), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      window.sendEvent(mouse)
      try await Task.sleep(for: .milliseconds(35))
    }
    #expect(ws.pendingClose == nil && ws.block?.id == "build")
    #expect(h.closingBlocks.isEmpty && ws.recentCloses.isEmpty)
  }
}
