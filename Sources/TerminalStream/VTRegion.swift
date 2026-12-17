import Foundation

// API 31 returns the entire terminal even when an area was requested.
// A Ghostty VT capture resets style at row boundaries. Keep blank rows and
// count physical lines (including soft wraps) before decoding the styles.
package struct VTRegion {
  let rows: Int
  package let above: Int?
  let below: Int

  package init(rows: Int, above: Int? = nil, below: Int = 0) {
    self.rows = rows
    self.above = above
    self.below = below
  }

  // For Copy Mode we know the distance to either end of the frozen buffer.
  // An active-screen request is always relative to the end of scrollback.
  var fromEnd: Bool { above.map { below < $0 } ?? true }

  // Credit complete rows we already have at the beginning of a paged
  // result. For a jump near the middle this can avoid a second seek.
  package func readFromEnd(after prefix: String) -> Bool {
    guard fromEnd, let above, below > 0 else { return fromEnd }
    var missing = above - below
    for byte in prefix.utf8 where byte == 10 {
      missing -= 1
      if missing == 0 { return false }
    }
    return true
  }

  // Walk longer histories with a bounded window. A page can end in the
  // middle of an escape sequence or a soft-wrapped line. Drop only rows
  // whose terminating LF we have already seen, up to the requested row.
  package func advance(_ text: inout String, firstRow: inout Int, offset: inout Int) {
    guard let above, firstRow < above else { return }
    let kept: String? = text.withUTF8 { bytes in
      var drop = 0
      var count = 0
      for i in bytes.indices where bytes[i] == 10 {
        count += 1
        drop = i + 1
        if firstRow + count == above { break }
      }
      guard count > 0 else { return nil }
      firstRow += count
      offset += drop
      return String(decoding: bytes[drop...], as: UTF8.self)
    }
    if let kept { text = kept }
  }

  package enum Part { case complete, prefix, suffix }

  package func extract(_ source: String, part: Part = .complete, firstRow: Int = 0) -> String? {
    guard rows > 0 else { return nil }
    var text = source
    let backwards = part == .complete ? fromEnd : part == .suffix
    guard backwards || above != nil else { return nil }
    let skip = backwards ? below : (above ?? 0) - firstRow
    guard skip >= 0 else { return nil }
    return text.withUTF8 { bytes in
      var start = 0
      var end = bytes.count
      var breaks = 0
      // A seek may start inside a scalar or escape sequence. Only use
      // complete rows, bounded by LF or a known end of the original capture.
      for n in bytes.indices {
        let i = backwards ? bytes.count - n - 1 : n
        guard bytes[i] == 10 else { continue }
        breaks += 1
        if breaks == skip {
          if backwards { end = i } else { start = i + 1 }
        }
        if breaks == skip + rows {
          if backwards { start = i + 1 } else { end = i }
          break
        }
      }
      if part == .complete {
        // A server with area support already returned exactly our region.
        if breaks < rows { return source }
        guard breaks >= skip + rows - 1 else { return nil }
      } else {
        guard breaks == skip + rows else { return nil }
      }
      return String(decoding: bytes[start..<end], as: UTF8.self)
    }
  }
}
