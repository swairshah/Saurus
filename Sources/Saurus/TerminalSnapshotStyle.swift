import SwiftUI
import TerminalStream

// Copy mode and the canvas both draw server snapshots. Keep the source
// attributes independent of the current theme so a cached page can be
// recolored locally, including when macOS switches appearance.
struct TerminalSnapshotStyle {
  let foreground, background, text, fill, cursor, cursorText: Color
  private let palette: [Int: Color]
  private let forcedPalette: TextPalette?
  private let wide, bright: Bool
  let face: String
  let styles: TerminalFontStyles
  let pointSize: CGFloat
  let selectionText, selectionFill: String

  @MainActor init(_ ws: Workspace) {
    let item = ws.definition(dark: ws.dark)
    let wide = ws.wideGamut
    self.wide = wide
    palette = item.palette.mapValues { Color(terminalHex: $0, wide: wide) }
    forcedPalette = ws.enabled("terminal.colors.palette") ? TextPalette(item.palette) : nil
    bright = ws.boldUsesBrightColors
    let typeface = ws.typeface
    face = typeface.face.fontName
    styles = TerminalFontStyles(ws, typeface: typeface)
    pointSize = ws.surface?.fontSize.map { CGFloat($0) } ?? ws.size
    selectionText = ws.option("terminal.selection.foreground")
    selectionFill = ws.option("terminal.selection.background")
    let fg = Color(terminalHex: item.foreground, wide: wide)
    let bg = Color(terminalHex: item.background, wide: wide)
    func role(_ key: String, themeColor: String?, fallback: Color) -> Color {
      switch ws.option("terminal.selection." + key) {
      case "cell_foreground": return fg
      case "cell_background": return bg
      default: return themeColor.map { Color(terminalHex: $0, wide: wide) } ?? fallback
      }
    }
    foreground = fg
    background = bg
    text = role("foreground", themeColor: item.selectionForeground, fallback: fg)
    fill = role("background", themeColor: item.selectionBackground, fallback: .accentColor)
    cursor = item.cursorColor.map { Color(terminalHex: $0, wide: wide) } ?? fg
    cursorText = item.cursorText.map { Color(terminalHex: $0, wide: wide) } ?? bg
  }

  private func color(_ ink: CanvasScreen.Style.Ink, isText: Bool, isBold: Bool) -> Color {
    func indexed(_ slot: Int) -> Color? {
      palette[bright && isText && isBold && slot < 8 ? slot + 8 : slot]
    }
    if case .index(let n) = ink, n < 16 || !isText || forcedPalette == nil,
      let color = indexed(n)
    {
      return color
    }
    let rgb = ink.value
    if isText, let forcedPalette,
      let slot = forcedPalette.closestIndex(
        red: rgb >> 16, green: (rgb >> 8) & 255, blue: rgb & 255),
      let color = indexed(slot)
    {
      return color
    }
    return Color(terminalRGB: rgb, wide: wide)
  }

  func cell(_ style: CanvasScreen.Style) -> (ink: Color, paper: Color) {
    var ink = style.ink.map { color($0, isText: true, isBold: style.bold) } ?? foreground
    var paper = style.paper.map { color($0, isText: false, isBold: false) } ?? background
    if style.inverse { swap(&ink, &paper) }
    if style.dim { ink = ink.mix(with: paper, by: 0.5) }
    return (ink, paper)
  }
}
