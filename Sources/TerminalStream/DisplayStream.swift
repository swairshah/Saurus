import Foundation

// Only transform the in-memory renderer's input. Stored scrollback, control
// traffic and data delivered to other clients retain the original bytes.
package struct TextPalette {
  private let entries: [(Int, Int, Int, Int)]
  package init(_ palette: [Int: String]) {
    entries = (0..<16).compactMap { i in
      guard let raw = palette[i],
        let c = Int(raw.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
      else { return nil }
      return (i, c >> 16 & 255, c >> 8 & 255, c & 255)
    }
  }
  package func closestIndex(red: Int, green: Int, blue: Int) -> Int? {
    guard (0...255).contains(red), (0...255).contains(green), (0...255).contains(blue) else { return nil }
    var best = Int.max
    var nearest: Int?
    for (index, r, g, b) in entries {
      let dr = r - red
      let dg = g - green
      let db = b - blue
      let distance = 3 * dr * dr + 6 * dg * dg + 2 * db * db
      if distance < best {
        best = distance
        nearest = index
      }
    }
    return nearest
  }

  private func indexed(_ n: Int) -> Int? {
    guard (16...255).contains(n) else { return nil }
    if n >= 232 {
      let gray = 8 + (n - 232) * 10
      return closestIndex(red: gray, green: gray, blue: gray)
    }
    let steps = [0, 95, 135, 175, 215, 255]
    let k = n - 16
    return closestIndex(red: steps[k / 36], green: steps[(k / 6) % 6], blue: steps[k % 6])
  }

  private static func channel(_ digits: ArraySlice<UInt8>) -> Int? {
    guard !digits.isEmpty else { return nil }
    var value = 0
    for byte in digits {
      guard (48...57).contains(byte) else { return nil }
      value = value * 10 + Int(byte - 48)
      guard value <= 255 else { return nil }
    }
    return value
  }

  // Split one SGR parameter at a time. A dense redraw can contain a color
  // per cell. No strings or arrays of fields are needed on the main thread.
  private struct Fields {
    let bytes: ArraySlice<UInt8>
    let delimiter: UInt8
    // Index of the delimiter after the last field, or the end of the CSI body.
    private(set) var end: Int
    var hasNext: Bool { end < bytes.endIndex }

    init(_ bytes: ArraySlice<UInt8>, delimiter: UInt8) {
      self.bytes = bytes
      self.delimiter = delimiter
      end = bytes.startIndex - 1
    }

    mutating func next() -> ArraySlice<UInt8>? {
      guard hasNext else { return nil }
      let start = end + 1
      end = bytes[start...].firstIndex(of: delimiter) ?? bytes.endIndex
      return bytes[start..<end]
    }
  }

  private func rgb(
    _ red: ArraySlice<UInt8>, _ green: ArraySlice<UInt8>, _ blue: ArraySlice<UInt8>
  ) -> Int? {
    guard let r = Self.channel(red), let g = Self.channel(green),
      let b = Self.channel(blue) else { return nil }
    return closestIndex(red: r, green: g, blue: b)
  }

  package func foreground(_ sequence: [UInt8]) -> Data? {
    let body = sequence.dropFirst(2).dropLast()
    guard body.count >= 6, body.contains(UInt8(ascii: "3")) else { return nil }
    var fields = Fields(body, delimiter: UInt8(ascii: ";"))
    var out = Data()
    var start = 0
    while let field = fields.next() {
      let colon = field.starts(with: "38:".utf8)
      let text = colon || field.elementsEqual("38".utf8)
      // Skip complete background and underline groups. Channel values
      // such as 38 must never be interpreted as new foreground codes.
      guard text || field.elementsEqual("48".utf8) || field.elementsEqual("58".utf8) else { continue }
      var args = colon ? Fields(field.dropFirst(3), delimiter: UInt8(ascii: ":")) : fields
      let mode = args.next()
      var index: Int?
      if mode?.elementsEqual("5".utf8) == true, let value = args.next() {
        if text, let n = Self.channel(value) { index = indexed(n) }
      } else if mode?.elementsEqual("2".utf8) == true, let a = args.next(), let b = args.next(),
        let c = args.next()
      {
        if colon, let fourth = args.next() {
          // The only supported color space is the default (empty or zero).
          guard a.isEmpty || a.elementsEqual("0".utf8) else { continue }
          index = rgb(b, c, fourth)
        } else if text {
          index = rgb(a, b, c)
        }
      } else {
        // An unknown colon group is self-contained. With semicolons its
        // length is unknown, so leave the entire command untouched.
        if colon { continue }
        return nil
      }
      if colon {
        guard !args.hasNext else { continue }
      } else {
        fields = args
      }
      if let index {
        out.append(contentsOf: sequence[start..<field.startIndex])
        out.append(index < 8 ? UInt8(ascii: "3") : UInt8(ascii: "9"))
        out.append(UInt8(index % 8) + UInt8(ascii: "0"))
        start = fields.end
      }
    }
    guard start != 0 else { return nil }
    out.append(contentsOf: sequence[start...])
    return out
  }
}

package struct DisplayStream {
  // The app owns the color-name resource alongside its themes.
  private let parseCursorColor: (Substring) -> String?

  package init(parseCursorColor: @escaping (Substring) -> String?) {
    self.parseCursorColor = parseCursorColor
  }

  enum Mode { case normal, escape, csi, string, stringEscape, passthrough }
  private var mode = Mode.normal
  private var osc = false
  private var oscBytes: [UInt8]?
  package private(set) var cursorColor: String?
  package private(set) var wantsBlink = true
  private var savedBlink = true
  private var savedVisible = true
  private var savedFocusReporting = false
  package private(set) var focusReporting = false
  package var serverFocus = false
  private var sequence = [UInt8]()
  private var partialUTF8 = 0
  package private(set) var visible = true
  package private(set) var alternateScreen = false
  package private(set) var requestedStyle = 0
  package var forcedStyle: Int?
  package var palette: TextPalette?
  // The Mac app owns all blink timing, including the Off preference.
  package var customBlink = false
  package var atBoundary: Bool { mode == .normal && partialUTF8 == 0 }
  package var effectiveStyle: Int {
    if let forcedStyle { return forcedStyle }
    if customBlink && requestedStyle % 2 == 1 { return requestedStyle + 1 }
    return requestedStyle
  }
  package var styleSequence: Data { Data("\u{1b}[\(effectiveStyle) q".utf8) }
  package static func shape(_ style: String) -> Int {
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
      fields.indices.contains(13 - code), let rgb = parseCursorColor(fields[13 - code])
    {
      // OSC 10 and 11 can set the following colors in the same command.
      cursorColor = rgb
    }
  }
  private mutating func finish() -> Data? {
    guard let last = sequence.last else { return nil }
    if last == 0x6d { return palette?.foreground(sequence) }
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
  package mutating func beginReplay() {
    mode = .normal
    osc = false
    oscBytes = nil
    sequence.removeAll(keepingCapacity: true)
    partialUTF8 = 0
    resetTerminal()
  }

  // A bounded streaming scanner. Leave OSC, DCS, APC and unknown sequences alone.
  // Delay only incomplete CSI and ESC prefixes. A packet can end inside a scalar.
  package mutating func render(_ input: Data) -> Data {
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
          // Standard SGRs have no cursor or screen side effects. Bypass
          // the CSI buffer when the whole sequence can pass through in
          // place. A partial or unusual CSI still uses the streaming path.
          if palette == nil, i + 2 < bytes.count, bytes[i + 1] == 91 {
            var end = i + 2
            let limit = min(bytes.count, i + 512)
            while end < limit, (48...59).contains(bytes[end]) { end += 1 }
            if end < limit, bytes[end] == 0x6d {
              partialUTF8 = 0
              i = end + 1
              continue
            }
          }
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
