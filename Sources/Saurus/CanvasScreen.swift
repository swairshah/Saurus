import SwiftUI

// The overview reads the visible terminal area. It never takes ownership or
// runs the terminal's escape sequences through another interactive surface.
struct CanvasScreen: Equatable {
  struct Style: Equatable {
    enum Ink: Equatable {
      case index(Int)
      case rgb(Int)
      var value: Int {
        switch self {
        case .index(let n): return Style.palette(n)
        case .rgb(let n): return n
        }
      }
    }
    // Retain the original palette slots for views which follow theme changes.
    var ink: Ink?
    var paper: Ink?
    var foreground: Int? { ink?.value }
    var background: Int? { paper?.value }
    var bold = false
    var dim = false
    var inverse = false
    var italic = false
    var underline = false
    var strike = false

    static func palette(_ n: Int) -> Int {
      let ansi = [
        0x222222, 0xf16b70, 0x5dde8d, 0xefc46a, 0x7aaeff, 0xbd94f9, 0x6ddacf, 0xd8d8d8,
        0x878787, 0xff8e93, 0x8cf5ac, 0xffdc8e, 0x9fc5ff, 0xd8afff, 0x9bede2, 0xffffff,
      ]
      guard (0...255).contains(n) else { return 0xd8d8d8 }
      if n < 16 { return ansi[n] }
      if n >= 232 { return (8 + (n - 232) * 10) * 0x010101 }
      let levels = [0, 95, 135, 175, 215, 255]
      let v = n - 16
      return (levels[v / 36] << 16) | (levels[(v / 6) % 6] << 8) | levels[v % 6]
    }

    mutating func apply(_ raw: String) {
      let p = raw.components(separatedBy: ";").flatMap { field -> [Int] in
        if field.hasPrefix("4:") { return [field == "4:0" ? 24 : 4] }
        let parts = field.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 6, parts[1] == "2" {
          return [Int(parts[0]) ?? -1, 2] + parts.suffix(3).map { Int($0) ?? -1 }
        }
        return parts.map { Int($0) ?? 0 }
      }
      var i = 0
      while i < p.count {
        let code = p[i]
        i += 1
        switch code {
        case 0: self = Style()
        case 1: bold = true
        case 2: dim = true
        case 3, 23: italic = code == 3
        case 4, 21, 24: underline = code != 24
        case 9, 29: strike = code == 9
        case 7: inverse = true
        case 22:
          bold = false
          dim = false
        case 27: inverse = false
        case 30...37, 90...97: ink = .index(code < 90 ? code - 30 : code - 82)
        case 40...47, 100...107: paper = .index(code < 100 ? code - 40 : code - 92)
        case 39: ink = nil
        case 49: paper = nil
        case 38, 48, 58:
          let color: Ink
          if i + 1 < p.count && p[i] == 5 {
            guard (0...255).contains(p[i + 1]) else { return }
            color = .index(p[i + 1])
            i += 2
          } else if i + 3 < p.count && p[i] == 2 {
            guard p[(i + 1)...(i + 3)].allSatisfy({ (0...255).contains($0) }) else { return }
            color = .rgb((p[i + 1] << 16) | (p[i + 2] << 8) | p[i + 3])
            i += 4
          } else {
            return
          }
          if code == 38 { ink = color }
          if code == 48 { paper = color }
        default: break
        }
      }
    }
  }

  struct Run: Equatable {
    let x, y, width: Int
    let text: String
    let style: Style
  }
  var columns = 80, rows = 24
  var cellRatio: CGFloat = 0.5
  var runs = [Run]()
  var dimensions: CGSize {
    let width = CGFloat(columns) * 8
    return CGSize(width: width, height: CGFloat(rows) * 8 / cellRatio)
  }
  var area: Object {
    [
      "from": ["tag": "active", "x": 0, "y": 0] as Object,
      "to": ["tag": "active", "x": columns - 1, "y": rows - 1] as Object,
    ]
  }
  init(size: Object = [:]) {
    columns = max(1, min(1024, size["columns"] as? Int ?? 80))
    rows = max(1, min(512, size["rows"] as? Int ?? 24))
    if let w = size["cell_width_px"] as? Int, let h = size["cell_height_px"] as? Int, w > 0 && h > 0
    {
      cellRatio = min(1, max(0.25, CGFloat(w) / CGFloat(h)))
    }
  }
  // Older Rex servers ignore the area argument and return the entire
  // scrollback. VT format resets styles at row boundaries. Count from the
  // bottom with blank lines intact so the card matches the terminal grid.
  mutating func readViewport(_ content: String, partial: Bool = false) -> Bool {
    let bytes = content.utf8
    var remaining = rows
    for i in bytes.indices.reversed() where bytes[i] == 10 {
      remaining -= 1
      if remaining == 0 {
        read(String(decoding: bytes[bytes.index(after: i)...], as: UTF8.self))
        return true
      }
    }
    // A seek can land in a character or escape sequence on the first row.
    guard !partial else { return false }
    read(content)
    return true
  }

