import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func copyGlyphPositionsAfterFallbackFonts() throws {
  _ = NSApplication.shared
  let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
  func rightEdge(_ prefix: String) throws -> Int {
    let context = try #require(CGContext(
      data: nil, width: 480, height: 64, bitsPerComponent: 8, bytesPerRow: 480 * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: 64)
    context.scaleBy(x: 2, y: -2)
    // All characters share a single style. The last Z must occupy the same
    // pixels as a Z after an equivalent number of blank terminal cells.
    let line = CopyGlyphLine(
      text: AttributedString(prefix + "    Z"), font: font, foreground: .white, cell: 9,
      smoothing: false, ligatures: true)
    line.draw(in: context, height: 32)
    let pixels = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    return try #require((0..<480).last { x in
      (0..<64).contains { y in pixels[(x + y * 480) * 4 + 3] > 0 }
    })
  }
  for (text, cells) in [("漢字の日本語", 12), ("👩🏽‍💻🦖👩🏽‍💻", 6), ("é👩🏽‍💻🇯🇵界", 7),
                        ("⏰\u{fe0e}कि", 3), ("ffi => == 界", 12)] {
    let expected = try rightEdge(String(repeating: " ", count: cells))
    let actual = try rightEdge(text)
    #expect(abs(expected - actual) <= 1, "\(text) ended at pixel \(actual), expected \(expected)")
  }
}

