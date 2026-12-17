// Pointer hit testing, copy-mode wrapping and rectangular selection all
// measure columns in terminal cells, independent of the Swift string index.
enum TerminalCells {
  // Each boundary flips membership. Count boundaries at or before the
  // scalar so an even count means we're outside all the half-open ranges.
  private static func contains(_ value: UInt32, in boundaries: [UInt32]) -> Bool {
    var lo = 0
    var hi = boundaries.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if boundaries[mid] <= value { lo = mid + 1 } else { hi = mid }
    }
    return !lo.isMultiple(of: 2)
  }

  static func width(_ character: Character) -> Int {
    if character.isASCII { return 1 }
    var scalars = character.unicodeScalars.makeIterator()
    guard var previous = scalars.next()?.value else { return 1 }
    var cells = contains(previous, in: TerminalWidths.wide) ? 2 : 1
    while let value = scalars.next()?.value {
      if value == 0xFE0E || value == 0xFE0F {
        // Only registered emoji bases support text and emoji presentation.
        guard contains(previous, in: TerminalWidths.variationBase) else { continue }
        cells = value == 0xFE0E ? 1 : 2
      } else if cells == 1 && !contains(value, in: TerminalWidths.zero) {
        // Two spacing scalars can form one grapheme, as in Indic conjuncts.
        cells = 2
      }
      previous = value
    }
    return cells
  }

  static func index(_ line: String, at cell: Int) -> Int {
    var x = 0
    for (i, character) in line.enumerated() {
      x += width(character)
      if x > cell { return i }
    }
    return line.count
  }
}
