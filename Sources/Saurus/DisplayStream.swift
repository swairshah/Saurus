import Foundation

// Only transform the in-memory renderer's input. Stored scrollback, control
// traffic and data delivered to other clients retain the original bytes.
struct TextPalette {
  private let entries: [(Int, Int, Int, Int)]
  init(_ palette: [Int: String]) {
    entries = (0..<16).compactMap { i in
      guard let raw = palette[i],
        let c = Int(raw.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
      else { return nil }
      return (i, c >> 16 & 255, c >> 8 & 255, c & 255)
    }
  }
  func closestIndex(_ rgb: [Int]) -> Int? {
    guard rgb.count == 3, rgb.allSatisfy({ (0...255).contains($0) }) else { return nil }
    var best = Int.max
    var nearest: Int?
    for (index, r, g, b) in entries {
      let dr = r - rgb[0]
      let dg = g - rgb[1]
      let db = b - rgb[2]
      let distance = 3 * dr * dr + 6 * dg * dg + 2 * db * db
      if distance < best {
        best = distance
        nearest = index
      }
    }
    return nearest
  }
  func match(_ rgb: [Int]) -> String? {
    guard let index = closestIndex(rgb) else { return nil }
    return String(index < 8 ? index + 30 : index - 8 + 90)
  }

  func indexed(_ n: Int) -> String? {
    guard (16...255).contains(n) else { return nil }
    if n >= 232 { return match(Array(repeating: 8 + (n - 232) * 10, count: 3)) }
    let steps = [0, 95, 135, 175, 215, 255]
    let k = n - 16
    return match([steps[k / 36], steps[(k / 6) % 6], steps[k % 6]])
  }

  // Respect complete background/underline color parameters and both SGR syntaxes.
  func foreground(_ sgr: String) -> String? {
    if !sgr.contains("38") { return nil }
    var changed = false
    var output = [String]()
    let tokens = sgr.components(separatedBy: ";")
    var i = 0
    while i < tokens.count {
      let field = tokens[i]
      var replacement: String?
      var end = i + 1
      if field.hasPrefix("38:") {
        let parts = field.components(separatedBy: ":")
        if parts.count == 3, parts[1] == "5", let n = Int(parts[2]) { replacement = indexed(n) }
        if parts.count == 5 || (parts.count == 6 && ["", "0"].contains(parts[2])), parts[1] == "2" {
          replacement = match(parts.suffix(3).compactMap { Int($0) })
        }
      } else if ["38", "48", "58"].contains(field) {
        guard end < tokens.count else { return nil }
        let mode = tokens[end]
        guard mode == "2" || mode == "5" else { return nil }
        end = i + (mode == "2" ? 5 : 3)
        guard end <= tokens.count else { return nil }
        if field == "38" {
          if mode == "5", let n = Int(tokens[i + 2]) {
            replacement = indexed(n)
          } else if mode == "2" {
            replacement = match(tokens[(i + 2)..<end].compactMap { Int($0) })
          }
        }
      }
      if let replacement {
        changed = true
        output.append(replacement)
      } else {
        output.append(contentsOf: tokens[i..<end])
      }
      i = end
    }
    return changed ? output.joined(separator: ";") : nil
  }
}

struct DisplayStream {
  enum Mode { case normal, escape, csi, string, stringEscape, passthrough }
  private var mode = Mode.normal
  private var osc = false
  private var oscBytes: [UInt8]?
  private(set) var cursorColor: String?
  private(set) var wantsBlink = true
  private var savedBlink = true
  private var savedVisible = true
  private var savedFocusReporting = false
  private(set) var focusReporting = false
  var serverFocus = false
  private var sequence = [UInt8]()
  private var partialUTF8 = 0
  private(set) var visible = true
  private(set) var alternateScreen = false
  private(set) var requestedStyle = 0
  var forcedStyle: Int?
  var palette: TextPalette?
  // The Mac app owns all blink timing, including the Off preference.
  var customBlink = false
  var atBoundary: Bool { mode == .normal && partialUTF8 == 0 }
  var effectiveStyle: Int {
    if let forcedStyle { return forcedStyle }
    if customBlink && requestedStyle % 2 == 1 { return requestedStyle + 1 }
    return requestedStyle
  }
  var styleSequence: Data { Data("\u{1b}[\(effectiveStyle) q".utf8) }
  static func shape(_ style: String) -> Int {
    switch style {
    case "underline": return 4
    case "bar": return 6
    default: return 2
    }
  }
  private mutating func resetCursor() {
    visible = true
    requestedStyle = 0
    wantsBlink = true
  }
  private mutating func resetTerminal() {
    resetCursor()
    savedBlink = true
    savedVisible = true
    savedFocusReporting = false
    focusReporting = false
    cursorColor = nil
    alternateScreen = false
  }
  private mutating func finishOSC() {
    guard let oscBytes, !oscBytes.isEmpty else { return }
    let fields = String(decoding: oscBytes, as: UTF8.self).split(
      separator: ";", omittingEmptySubsequences: false)
    guard let first = fields.first else { return }
    if first == "112" {
      cursorColor = nil
    } else if let code = Int(first), (10...12).contains(code),
      fields.indices.contains(13 - code), let rgb = CursorColor.parse(fields[13 - code])
    {
      // OSC 10 and 11 can set the following colors in the same command.
      cursorColor = rgb
    }
  }
  private mutating func finish() -> Data? {
    guard let last = sequence.last else { return nil }
    if last == 0x6d, let palette,
      let sgr = palette.foreground(
        String(decoding: sequence.dropFirst(2).dropLast(), as: UTF8.self))
    {
      return Data("\u{1b}[\(sgr)m".utf8)
    }
    if last == 0x71, sequence.count >= 4, sequence[sequence.count - 2] == 32 {
      let body = sequence.dropFirst(2).dropLast(2)
      guard body.allSatisfy({ (48...57).contains($0) }),
        let style = body.isEmpty ? 0 : Int(String(decoding: body, as: UTF8.self)),
        (0...6).contains(style)
      else { return nil }
      requestedStyle = style
      wantsBlink = style == 0 || style % 2 == 1
      if effectiveStyle != requestedStyle { return styleSequence }
    }
    if last == 0x70 && sequence.elementsEqual("\u{1b}[!p".utf8) { resetCursor() }
    if last == 0x68 || last == 0x6c || last == 0x73 || last == 0x72,
      sequence.count >= 6, sequence[2] == 63
    {
      let enabled = last == 0x68
      let save = last == 0x73
      let restore = last == 0x72
      let modes = sequence.dropFirst(3).dropLast().split(separator: 59)
      var omitBlink = false
      var omitFocus = false
      for mode in modes {
        switch mode.count {
        case 2 where mode.elementsEqual("12".utf8):
          if save { savedBlink = wantsBlink } else { wantsBlink = restore ? savedBlink : enabled }
          omitBlink = enabled && customBlink
        case 2 where mode.elementsEqual("25".utf8):
          if save { savedVisible = visible } else { visible = restore ? savedVisible : enabled }
        case 4 where mode.elementsEqual("1004".utf8):
          // The server already reports pane focus. Keep Ghostty from
          // writing a second raw CSI I/O, including after snapshot replay.
          if save {
            savedFocusReporting = focusReporting
          } else {
            focusReporting = restore ? savedFocusReporting : enabled
          }
          omitFocus = serverFocus
        case 2 where mode.elementsEqual("47".utf8),
          4 where mode.elementsEqual("1047".utf8) || mode.elementsEqual("1049".utf8):
          if !save && !restore { alternateScreen = enabled }
        default: break
        }
      }
      if omitBlink || omitFocus {
        let rest = modes.filter {
          !(omitBlink && $0.elementsEqual("12".utf8)) && !(omitFocus && $0.elementsEqual("1004".utf8))
        }
        if rest.isEmpty { return Data() }
        var control = Data([27, 91, 63])
        control.append(contentsOf: rest.joined(separator: [59]))
        control.append(last)
        return control
      }
    }
    return nil
  }

