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
    """)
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
