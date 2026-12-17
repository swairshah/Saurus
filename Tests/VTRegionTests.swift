import Foundation
import Testing

@testable import Saurus

@Test func copyRegionRespectsAbsoluteAndActiveRows() throws {
  let esc = "\u{1b}"
  let lines = (0..<11).map { "\(esc)[3\($0 % 7)mrepeat\(esc)[0m" }
  let all = lines.joined(separator: "\r\n")
  var buffer = CopyBuffer(
    Array(repeating: "repeat", count: lines.count).joined(separator: "\n"), columns: 20)
  buffer.page = 2
  for row in 0...9 {
    buffer.top = row
    let sample = buffer.sample
    let short = lines[row...row + 1].joined(separator: "\r\n")
    for capture in [all, short] {
      let vt = try #require(sample.region.extract(capture))
      let styles = try #require(sample.decode(vt))
      #expect(styles.rows[row]?.first?.style.ink == .index(row % 7))
      #expect(styles.rows[row + 1]?.first?.style.ink == .index((row + 1) % 7))
    }
  }
}

@Test func copyRegionRejectsCutRowsAndChangedText() throws {
  let first = VTRegion(rows: 2, above: 1, below: 3)
  #expect(first.extract("a\nb\nc", part: .prefix) == nil)
  #expect(first.extract("a\nb\nc\nd", part: .prefix) == "b\nc")
  let last = VTRegion(rows: 2, above: 3, below: 1)
  #expect(last.extract("d\ne\nf", part: .suffix) == nil)
  #expect(last.extract("\u{fffd}\nd\ne\nf", part: .suffix) == "d\ne")
  var buf = CopyBuffer("a\nb\nc\nd\ne\nf", columns: 4)
  buf.page = 2
  buf.top = 3
  let changed = try #require(buf.sample.region.extract("a\nb\nc\nd\nchanged\nf"))
  #expect(buf.sample.decode(changed) == nil)
}

@Test @MainActor func copyRegionDiscardsStaleOrMixedPages() throws {
  let ws = activityFixture()
  let host = ws.local
  host.bridge = Bridge("")
  func begin() throws -> (Object) -> Void {
    var buf = CopyBuffer("left\nright", columns: 80)
    buf.page = 2
    ws.copyBuffer = buf
    ws.sampleCopyStyles()
    let key = try #require(ws.copyBuffer?.pendingStyles.keys.first)
    let route = host.routes.removeValue(forKey: key)
    let respond = try #require(route)
    respond(["payload": ["id": 4, "total": 10, "content": "left\n"] as Object])
    let next = try #require(host.routes.keys.first)
    let continuation = host.routes.removeValue(forKey: next)
    return try #require(continuation)
  }
  let invalid = try begin()
  invalid(["payload": ["id": 9, "total": 10, "data": "right"] as Object])
  #expect(ws.copyBuffer?.pendingStyles.isEmpty == true)
  #expect(ws.copyBuffer?.styledPages.isEmpty == true)
  let late = try begin()
  ws.copyBuffer = CopyBuffer("other", columns: 80)
  late(["payload": ["id": 4, "total": 10, "data": "ri"] as Object])
  #expect(host.routes.isEmpty)
  #expect(ws.copyBuffer?.styledPages.isEmpty == true)
}
