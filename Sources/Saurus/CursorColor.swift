import Foundation
import TerminalStream

extension DisplayStream {
  init() { self.init(parseCursorColor: CursorColor.parse) }
}

// The native cursor gets OSC colors from Ghostty. Its Swift view model only
// publishes background changes, so the rounded and moving caret need a mirror.
enum CursorColor {
  private static let names: [String: String] = {
    guard let url = Bundle.module.url(forResource: "X11Colors", withExtension: "txt"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return [:] }
    var result = [String: String]()
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      let fields = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
      guard fields.count == 4, let r = UInt8(fields[0]), let g = UInt8(fields[1]),
        let b = UInt8(fields[2]) else { continue }
      let name = fields[3].trimmingCharacters(in: .whitespaces).lowercased()
      result[name] = String(format: "%02X%02X%02X", r, g, b)
    }
    return result
  }()

  static func parse(_ value: Substring) -> String? {
    let text = value.trimmingCharacters(in: .whitespaces)
    func channel(_ s: Substring) -> Int? {
      guard (1...4).contains(s.utf8.count), s.allSatisfy(\.isHexDigit),
        let n = Int(s, radix: 16) else { return nil }
      return n * 255 / ((1 << (s.utf8.count * 4)) - 1)
    }
    let components: [Int?]
    if text.hasPrefix("rgb:") {
      components = text.dropFirst(4).split(separator: "/", omittingEmptySubsequences: false).map(channel)
    } else if text.hasPrefix("rgbi:") {
      components = text.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false).map {
        guard let n = Double($0), (0...1).contains(n) else { return nil }
        return Int(n * 255)
      }
    } else {
      let hash = text.hasPrefix("#")
      let hex = text.dropFirst(hash ? 1 : 0)
      guard (hash ? [3, 6, 9, 12] : [3, 6]).contains(hex.count), hex.allSatisfy(\.isHexDigit)
      else { return hash ? nil : names[text.lowercased()] }
      let width = hex.count / 3
      components = (0..<3).map { channel(hex.dropFirst($0 * width).prefix(width)) }
    }
    guard components.count == 3, let r = components[0], let g = components[1],
      let b = components[2] else { return nil }
    return String(format: "%02X%02X%02X", r, g, b)
  }
}
