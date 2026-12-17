import SwiftUI
import Testing
import TerminalStream

@testable import Saurus

@Test func canvasViewportRetainsBlankRowsAndDropsHistory() throws {
  var screen = CanvasScreen(size: ["columns": 80, "rows": 4])
  let region = VTRegion(rows: screen.rows)
  let full = "old\r\n\u{1b}[31mred\u{1b}[0m\r\n界\r\n\r\n"
  screen.read(try #require(region.extract(full)))
  #expect(screen.runs.map(\.text) == ["red", "界"])
  #expect(screen.runs.map(\.y) == [0, 1])
  #expect(screen.runs.first?.style.ink == .index(1))
  #expect(region.extract("cut\r\nshort", part: .suffix) == nil)
  screen.read(try #require(region.extract("partial\n\n\n\nlast", part: .suffix)))
  #expect(screen.runs.map(\.text) == ["last"])
  #expect(screen.runs.first?.y == 3)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_CANVAS_ADDRESS"] != nil))
@MainActor func canvasRemoteViewport() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  let host = Saurus.Host("canvas", "Lab", try #require(env["SAURUS_CANVAS_ADDRESS"]))
  ws.hosts.append(host)
  let sampler = CanvasSampler()
  defer { sampler.stop(); ws.stop() }
  ws.connect(host)
  func wait(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(12)) }
    try #require(ready())
  }
  try await wait { host.connected && host.sessions.count == 2 }
  let blocks = host.sessions.flatMap(\.tabs).flatMap(\.blocks)
  try #require(blocks.count == 2)
  sampler.refresh(host, blocks, priority: Set(blocks.map(\.id)))
  try await wait { sampler.screens.count == 2 }
  for block in blocks {
    let screen = try #require(sampler.screens[block.id])
    #expect(screen.runs.first?.text == "line060")
    #expect(screen.runs.first?.y == 0)
    #expect(screen.runs.first?.style.ink == .index(1))
    #expect(screen.runs.last?.text == "last界")
    #expect(screen.runs.last?.y == 20)
  }
}

@Test func terminalCanvasGridAndSGR() {
  var screen = CanvasScreen(size: [
    "rows": 32, "columns": 97, "cell_width_px": 10, "cell_height_px": 20,
  ])
  #expect(screen.cellRatio == 0.5)
  #expect(screen.area.object("to")["x"] as? Int == 96)
  #expect(screen.area.object("to")["y"] as? Int == 31)
  screen.read(
    "\u{1b}[0m\u{1b}[38;5;1mred\u{1b}[m\n界\u{1b}[1;48;2;16;32;48mHi\u{1b}[0m\r\n\u{1b}]8;;https://invalid.example\u{1b}\\link\u{1b}]8;;\u{7}\u{1b}[38:2::1:2:3m!"
  )
  #expect(screen.runs.map(\.text) == ["red", "界", "Hi", "link", "!"])
  #expect(screen.runs.first?.style.foreground == CanvasScreen.Style.palette(1))
  #expect(screen.runs[2].x == 2 && screen.runs[2].y == 1)
  #expect(screen.runs[2].style.background == 0x102030)
  #expect(screen.runs[2].style.bold)
  #expect(screen.runs[3].style == CanvasScreen.Style())
  #expect(screen.runs[3].y == 2)
  #expect(screen.runs.last?.style.foreground == 0x010203)
  screen.read("text\u{1b}[1")
  #expect(screen.runs.map(\.text) == ["text"])
}

@Test func canvasZoomAndGroupAlignment() throws {
  let extent = CGRect(x: -500, y: 250, width: 800, height: 450)
  let size = CGSize(width: 1152, height: 648)
  let camera = try #require(CanvasCamera.fit(extent, into: size))
  let frame = camera.project(extent)
  #expect(frame.minX >= 20 && frame.maxX <= size.width - 20)
  #expect(frame.minY >= 20 && frame.maxY <= size.height - 18)
  let magnified = camera.zoom(3, around: frame.origin)
  #expect(abs(magnified.project(extent).minX - frame.minX) < 0.001)
  #expect(abs(magnified.project(extent).minY - frame.minY) < 0.001)
  let rect = CGRect(x: 10, y: 20, width: 50, height: 80)
  let guides = CanvasSnap.align(rect, with: [rect.offsetBy(dx: 52, dy: -3)])
  #expect(guides.offset == CGSize(width: 2, height: -3))
  #expect(guides.lines[0] == 62)
  #expect(CanvasSnap.align(rect, with: []).offset == .zero)
  #expect(CanvasCamera.fit(.null, into: size) == nil)
}
