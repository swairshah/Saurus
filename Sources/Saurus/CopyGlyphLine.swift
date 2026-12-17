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
      draw(line, value: value, at: CGPoint(x: x, y: baseline), in: context)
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

  // The primary font's kerning doesn't set the advances of CJK or emoji
  // fallback fonts. Shape the entire line once, then move its glyphs back
  // onto the grid. Keep mark offsets and multi-character ligatures intact.
  private func draw(_ line: CTLine, value: String, at origin: CGPoint, in context: CGContext) {
    context.textPosition = origin
    guard !value.utf8.allSatisfy({ $0 < 128 }),
      let runs = CTLineGetGlyphRuns(line) as? [CTRun],
      !runs.contains(where: { CTRunGetStatus($0).contains(.rightToLeft) })
    else {
      CTLineDraw(line, context)
      return
    }

    // Core Text indices are UTF-16 offsets, even within a single emoji.
    var columns = [Int]()
    var column = 0
    for character in value {
      columns.append(contentsOf: repeatElement(column, count: character.utf16.count))
      column += TerminalCells.width(character)
    }
    var previous: Int?
    var adjustment: CGFloat = 0
    for run in runs {
      let count = CTRunGetGlyphCount(run)
      guard count > 0 else { continue }
      var indices = [CFIndex](repeating: 0, count: count)
      var positions = [CGPoint](repeating: .zero, count: count)
      let all = CFRange(location: 0, length: count)
      CTRunGetStringIndices(run, all, &indices)
      CTRunGetPositions(run, all, &positions)
      var start = 0
      func paint(until end: Int) {
        guard end > start else { return }
        context.textPosition = CGPoint(x: origin.x + adjustment, y: origin.y)
        CTRunDraw(run, context, CFRange(location: start, length: end - start))
        start = end
      }
      for (i, index) in indices.enumerated() where columns.indices.contains(index) {
        let target = columns[index]
        guard target != previous else { continue }
        previous = target
        let offset = CGFloat(target) * cell - positions[i].x
        // Draw consecutive glyphs with the same correction in one call.
        if abs(offset - adjustment) > 0.01 {
          paint(until: i)
          adjustment = offset
        }
      }
      paint(until: count)
    }
  }
}
