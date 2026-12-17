import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func panePaddingPreservesGridAndAnchor() {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = [:]
  ws.headers = true
  ws.size = 12
  let padding = ws.panePadding
  #expect(padding.horizontal == 10 && padding.top == 2 && padding.bottom == 9)
  #expect(padding.color == "extend")
  #expect(ws.enabled("interface.pane_padding.program_background"))

  // A 1082 x 617 pt pane has 5 spare points horizontally and 4 vertically.
  for scale: CGFloat in [1, 2] {
    let grid = TerminalGridMetrics(
      columns: 151, rows: 43,
      widthPixels: UInt32((1082 + padding.overhang.width) * scale),
      heightPixels: UInt32((617 + padding.overhang.height) * scale),
      cellWidthPixels: UInt32(7 * scale), cellHeightPixels: UInt32(14 * scale))
    let frame = grid.centeredFrame(scale: scale)
    for bottom in [false, true] {
      let layout = padding.layout(grid, scale: scale, bottomAnchor: bottom)
      let edge = layout.insets
      #expect(layout.slack == 4)
      #expect(frame.minX + edge.leading == 10)
      #expect(frame.minY + edge.top == (bottom ? 6 : 2))
      #expect(edge.leading + edge.trailing == -padding.overhang.width)
      #expect(edge.top + edge.bottom == -padding.overhang.height)
      #expect(layout.clip == nil)
    }
    ws.prefs["interface.pane_padding.color"] = "off"
    let clipped = ws.panePadding.layout(grid, scale: scale, bottomAnchor: false)
    #expect(clipped.clip == CGRect(x: 10, y: 2, width: 1057, height: 602))
  }
}

@Test @MainActor func panePaddingClampsLegacySettings() {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.headers = false
  ws.prefs = [
    "interface.pane_padding.vertical": "60", "interface.pane_padding.horizontal": "-3",
    "interface.pane_padding.color": "always",
  ]
  #expect(ws.option("interface.pane_padding.vertical") == "48")
  let padding = ws.panePadding
  #expect(padding.horizontal == 0 && padding.top == 48 && padding.bottom == 48)
  #expect(padding.color == "extend-always")
  #expect(Workspace.affectsSurface("interface.pane_padding.horizontal"))
  #expect(Workspace.affectsSurface("interface.panes.headers"))
}
