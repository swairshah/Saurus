import AppKit
import Testing

@testable import Saurus

@Test func copyMotionAndSearch() {
  var b = CopyBuffer("first row\nhello 🐾 world\nthird")
  b.move("history_top")
  b.move("word_forward")
  #expect(b.cursor.col == 6)
  b.query = "🐾"
  let first = b.search()
  #expect(first)
  #expect(b.cursor.row == 1 && b.cursor.col == 6)
  b.toggle("char")
  b.move("line_end")
  #expect(b.selected == "🐾 world")
  b.backward = true
  b.query = "first"
  let second = b.search()
  #expect(second)
  #expect(b.selected == "first row\nhello 🐾")
}
@Test func copyRectangleAndRepeat() {
  var b = CopyBuffer("012345\nabcdef\n12")
  b.move("history_top")
  b.move("right")
  b.toggle("block")
  b.move("down")
  b.move("right", 2)
  #expect(b.selected == "123\nbcd")
  b.move("history_bottom")
  #expect(b.selected == "1\nb\n2")
  b.toggle("line")
  #expect(b.selected == "012345\nabcdef\n12\n")
  b.move("history_top")
  b.find("f", "5", 1)
  #expect(b.cursor.col == 5)
}

@Test @MainActor func copySelectionChordsTakePriorityOverPaneShortcuts() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.shortcutOverrides = [:]
  func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    #expect(ws.handle(event))
  }
  let positions: [(UInt16, NSEvent.ModifierFlags, Int, Int)] = [
    (123, .shift, 2, 4), (124, .shift, 2, 6), (125, .shift, 3, 5), (126, .shift, 1, 5),
    (123, [.option, .shift], 2, 4), (124, [.option, .shift], 2, 8),
    (123, [.command, .shift], 2, 0), (124, [.command, .shift], 2, 10),
    (126, [.command, .shift], 0, 5), (125, [.command, .shift], 4, 5),
    (115, .shift, 2, 0), (119, .shift, 2, 10), (116, .shift, 0, 5), (121, .shift, 4, 5),
  ]
  for (code, flags, row, col) in positions {
    var buf = CopyBuffer(Array(repeating: "one two end", count: 5).joined(separator: "\n"))
    buf.cursor = .init(row: 2, col: 5)
    buf.page = 2
    buf.top = 1
    ws.copyBuffer = buf
    try press(code, flags)
    #expect(ws.copyBuffer?.anchor == buf.cursor)
    #expect(ws.copyBuffer?.cursor == CopyBuffer.Point(row: row, col: col))
    #expect(ws.copyBuffer?.mode == "char")
  }
  ws.local.config = ["key_steps": [[
    "op": "bind", "keys": ["ctrl+l"], "action": "pane.copy_mode.move",
    "args": ["to": "right", "count": 3, "select": true],
  ] as Object]]
  ws.copyBuffer = CopyBuffer("testing")
  #expect(ws.copyKey("ctrl+l", characters: ""))
  #expect(ws.copyBuffer?.selected == "test")
}

@Test func copyRepeatedMotionsPreservePagePositionAndColumn() {
  var b = CopyBuffer("long line\nx\nlong line\nlong line\nlong line\nlong line")
  b.page = 3
  b.move("history_top")
  b.move("right", 4)
  b.move("down")
  #expect(b.cursor.col == 0)
  b.move("down")
  #expect(b.cursor.col == 4)
  b.move("page_down")
  #expect(b.cursor.row == 5 && b.top == 3)
  b.move("page_up")
  #expect(b.cursor.row == 2 && b.top == 0)
  b.move("up")
  b.move("line_start")
  b.move("up")
  #expect(b.cursor.col == 0)
  var words = CopyBuffer("a\none two three four five six")
  words.move("history_top")
  words.move("word_forward", 5)
  #expect(words.cursor == .init(row: 1, col: 19))
}

@Test @MainActor func copyRepeatedTillSkipsPreviousTarget() {
  let ws = Workspace()
  ws.copyBuffer = CopyBuffer("aa:bb:cc:dd:ee")
  for key in ["2", "t", ":", ";"] {
    #expect(ws.copyKey(key, characters: key))
  }
  #expect(ws.copyBuffer?.cursor.col == 7)
  #expect(ws.copyKey(",", characters: ","))
  #expect(ws.copyBuffer?.cursor.col == 6)
  #expect(ws.copyKey(";", characters: ";"))
  #expect(ws.copyBuffer?.cursor.col == 7)
}

@Test @MainActor func shiftSelectionAndVisualModeHaveSeparateLifetimes() {
  let ws = Workspace()
  var b = CopyBuffer((0..<20).map { "test \($0)" }.joined(separator: "\n"))
  b.page = 4
  b.move("history_top")
  b.move("right", select: true)
  #expect(b.selected == "te")
  b.move("right")
  #expect(b.anchor == nil)
  b.toggle("line")
  b.move("down", select: true)
  b.move("down")
  #expect(b.selected == "test 0\ntest 1\ntest 2\n")
  ws.copyBuffer = b
  ws.perform("client.scroll.pages", ["count": 0.5])
  #expect(ws.copyBuffer?.cursor.row == 4)
  #expect(ws.copyBuffer?.top == 2)
  ws.perform("client.scroll.lines", ["count": -1])
  #expect(ws.copyBuffer?.cursor.row == 3)
  ws.perform("client.scroll.bottom")
  #expect(ws.copyBuffer?.cursor.row == 19)
  ws.perform("client.scroll.page_up")
  #expect(ws.copyBuffer?.cursor.row == 15)
  ws.perform("client.scroll.top")
  #expect(ws.copyBuffer?.cursor.row == 0)
  #expect(ws.copyBuffer?.anchor != nil)
}