@Test @MainActor func copyOverlayUsesTerminalColorsAndPadding() throws {
  _ = NSApplication.shared
  func makeWorkspace(_ dark: Bool) -> Workspace {
    let ws = Workspace()
    ws.dark = dark
    ws.dayTheme = "Buttercream Diner"
    ws.nightTheme = "Charcoal Atelier"
    ws.prefs = ["interface.pane_padding.horizontal": "16", "interface.pane_padding.vertical": "13"]
    ws.headers = false
    ws.font = Workspace.preferredTerminalFont
    ws.size = 15
    return ws
  }
  let light = makeWorkspace(false)
  let dark = makeWorkspace(true)
  var buffer = CopyBuffer(
    """
    ~/work $ git status --short

     M Sources/Saurus/Sidebar.swift
     M Tests/SidebarTests.swift

    ~/work $ swift test
    Test run passed.
    """, columns: 56)
  let colored = buffer.lines.map {
    $0.replacingOccurrences(of: "~/work", with: "\u{1b}[1;34m~/work\u{1b}[0m")
      .replacingOccurrences(of: " M ", with: " \u{1b}[31mM\u{1b}[0m ")
      .replacingOccurrences(of: "passed.", with: "\u{1b}[1;32mpassed.\u{1b}[0m")
  }.joined(separator: "\r\n")
  buffer.remember(try #require(buffer.sample.decode(colored)))
  buffer.move("history_top")
  buffer.move("down", 2)
  buffer.move("right", 3)
  buffer.toggle("char")
  buffer.move("line_end")
  #expect(buffer.selected == "Sources/Saurus/Sidebar.swift")
  for ws in [light, dark] {
    let colors = TerminalSnapshotStyle(ws)
    let theme = ws.definition(dark: ws.dark)
    #expect(
      colors.fill == Color(terminalHex: try #require(theme.selectionBackground), wide: ws.wideGamut)
    )
    #expect(
      colors.text == Color(terminalHex: try #require(theme.selectionForeground), wide: ws.wideGamut)
    )
    let row = CopyOverlay(ws: ws, buffer: buffer).row(buffer.cursor.row, colors)
    let first = row.characters.index(row.startIndex, offsetBy: 3)
    let end = row.characters.index(row.startIndex, offsetBy: buffer.cursor.col)
    #expect(row[first..<end].backgroundColor == colors.fill)
    #expect(row[end..<row.characters.index(after: end)].backgroundColor == colors.cursor)
  }
  let layout = VStack(spacing: 0) {
    CopyOverlay(ws: light, buffer: buffer).frame(width: 480, height: 178)
      .environment(\.colorScheme, .light)
    CopyOverlay(ws: dark, buffer: buffer).frame(width: 480, height: 178)
      .environment(\.colorScheme, .dark)
  }
  let view = NSHostingView(rootView: layout)
  view.frame = CGRect(origin: .zero, size: view.fittingSize)
  view.layoutSubtreeIfNeeded()
  #expect(view.fittingSize == CGSize(width: 480, height: 356))
  if let path = ProcessInfo.processInfo.environment["SAURUS_COPY_RENDER"] {
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
  dark.prefs["terminal.selection.foreground"] = "cell_background"
  dark.prefs["terminal.selection.background"] = "cell_foreground"
  let inverted = TerminalSnapshotStyle(dark)
  #expect(inverted.fill == inverted.foreground)
  #expect(inverted.text == inverted.background)
}

@Test func copyStylesRejectChangesAndTrackReflow() throws {
  var buffer = CopyBuffer("abc界dd\nxyz", columns: 5)
  buffer.move("history_top")
  #expect(buffer.sample.decode("abc界\r\ndd\r\nnew") == nil)
  #expect(buffer.sample.decode("abc界\r\ndd") == nil)
  let esc = "\u{1b}"
  let vt = "ab\(esc)[3;4:3;38:2::15:16:17mc界\r\nd\(esc)[0md\r\n\(esc)]52;c;ignored\u{7}xyz  "
  buffer.remember(try #require(buffer.sample.decode(vt)))
  let span = try #require(buffer.spans(0).first)
  #expect(span.range == 2..<4)
  #expect(span.style.ink == .rgb(0x0f1011))
  #expect(span.style.italic && span.style.underline && !span.style.dim)
  #expect(buffer.spans(1).first?.range == 0..<1)
  buffer.resize(columns: 2, rows: 3)
  #expect(buffer.spans(0).isEmpty)
  #expect(buffer.spans(1).first?.range == 0..<1)
  #expect(buffer.spans(2).first?.style == span.style)
  #expect(buffer.spans(3).first?.range == 0..<1)
  #expect(buffer.spans(4).isEmpty)
  #expect(buffer.selected == "ab")
}

@Test func copyStyleCacheBoundsAndReflow() throws {
  var buffer = CopyBuffer("aabbccddeeff", columns: 2)
  buffer.page = 1
  let first = buffer.sample.coverage
  buffer.pendingStyles["opening"] = first
  #expect(!buffer.needsStyles(first))
  buffer.pendingStyles.removeAll()
  for i in 0..<6 {
    buffer.top = i
    let page = buffer.sample
    buffer.remember(try #require(page.decode("\u{1b}[3\(i)m" + buffer.lines[i])))
    #expect(!buffer.needsStyles(page.coverage))
  }
  #expect(buffer.styledPages.count == 4)
  #expect(buffer.needsStyles(first))
  buffer.resize(columns: 4, rows: 2)
  #expect(buffer.spans(0).isEmpty)
  #expect(buffer.spans(1).map(\.range) == [0..<2, 2..<4])
  #expect(buffer.spans(2).map(\.style.ink) == [.index(4), .index(5)])
}

@Test @MainActor func copyStyleFollowsThemeAndCellSelectionPreferences() throws {
  let ws = Workspace()
  ws.prefs = [
    "terminal.selection.foreground": "cell_background",
    "terminal.selection.background": "cell_foreground",
    "terminal.colors.bold_bright": "dark_themes",
    "terminal.advanced_fonts.bold_italic": "bold_only",
  ]
  var buffer = CopyBuffer("abcdef", columns: 40)
  let vt = "\u{1b}[1;3;31;44mabcd\u{1b}[0m\u{1b}[38;2;1;2;3mef"
  buffer.remember(try #require(buffer.sample.decode(vt)))
  buffer.move("right")
  buffer.toggle("char")
  buffer.move("right")
  for dark in [false, true] {
    ws.dark = dark
    let colors = TerminalSnapshotStyle(ws)
    let palette = ws.definition(dark: dark).palette
    let ink = Color(terminalHex: try #require(palette[dark ? 9 : 1]), wide: ws.wideGamut)
    let paper = Color(terminalHex: try #require(palette[4]), wide: ws.wideGamut)
    let row = CopyOverlay(ws: ws, buffer: buffer).row(0, colors)
    func cell(_ i: Int) -> AttributedSubstring {
      let a = row.characters.index(row.startIndex, offsetBy: i)
      return row[a..<row.characters.index(after: a)]
    }
    #expect(cell(0).foregroundColor == ink && cell(0).backgroundColor == paper)
    #expect(cell(0).inlinePresentationIntent == .stronglyEmphasized)
    #expect(cell(1).foregroundColor == paper && cell(1).backgroundColor == ink)
    #expect(
      cell(2).backgroundColor == colors.cursor && cell(2).foregroundColor == colors.cursorText)
    #expect(cell(3).foregroundColor == ink)
    #expect(cell(4).foregroundColor == Color(terminalHex: "010203", wide: ws.wideGamut))
  }
}

@Test func adjacentCopyStylesRespectTheGrid() throws {
  let source = (0..<600).map { "line \($0)" }.joined(separator: "\n")
  var buf = CopyBuffer(source, columns: 90)
  buf.page = 30
  buf.top = 570
  #expect(buf.sample.screenOffset == nil)
  let last = buf.sample(neighbors: true)
  #expect(last.screenOffset == 540 && last.lines.count == 60)
  buf.top = 115
  let middle = buf.sample(neighbors: true)
  #expect(middle.screenOffset == 85 && middle.lines.count == 90)
  buf.remember(try #require(middle.decode("\u{1b}[31m" + middle.lines.joined(separator: "\r\n"))))
  for top in 85...145 {
    buf.top = top
    #expect(!buf.needsStyles(buf.sample.coverage))
    #expect(buf.spans(top).first?.style.ink == .index(1))
  }
  buf.top = 146
  #expect(buf.needsStyles(buf.sample.coverage))
  buf.resize(columns: 1024, rows: 60)
  #expect(buf.sample(neighbors: true).lines.count <= 64)
  buf.resize(columns: 80, rows: 400)
  #expect(buf.sample(neighbors: true).lines.count <= 512)
}

@Test @MainActor func copyStylesCoalesceScrollAndRejectStaleReplies() async throws {
  let ws = activityFixture()
  let host = ws.local
  host.bridge = Bridge("")
  let text = (0..<100).map { "row \($0)" }.joined(separator: "\n")
  var buf = CopyBuffer(text, columns: 80)
  buf.page = 5
  buf.top = 95
  ws.copyBuffer = buf
  ws.sampleCopyStyles()
  let opening = try #require(ws.copyBuffer?.pendingStyles.keys.first)
  // An incomplete capture retries only the active page, even if it fails again.
  host.routes.removeValue(forKey: opening)?(["payload": ["id": 3, "eof": false]])
  let exact = try #require(ws.copyBuffer?.pendingStyles.keys.first)
  #expect(ws.copyBuffer?.pendingStyles[exact] == buf.sample.coverage)
  host.routes.removeValue(forKey: exact)?(["error": ["message": "unavailable"]])
  #expect(ws.copyBuffer?.pendingStyles.isEmpty == true)
  ws.copyBuffer?.top = 0
  ws.sampleCopyStyles()
  let first = try #require(ws.copyBuffer?.pendingStyles.keys.first)
  for row in 1...75 {
    ws.copyBuffer?.top = row
    ws.sampleCopyStyles()
  }
  #expect(ws.copyBuffer?.pendingStyles.count == 2 && host.routes.count == 2)
  let original = try #require(ws.copyBuffer)
  host.routes.removeValue(forKey: first)?(["error": ["message": "old page"]])
  let latest = try #require(ws.copyBuffer?.pendingStyles.first { original.pendingStyles[$0.key] == nil })
  let sample = original.sample(neighbors: true)
  #expect(latest.value == sample.coverage)
  #expect(host.routes.count == 2)
  let content = "\u{1b}[34m" + sample.lines.joined(separator: "\r\n")
  host.routes.removeValue(forKey: latest.key)?(["payload": ["content": content]])
  // Hold the other reply before yielding. Under load the main actor may
  // resume after the transport has expired this route's six-second timer.
  let stale = try #require(host.routes.values.first)
  for _ in 0..<100 where ws.copyBuffer?.styledPages.isEmpty == true {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(ws.copyBuffer?.spans(75).first?.style.ink == .index(4))
  #expect(ws.copyBuffer?.top == 75)
  ws.copyBuffer = CopyBuffer(text, columns: 80)
  stale(["payload": ["content": content]])
  #expect(ws.copyBuffer?.pendingStyles.isEmpty == true && ws.copyBuffer?.styledPages.isEmpty == true)
}

@Test func copyStylesMergeOverlappingRowsAfterResize() throws {
  var buf = CopyBuffer("aabbccddeeff", columns: 2)
  buf.page = 4
  for top in [2, 0] {
    buf.top = top
    let sample = buf.sample
    buf.remember(try #require(sample.decode("\u{1b}[31m" + sample.lines.joined(separator: "\r\n"))))
  }
  buf.resize(columns: 12, rows: 1)
  #expect(!buf.needsStyles(buf.sample.coverage))
  #expect(buf.spans(0).map(\.range) == [0..<2, 2..<4, 4..<6, 6..<8, 8..<10, 10..<12])
}

@Test @MainActor func copyBadgeAndSearchHighlights() throws {
  let ws = Workspace()
  ws.dark = true
  ws.nightTheme = "Charcoal Atelier"
  let colors = TerminalSnapshotStyle(ws)
  var b = CopyBuffer("界a needle and NEEDLE\nlast", columns: 30)
  b.move("history_top")
  b.move("right")
  var overlay = CopyOverlay(ws: ws, buffer: b)
  #expect(overlay.modeTitle == "COPY" && overlay.position == "1:3")
  b.toggle("char")
  #expect(CopyOverlay(ws: ws, buffer: b).modeTitle == "VISUAL")
  b.toggle("line")
  #expect(CopyOverlay(ws: ws, buffer: b).modeTitle == "V-LINE")
  b.toggle("block")
  #expect(CopyOverlay(ws: ws, buffer: b).modeTitle == "V-BLOCK")
  b.toggle("block")
  b.beginSearch(backward: false)
  b.previewSearch(CopyMatches("needle", in: b.source))
  overlay = CopyOverlay(ws: ws, buffer: b)
  #expect(overlay.position == "1:5")
  let row = overlay.row(0, colors, solidCursor: false)
  let highlights = row.runs.compactMap { run in
    run.backgroundColor == nil ? nil : String(row[run.range].characters)
  }
  #expect(highlights == ["needle", "NEEDLE"])
  b.finishSearch(accept: true)
  overlay = CopyOverlay(ws: ws, buffer: b)
  let accepted = overlay.row(0, colors, solidCursor: false)
  #expect(accepted.runs.allSatisfy { $0.backgroundColor == nil })
}
