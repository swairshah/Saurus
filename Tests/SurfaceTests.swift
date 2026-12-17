import AppKit
import Foundation
import GhosttyTerminal
import Testing

@testable import Saurus

@Test @MainActor func initialScreenKeepsReplayAndLiveBytesOnTheirOriginalPane() {
  _ = NSApplication.shared
  let ws = Workspace()
  let host = ws.local
  host.workspace = ws
  let first = Surface("pane", bridge: Bridge(""), controller: ws.controller)
  first.preferences(ws)
  host.surfaces["pane"] = first
  func send(_ type: String, _ text: String) {
    ws.receive(["type": type, "block_id": "pane", "data": Data(text.utf8).base64EncodedString()], host)
  }
  first.initialScreen = InitialScreen()
  send("replay", "\u{1b}[?1049")
  send("output", "h")
  #expect(first.initialScreen?.messages.count == 2)
  #expect(!first.display.alternateScreen)
  host.releaseInitialScreen("pane", first)
  #expect(first.initialScreen == nil)
  #expect(first.display.alternateScreen)

  first.initialScreen = InitialScreen()
  send("replay", "\u{1b}[?1049h")
  let replacement = Surface("pane", bridge: Bridge(""), controller: ws.controller)
  replacement.preferences(ws)
  host.surfaces["pane"] = replacement
  host.releaseInitialScreen("pane", first)
  #expect(!replacement.display.alternateScreen)
}

@Test @MainActor func measuredMountStartsInputBeforeReflowAndReleasesOneScreen() async {
  let output = SurfaceOutput()
  let view = TerminalGridMetrics(
    columns: 110, rows: 31, widthPixels: 1100, heightPixels: 620,
    cellWidthPixels: 10, cellHeightPixels: 20)
  let provisional = InMemoryTerminalViewport(columns: 80, rows: 24)
  var measured = InMemoryTerminalViewport(columns: 110, rows: 31, cellWidthPixels: 10)
  var requests = [[String: Int]]()
  var screens = 0
  func mount() -> Bool {
    output.mountMeasured(view, onReady: { screens += 1 }) { requests.append($0) }
  }
  output.resize(nil, "a", provisional)
  #expect(!mount())
  output.measure(nil, "a", measured)
  #expect(!mount())  // Incomplete cell pixels.
  measured.cellHeightPixels = 20
  output.measure(nil, "a", measured)
  #expect(mount())
  #expect(!mount())
  #expect(requests == [["cols": 110, "rows": 31, "cell_width_px": 10, "cell_height_px": 20]])
  // The window changes size before the parser reports its first real grid.
  var newer = measured
  newer.columns = 100
  output.measure(nil, "a", newer)
  output.resize(nil, "a", provisional)
  output.resize(nil, "a", measured)
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  #expect(screens == 0)
  output.resize(nil, "a", newer)
  output.resize(nil, "a", newer)
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  #expect(screens == 1)
}

@Test @MainActor func replayWaitsForParserGrid() async {
  let a = SurfaceOutput()
  let b = SurfaceOutput()
  let size = ["cols": 110, "rows": 31]
  let ready = InMemoryTerminalViewport(columns: 110, rows: 31)
  a.resize(nil, "a", InMemoryTerminalViewport(columns: 80, rows: 24))
  b.resize(nil, "b", ready)
  var retries = 0
  var mounted = [[String: [String: Int]]]()
  SurfaceOutput.mount([("a", a, size), ("b", b, size)], retry: { retries += 1 }) {
    mounted.append($0)
  }
  #expect(mounted == [["b": size]])
  a.resize(nil, "a", ready)
  a.resize(nil, "a", ready)
  await withCheckedContinuation { done in
    DispatchQueue.main.async { done.resume() }
  }
  #expect(retries == 1)
  SurfaceOutput.mount([("a", a, size)], retry: { retries += 1 }) { mounted.append($0) }
  #expect(mounted == [["b": size], ["a": size]])
}

@Test @MainActor func splitMountCombinesStaggeredParserGrids() async {
  let a = SurfaceOutput()
  let b = SurfaceOutput()
  let size = ["cols": 50, "rows": 12]
  let grid = InMemoryTerminalViewport(columns: 50, rows: 12)
  let panes = [("a", a, size), ("b", b, size)]
  var waits = 0
  var retries = 0
  var mounted = [[String: [String: Int]]]()
  func mount() {
    SurfaceOutput.mount(panes, waitForSiblings: { waits += 1 }, retry: { retries += 1 }) {
      mounted.append($0)
    }
  }
  a.resize(nil, "a", grid)
  mount()
  #expect(waits == 1 && mounted.isEmpty)
  b.resize(nil, "b", grid)
  await withCheckedContinuation { done in
    DispatchQueue.main.async { done.resume() }
  }
  #expect(retries == 1)
  mount()
  #expect(waits == 1)
  #expect(mounted == [["a": size, "b": size]])
}

