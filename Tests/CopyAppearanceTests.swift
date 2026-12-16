import SwiftUI
import Testing

@testable import Saurus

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
    let colors = TerminalSelectionColors(ws)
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
  let inverted = TerminalSelectionColors(dark)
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
  buffer.openingPage = first
  #expect(!buffer.needsStyles(first))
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
    let colors = TerminalSelectionColors(ws)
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