  mutating func read(_ content: String) {
    let bytes = Array(content.utf8.prefix(512 * 1024))
    var i = 0
    var x = 0
    var y = 0
    var style = Style()
    runs.removeAll(keepingCapacity: true)
    while i < bytes.count && y < rows && runs.count < 16384 {
      let byte = bytes[i]
      i += 1
      switch byte {
      case 10:
        y += 1
        x = 0
      case 13: x = 0
      case 9: x += 8 - x % 8
      case 27:
        guard i < bytes.count else { return }
        let intro = bytes[i]
        i += 1
        if intro == 91 {
          let start = i
          while i < bytes.count && !(64...126).contains(bytes[i]) { i += 1 }
          guard i < bytes.count else { return }
          if bytes[i] == 109 && i - start < 256 {
            style.apply(String(decoding: bytes[start..<i], as: UTF8.self))
          }
          i += 1
        } else if [80, 88, 93, 94, 95].contains(intro) {
          while i < bytes.count {
            if bytes[i] == 7 {
              i += 1
              break
            }
            if bytes[i] == 27 && i + 1 < bytes.count && bytes[i + 1] == 92 {
              i += 2
              break
            }
            i += 1
          }
        }
      case 0...31, 127: break
      default:
        let start = i - 1
        while i < bytes.count && bytes[i] >= 32 && bytes[i] != 127 { i += 1 }
        guard x < columns else { continue }
        let text = String(decoding: bytes[start..<i], as: UTF8.self)
        let width = text.reduce(0) { $0 + TerminalCells.width($1) }
        runs.append(Run(x: x, y: y, width: width, text: text, style: style))
        x += width
      }
    }
  }
}

struct CanvasPreview: View {
  let screen: CanvasScreen
  let appearance: TerminalSnapshotStyle
  var fallbacks = ""
  private static func installed(_ name: String) -> String? {
    guard !name.isEmpty else { return nil }
    if let face = NSFont(name: name, size: 14) { return face.fontName }
    let descriptor = NSFontDescriptor(fontAttributes: [.family: name])
    return descriptor.matchingFontDescriptors(withMandatoryKeys: [.family]).first(where: {
      $0.symbolicTraits.contains(.monoSpace) && !$0.symbolicTraits.contains(.bold)
        && !$0.symbolicTraits.contains(.italic)
    })?.postscriptName
  }
  private static let symbols = [
    "SymbolsNerdFontMono-Regular", "IosevkaTermNFM", "JetBrainsMonoNFM-Regular",
    "MesloLGS-NF-Regular",
  ].lazy.compactMap(installed).first
  var body: some View {
    let fallback =
      fallbacks.split(separator: ",").lazy.compactMap {
        Self.installed($0.trimmingCharacters(in: .whitespaces))
      }.first ?? Self.symbols
    return Canvas(opaque: true, rendersAsynchronously: true) { ctx, size in
      ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(appearance.background))
      let cw = size.width / CGFloat(screen.columns)
      let ch = size.height / CGFloat(screen.rows)
      for run in screen.runs {
        let x = CGFloat(run.x) * cw
        let y = CGFloat(run.y) * ch
        let style = run.style
        let (color, paper) = appearance.cell(style)
        if style.inverse || style.paper != nil {
          ctx.fill(
            Path(CGRect(x: x, y: y, width: CGFloat(run.width) * cw, height: ch)),
            with: .color(paper))
        }
        if ch < 6 {
          var left: CGFloat?
          for (idx, char) in run.text.enumerated() {
            if !char.isWhitespace {
              if left == nil { left = CGFloat(idx) }
              continue
            }
            if let l = left {
              ctx.fill(
                Path(
                  CGRect(
                    x: x + l * cw, y: y + ch * 0.37, width: (CGFloat(idx) - l) * cw,
                    height: max(0.65, ch * 0.26))), with: .color(color))
              left = nil
            }
          }
          if let l = left {
            ctx.fill(
              Path(
                CGRect(
                  x: x + l * cw, y: y + ch * 0.37, width: (CGFloat(run.width) - l) * cw,
                  height: max(0.65, ch * 0.26))), with: .color(color))
          }
        } else {
          let privateGlyph = run.text.unicodeScalars.contains {
            (0xe000...0xf8ff).contains($0.value) || $0.value >= 0xf0000
          }
          let styles = appearance.styles
          let custom = styles.customName(bold: style.bold, italic: style.italic)
          let name = (privateGlyph ? fallback : nil) ?? custom ?? appearance.face
          var font = Font.custom(name, fixedSize: ch * 0.82)
          if custom == nil {
            if style.bold && styles.bold { font = font.bold() }
            if style.italic && styles.italic { font = font.italic() }
          }
          let text = ctx.resolve(
            Text(verbatim: run.text).font(font).foregroundColor(color)
              .underline(style.underline).strikethrough(style.strike))
          let length = text.measure(in: CGSize(width: 1_000_000, height: ch * 2)).width
          guard length > 0 else { continue }
          var pen = ctx
          pen.translateBy(x: x, y: y + ch * 0.5)
          pen.scaleBy(x: min(1.8, max(0.45, CGFloat(run.width) * cw / length)), y: 1)
          pen.draw(text, at: .zero, anchor: .leading)
        }
      }
    }.clipped().accessibilityLabel("Terminal preview")
  }
}