@Test func terminalResizeWaitsForBothCellMeasurements() throws {
  var size = InMemoryTerminalViewport(columns: 80, rows: 24)
  for width: UInt32 in [0, 9] {
    size.cellWidthPixels = width
    let args = try #require(SurfaceOutput.resizeArguments(size))
    #expect(args == ["cols": 80, "rows": 24])
  }
  size.cellHeightPixels = 19
  let args = try #require(SurfaceOutput.resizeArguments(size))
  #expect(args["cell_width_px"] == 9)
  #expect(args["cell_height_px"] == 19)
  let grid = ["cols": 80, "rows": 24]
  #expect(!SurfaceOutput.needsResize(from: args, to: grid))
  #expect(SurfaceOutput.needsResize(from: grid, to: args))
  #expect(SurfaceOutput.needsResize(from: args, to: ["cols": 81, "rows": 24]))
  size.rows = 1
  #expect(SurfaceOutput.resizeArguments(size) == nil)
}

@Test func terminalCellPixelsFollowParserReflow() {
  let initial = InMemoryTerminalViewport(columns: 120, rows: 42, cellWidthPixels: 14, cellHeightPixels: 28)
  let larger = InMemoryTerminalViewport(columns: 74, rows: 26, cellWidthPixels: 23, cellHeightPixels: 44)
  let first = InMemoryTerminalViewport(columns: 120, rows: 42)
  let second = InMemoryTerminalViewport(columns: 74, rows: 26)
  var grid = SurfaceOutput.Grid(parser: first, measured: initial)
  #expect(grid.nextResize() == nil)  // No live subscription yet.
  grid.sent = SurfaceOutput.resizeArguments(initial)
  #expect(grid.nextResize() == nil)

  // AppKit first. Never resize the PTY while Ghostty still uses the old grid.
  grid.measured = larger
  #expect(grid.nextResize() == nil)
  grid.parser = second
  #expect(grid.nextResize() == SurfaceOutput.resizeArguments(larger))
  #expect(grid.nextResize() == nil)

  // IO first. Forward the new grid, then add its measured pixels exactly once.
  grid.parser = first
  #expect(grid.nextResize() == ["cols": 120, "rows": 42])
  grid.measured = initial
  #expect(grid.nextResize() == SurfaceOutput.resizeArguments(initial))
  grid.measured?.cellHeightPixels = 29
  #expect(grid.nextResize()?["cell_height_px"] == 29)
  grid.measured?.cellWidthPixels = 0
  #expect(grid.nextResize() == nil)
  #expect(grid.sent?["cell_height_px"] == 29)
}

@Test func linkDecisions() throws {
  let app = try #require(URL(string: "test-saurus://example.local/file"))
  let web = try #require(URL(string: "https://example.local/file"))
  let mail = try #require(URL(string: "mailto:dev@example.local?subject=Review%20request"))
  for mode in ["ask", "always", "never"] {
    #expect(TerminalLink.decision(mail.absoluteString, policy: mode) == .open(mail))
  }
  #expect(TerminalLink.decision(web.absoluteString, policy: "never") == .open(web))
  #expect(TerminalLink.decision(app.absoluteString, policy: "ask") == .confirm(app))
  #expect(TerminalLink.decision(app.absoluteString, policy: "always") == .open(app))
  #expect(TerminalLink.decision(app.absoluteString, policy: "never") == .ignore)
  for link in [
    "mailto://example.local", "mailto:dev@example.local?subject=x%0ay",
    "file:///tmp/foo", "https://user:pass@example.local", "missing scheme",
    "javascript:void(0)", "data:text/plain,hello", "foo:bar\r",
  ] {
    #expect(TerminalLink.decision(link, policy: "always") == .ignore)
  }
}

