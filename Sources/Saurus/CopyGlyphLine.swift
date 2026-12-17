import AppKit
import CoreText
import SwiftUI

// Keep the configured PostScript face through foreground and selection
// changes. SwiftUI.Font alone doesn't expose its underlying font name.
enum CopyFontName: AttributedStringKey {
  typealias Value = String
  static let name = "SaurusCopyFontName"
}

// Core Text allows copy mode to honor the same font smoothing switch as
// Ghostty. Start each run on its terminal cell, including after wide glyphs.
struct CopyGlyphLine: View {
  let text: AttributedString
  let font: NSFont
  let foreground: Color
  let cell: CGFloat
  let smoothing: Bool
  let ligatures: Bool
  @Environment(\.displayScale) private var scale

  var body: some View {
    Canvas { context, size in
      context.withCGContext { cg in draw(in: cg, height: size.height) }
    }
    .accessibilityLabel(Text(verbatim: String(text.characters)))
    .accessibilityAddTraits(.isStaticText)
  }

  func draw(in context: CGContext, height: CGFloat) {
    context.saveGState()
    defer { context.restoreGState() }
    context.setAllowsFontSmoothing(smoothing)
    context.setShouldSmoothFonts(smoothing)
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    let baseline = ((height + font.ascender + font.descender) * 0.5 * scale).rounded() / scale
    var x: CGFloat = 0
    for run in text.runs {
      let value = String(text[run.range].characters)
      let width = cell * CGFloat(value.reduce(0) { $0 + TerminalCells.width($1) })
      if let background = run.backgroundColor {
        context.setFillColor(NSColor(background).cgColor)
        context.fill(CGRect(x: x, y: 0, width: width, height: height))
      }
      let ink = NSColor(run.foregroundColor ?? foreground)
      let intent = run.inlinePresentationIntent ?? []
      let face: NSFont
      if let name = run[CopyFontName.self], let chosen = NSFont(name: name, size: font.pointSize) {
        face = chosen
      } else {
        var traits = NSFontTraitMask()
        if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
        if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
        face = traits.isEmpty ? font : NSFontManager.shared.convert(font, toHaveTrait: traits)
      }
      let advance = ("0" as NSString).size(withAttributes: [.font: face]).width
      let string = NSAttributedString(string: value, attributes: [
        .font: face, .foregroundColor: ink, .kern: cell - advance, .ligature: ligatures ? 1 : 0,
      ])
      let line = CTLineCreateWithAttributedString(string)
      context.textPosition = CGPoint(x: x, y: baseline)
      CTLineDraw(line, context)
      if run.underlineStyle != nil || intent.contains(.strikethrough) {
        context.setFillColor(ink.cgColor)
        if run.underlineStyle != nil {
          context.fill(CGRect(x: x, y: min(height - 1, baseline + 1), width: width, height: 1))
        }
        if intent.contains(.strikethrough) {
          context.fill(CGRect(x: x, y: baseline - face.xHeight / 2, width: width, height: 1))
        }
      }
      x += width
    }
  }
}
