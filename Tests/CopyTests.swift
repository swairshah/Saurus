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