@Test func selectionCornersFollowOuterEdges() {
  let cell = CGSize(width: 10, height: 20)
  func selection(
    _ first: Int, _ last: Int, rows: Int = 3, box: Bool = false,
    top: Bool = false, bottom: Bool = false
  ) -> TerminalSelectionRegion {
    TerminalSelectionRegion(
      topLeft: .init(column: first, row: 0), bottomRight: .init(column: last, row: rows - 1),
      columns: 10, rows: rows, isRectangle: box, isClippedAtTop: top, isClippedAtBottom: bottom)
  }
  func corners(_ s: TerminalSelectionRegion) -> [HighlightGeometry.Corner] {
    HighlightGeometry.corners(s, cell: cell)
  }
  #expect(corners(selection(2, 5, rows: 1)).count == 4)
  #expect(corners(selection(2, 5, box: true)).count == 4)
  #expect(corners(selection(2, 5)).count == 6)
  #expect(corners(selection(8, 2, rows: 2)).count == 8)
  #expect(corners(selection(0, 9)).count == 4)
  #expect(corners(selection(0, 9, top: true)).count == 2)
  #expect(corners(selection(0, 9, top: true, bottom: true)).isEmpty)
  let path = HighlightGeometry.cutouts(selection(1, 4, rows: 1), cell: cell)
  #expect(path.contains(CGPoint(x: 10.1, y: 0.1)))
  #expect(!path.contains(CGPoint(x: 11, y: 8)))
  #expect(!path.contains(CGPoint(x: 42, y: 10)))
}

@Test func selectionRects() {
  let cell = CGSize(width: 10, height: 20)
  func rects(_ rectangle: Bool) -> [CGRect] {
    let selection = TerminalSelectionRegion(
      topLeft: .init(column: 2, row: 1), bottomRight: .init(column: 5, row: 4), columns: 10,
      rows: 6, isRectangle: rectangle)
    return HighlightGeometry.rects(selection, cell: cell)
  }
  #expect(rects(true) == [CGRect(x: 20, y: 20, width: 40, height: 80)])
  #expect(
    rects(false) == [
      CGRect(x: 20, y: 20, width: 80, height: 20), CGRect(x: 0, y: 40, width: 100, height: 40),
      CGRect(x: 0, y: 80, width: 60, height: 20),
    ])
}

@Test func openDestinationPolicy() throws {
  func parse(_ raw: String, _ remote: Bool = true) -> OpenDestination? {
    OpenDestination.parse(raw, remote: remote, policy: "ask")
  }
  let local = try #require(URL(string: "http://localhost:8080/example?q=ab"))
  #expect(parse(local.absoluteString) == .forward(local, 8080))
  #expect(parse(local.absoluteString, false) == .web(local))
  let file = URL(fileURLWithPath: "/tmp/notes #1.txt")
  #expect(parse(file.absoluteString) == .file(file))
  #expect(PreviewLink.explicit(file.absoluteString) == .file(file.path))
  let web = try #require(URL(string: "https://example.invalid/"))
  #expect(parse(web.absoluteString) == .web(web))
  for str in [
    "file://server/path", "file:///tmp/n%00ame", "file:///tmp/notes?redirect=true",
    "http://localhost:65536/", "https://name:p@example.invalid/", "javascript:alert(1)",
    "data:text/plain,x",
  ] {
    #expect(parse(str) == nil)
  }
}

@Test @MainActor func focusedClipboardPolicy() {
  let item = ClipboardReadAccess.preference
  #expect(settingsPreferences.filter { $0.id == item.id }.count == 1)
  #expect(!preferences.contains { $0.action == item.action })
  #expect(item.options == ["ask", "allow", "deny"])
  for policy in ClipboardReadAccess.allCases {
    for kind in [TerminalClipboardRequestKind.osc52Read, .osc52Write, .paste] {
      #expect(policy.decide(kind, focused: false) == .deny)
    }
    #expect(policy.decide(.paste, focused: true) == .prompt)
    #expect(policy.decide(.osc52Write, focused: true) == .prompt)
  }
  #expect(ClipboardReadAccess.ask.decide(.osc52Read, focused: true) == .prompt)
  #expect(ClipboardReadAccess.allow.decide(.osc52Read, focused: true) == .allow)
  #expect(ClipboardReadAccess.deny.decide(.osc52Read, focused: true) == .deny)

  let ws = Workspace()
  for raw in ["ask", "allow", "deny", "unknown"] {
    ws.prefs = [item.id: raw]
    ws.updateAppearance()
    #expect(ws.controller.lastConfigurationIssue == nil)
    let engine = raw == "deny" ? "deny" : "ask"
    #expect(ws.controller.renderedConfig.contains("clipboard-read = \(engine)"))
  }
}
