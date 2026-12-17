import Foundation
import TerminalStream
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

@Test @MainActor func copyRegionReusesHistoryUntilResize() async throws {
  let ws = activityFixture()
  let host = ws.local
  host.bridge = Bridge("")
  let rows = (0..<40).map { "row \($0)" }
  var buf = CopyBuffer(rows.joined(separator: "\n"), columns: 40)
  buf.page = 2
  ws.copyBuffer = buf
  ws.sampleCopyStyles()
  let key = try #require(ws.copyBuffer?.pendingStyles.keys.first)
  let full = rows.map { "\u{1b}[36m\($0)\u{1b}[0m" }.joined(separator: "\r\n")
  host.routes.removeValue(forKey: key)?(["payload": ["content": full]])
  func waitForStyle(_ row: Int) async throws {
    for _ in 0..<100 where ws.copyBuffer?.pendingStyles.isEmpty == false {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(ws.copyBuffer?.spans(row).first?.style.ink == .index(6))
  }
  try await waitForStyle(0)
  #expect(ws.copyBuffer?.formattedHistory != nil)
  for row in [15, 31, 9, 38, 1] {
    ws.copyBuffer?.top = row
    ws.sampleCopyStyles()
    #expect(host.routes.isEmpty)
    try await waitForStyle(row)
  }
  ws.copyBuffer?.resize(columns: 24, rows: 3)
  #expect(ws.copyBuffer?.formattedHistory == nil)
}

@Test @MainActor func copyRegionRefetchesAnExpiredBlobOnce() throws {
  let ws = activityFixture()
  let host = ws.local
  host.bridge = Bridge("")
  var buf = CopyBuffer("a\nb\nc\nd\ne\nf\ng\nh\ni", columns: 40)
  buf.page = 1
  buf.top = 3
  buf.formattedHistory = .init(blob: 42, total: 17, head: "a\nb\n")
  ws.copyBuffer = buf
  ws.sampleCopyStyles(neighbors: false)
  let blob = try #require(host.routes.keys.first)
  #expect(ws.copyBuffer?.pendingStyles[blob] == nil)
  host.routes.removeValue(forKey: blob)?(["error": ["message": "expired"]])
  let fresh = try #require(host.routes.keys.first)
  #expect(ws.copyBuffer?.pendingStyles[fresh] != nil)
  #expect(ws.copyBuffer?.formattedHistory == nil)
  host.routes.removeValue(forKey: fresh)?(["error": ["message": "offline"]])
  #expect(host.routes.isEmpty && ws.copyBuffer?.pendingStyles.isEmpty == true)
}

@Test @MainActor func copyRegionDropsBlobReferencesOnDisconnect() throws {
  let ws = activityFixture()
  let host = ws.local
  host.workspace = ws
  host.bridge = Bridge("")
  var buf = CopyBuffer("one\ntwo\nthree", columns: 40)
  buf.page = 1
  buf.top = 1
  buf.formattedHistory = .init(blob: 7, total: 13, head: "one\n")
  ws.copyBuffer = buf
  ws.sampleCopyStyles(neighbors: false)
  #expect(!host.routes.isEmpty)
  host.detach("lost connection")
  #expect(ws.copyBuffer?.snapshotID == buf.snapshotID)
  #expect(ws.copyBuffer?.pendingStyles.isEmpty == true)
  #expect(ws.copyBuffer?.formattedHistory == nil)
  #expect(host.routes.isEmpty)
}

@Test func copyRegionAdvancesOnlyPastCompleteRowsBeforeTheSelection() {
  let region = VTRegion(rows: 2, above: 3, below: 15)
  let dropped = "界\r\n\r\n"
  var text = dropped + "\u{1b}[38;2;"
  var offset = 0
  var row = 0
  region.advance(&text, firstRow: &row, offset: &offset)
  #expect(offset == dropped.utf8.count && row == 2)
  #expect(text == "\u{1b}[38;2;")
  let third = "\u{1b}[38;2;12;34;56m👩🏽‍💻\u{1b}[0m\n"
  text = third + "a\n界"
  region.advance(&text, firstRow: &row, offset: &offset)
  #expect(offset == (dropped + third).utf8.count && row == 3)
  #expect(region.extract(text, part: .prefix, firstRow: row) == nil)
  text += "\nmore"
  #expect(region.extract(text, part: .prefix, firstRow: row) == "a\n界")
  #expect(region.extract(text, part: .prefix, firstRow: row + 1) == nil)
}