  // A replacement snapshot can arrive while the old reader has a partial
  // control string or UTF-8 scalar. Never join it to the new stream.
  mutating func beginReplay() {
    mode = .normal
    osc = false
    oscBytes = nil
    sequence.removeAll(keepingCapacity: true)
    partialUTF8 = 0
    resetTerminal()
  }

  // A bounded streaming scanner. Leave OSC, DCS, APC and unknown sequences alone.
  // Delay only incomplete CSI and ESC prefixes. A packet can end inside a scalar.
  mutating func render(_ input: Data) -> Data {
    guard !input.isEmpty else { return input }
    let prefix = sequence.count
    let packet = prefix == 0 ? input : Data(sequence) + input
    // The common case is an unmodified full-screen update. Scan the control
    // sequences in place and allocate output only at the first replacement.
    return packet.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Data in
      guard let base = bytes.baseAddress else { return Data() }
      var out = Data()
      var start = 0
      var i = prefix
      while i < bytes.count {
        if mode == .normal {
          guard let esc = memchr(base + i, 27, bytes.count - i) else {
            if bytes.count - i > 4 { partialUTF8 = 0 }
            for byte in bytes[max(i, bytes.count - 4)...] { scalar(byte) }
            break
          }
          i = base.distance(to: UnsafeRawPointer(esc))
        }
        let byte = bytes[i]
        i += 1
        if byte == 24 || byte == 26 {
          oscBytes = nil
          sequence.removeAll(keepingCapacity: true)
          mode = .normal
          partialUTF8 = 0
          continue
        }
        if mode == .string || mode == .stringEscape {
          if (mode == .stringEscape && byte == 92) || (osc && byte == 7) {
            finishOSC()
            oscBytes = nil
            mode = .normal
          } else {
            // Bound the mirror independently of the real parser. Stop as soon
            // as a string cannot be a dynamic color command (including OSC 52).
            if byte != 27, let count = oscBytes?.count {
              if count == 256 || (count == 0 && byte != 49) || mode == .stringEscape {
                oscBytes = nil
              } else {
                oscBytes?.append(byte)
              }
            }
            mode = byte == 27 ? .stringEscape : .string
          }
          continue
        }
        if byte == 27 {
          partialUTF8 = 0
          sequence.removeAll(keepingCapacity: true)
          sequence.append(byte)
          mode = .escape
          continue
        }
        switch mode {
        case .escape:
          if byte == 91 {
            sequence.append(byte)
            mode = .csi
            continue
          }
          sequence.removeAll(keepingCapacity: true)
          if [93, 80, 88, 94, 95].contains(byte) {
            mode = .string
            osc = byte == 93
            oscBytes = osc ? [] : nil
          } else if (0x20...0x2f).contains(byte) {
            mode = .passthrough
          } else {
            if byte == 99 { resetTerminal() }
            mode = .normal
          }
        case .csi:
          sequence.append(byte)
          if (0x40...0x7e).contains(byte) {
            if let replacement = finish() {
              out.append(contentsOf: bytes[start..<(i - sequence.count)])
              out.append(replacement)
              start = i
            }
            sequence.removeAll(keepingCapacity: true)
            mode = .normal
          } else if sequence.count >= 512 {
            sequence.removeAll(keepingCapacity: true)
            mode = .passthrough
          }
        case .passthrough:
          if (0x40...0x7e).contains(byte) { mode = .normal }
        case .normal, .string, .stringEscape: break
        }
      }
      if start == 0 { return sequence.isEmpty ? packet : packet.dropLast(sequence.count) }
      out.append(contentsOf: bytes[start..<(bytes.count - sequence.count)])
      return out
    }
  }
  private mutating func scalar(_ byte: UInt8) {
    switch byte {
    case 0xc2...0xdf: partialUTF8 = 1
    case 0xe0...0xef: partialUTF8 = 2
    case 0xf0...0xf4: partialUTF8 = 3
    case 0x80...0xbf: partialUTF8 = max(0, partialUTF8 - 1)
    default: partialUTF8 = 0
    }
  }
}
