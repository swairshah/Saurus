import Foundation

// Matches refer to graphemes in the unwrapped snapshot. Reflow only changes
// how a visible row intersects the index, never the order or number of hits.
struct CopyMatches: Sendable {
  typealias Point = CopyBuffer.Point
  struct Hit: Sendable {
    let start: Point
    let end: Int
  }
  let query: String
  private var hits = [Hit]()
  var count: Int { hits.count }

  init(_ query: String, in lines: [String]) {
    self.query = query
    guard !query.isEmpty else { return }
    // Most scrollback is ASCII. Folding each of those rows once avoids
    // setting up a Unicode comparison for every match. Keep the original
    // indices for Unicode text, where folding can change the length.
    let ascii = query.utf8.allSatisfy { $0 < 128 }
    let folded = ascii ? query.lowercased() : query
    for (row, original) in lines.enumerated() {
      if Task.isCancelled { return }
      let simple = ascii && original.utf8.allSatisfy { $0 < 128 }
      let line = simple ? original.lowercased() : original
      let needle = simple ? folded : query
      let options: String.CompareOptions = simple ? .literal : .caseInsensitive
      var start = line.startIndex
      var offset = 0
      while start < line.endIndex, let found = line.range(
        of: needle, options: options, range: start..<line.endIndex
      ) {
        if Task.isCancelled { return }
        guard !found.isEmpty else { break }
        // Case folding can change the character count (e.g. ß and ss).
        let column = offset + line.distance(from: start, to: found.lowerBound)
        let end = column + line.distance(from: found.lowerBound, to: found.upperBound)
        hits.append(Hit(start: Point(row: row, col: column), end: end))
        // The next occurrence may begin inside this one ("ana" in "banana").
        start = line.index(after: found.lowerBound)
        offset = column + 1
      }
    }
  }

  private func firstIndex(where follows: (Hit) -> Bool) -> Int {
    var lo = 0
    var hi = hits.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if follows(hits[mid]) { hi = mid } else { lo = mid + 1 }
    }
    return lo
  }

  // Match one is the first result beyond the original cursor in the
  // requested direction. Both buttons wrap relative to that result.
  func destination(from cursor: Point, backward: Bool, offset: Int) -> Point? {
    guard !hits.isEmpty else { return nil }
    let index = backward
      ? firstIndex { $0.start >= cursor } - 1 - offset
      : firstIndex { $0.start > cursor } + offset
    return hits[(index % count + count) % count].start
  }

  func ranges(from start: Point, length: Int) -> [Range<Int>] {
    let first = firstIndex { hit in
      hit.start.row > start.row || (hit.start.row == start.row && hit.end > start.col)
    }
    var ranges = [Range<Int>]()
    for hit in hits[first...] {
      guard hit.start.row == start.row, hit.start.col < start.col + length else { break }
      let lower = max(0, hit.start.col - start.col)
      ranges.append(lower..<min(length, hit.end - start.col))
    }
    return ranges
  }
}
