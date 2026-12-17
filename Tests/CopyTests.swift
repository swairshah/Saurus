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
  #expect(b.cursor == .init(row: 2, col: 0))
  #expect(b.selected == "01\nab\n12")
  b.move("right")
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
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: code))
    #expect(ws.handle(event))
  }
  let positions: [(UInt16, NSEvent.ModifierFlags, Int, Int)] = [
    (123, .shift, 2, 4), (124, .shift, 2, 6), (125, .shift, 3, 5), (126, .shift, 1, 5),
    (123, [.option, .shift], 2, 4), (124, [.option, .shift], 2, 8),
    (123, [.command, .shift], 2, 0), (124, [.command, .shift], 2, 10),
    (126, [.command, .shift], 0, 0), (125, [.command, .shift], 4, 0),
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
  ws.local.config = [
    "key_steps": [
      [
        "op": "bind", "keys": ["ctrl+l"], "action": "pane.copy_mode.move",
        "args": ["to": "right", "count": 3, "select": true],
      ] as Object
    ]
  ]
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

@Test @MainActor func copyShortcutRecordingAndExport() throws {
  let ws = Workspace()
  let saved = [
    "copy/left": "x", "copy/select_right": "z", "copy/digit_1": "i",
    "copy/find_backward": "ctrl+r", "client.tab.next": "ctrl+r",
  ]
  ws.shortcutOverrides = saved
  let map = ShortcutMap(saved: saved, lua: ["copy/x", "copy/g>g"])
  #expect(map.problem("x", for: "copy/left") == nil)
  #expect(map.problem("h", for: "copy/down") == nil)
  #expect(map.problem("left", for: "copy/down") != nil)
  #expect(map.problem("ctrl+r", for: "client.tab.next") == nil)
  #expect(map.problem("ctrl+r", for: "copy/find_backward") == nil)
  #expect(map.problem("cmd+q", for: "copy/left") != nil)
  #expect(map.problem("x", for: "client.tab.next") != nil)
  #expect(map.shadowsLua("copy/g") && !map.shadowsLua("x"))
  #expect(map.export.contains(#"rex.unbind("copy/h", "pane.copy_mode.move")"#))
  #expect(map.export.contains(#"rex.bind("copy/x", "pane.copy_mode.move", { to = "left" })"#))
  #expect(
    map.export.contains(
      #"rex.bind("copy/z", "pane.copy_mode.move", { select = true, to = "right" })"#))
  #expect(map.export.contains(#"rex.bind("copy/i", "pane.copy_mode.count", { digit = 1 })"#))
  #expect(
    map.export.contains(
      #"rex.bind("copy/ctrl+r", "pane.copy_mode.find", { direction = "backward", till = false })"#))
  let choices = ws.shortcutChoices()
  let left = try #require(choices.first { $0.id == "copy/left" })
  #expect(choices.filter { $0.id == "client.key.forward" }.count == 1)
  #expect(!ws.choices().contains { $0.id == "copy/left" })
  #expect(ws.shortcuts.matchingKey(ShortcutFilter("copy mode"), for: left) == "x")
  #expect(ws.shortcuts.matchingKey(ShortcutFilter("left"), for: left) == "left")
  #expect(ws.shortcuts.shortcuts["copy/select_right"] == "z")
  #expect(ws.shortcuts.shortcuts["copy/digit_1"] == "i")
  #expect(ws.shortcuts.shortcuts["copy/find_backward"] == "ctrl+r")
}

@Test @MainActor func copySequencesAndRecorderStayInCopyMode() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.local.config = [
    "key_steps": [
      [
        "op": "bind", "mode": "copy", "keys": ["g", "g"], "action": "pane.copy_mode.move",
        "args": ["to": "history_top"],
      ],
      [
        "op": "bind", "mode": "copy", "keys": ["x"], "action": "pane.copy_mode.move",
        "args": ["to": "down"],
      ],
      ["op": "remove", "mode": "copy", "keys": ["j"], "action": "pane.copy_mode.move"],
    ] as [Object]
  ]
  ws.shortcutOverrides = ["copy/right": "x"]
  func press(_ letter: String, _ code: UInt16) throws -> Bool {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false,
        keyCode: code))
    return ws.handle(event)
  }
  #expect(try !press("x", 7))
  ws.copyBuffer = CopyBuffer("0123456789abc\nsecond")
  #expect(try press("g", 5))
  #expect(ws.sequence.mode == "copy")
  #expect(try press("g", 5))
  #expect(ws.sequence.isEmpty && ws.copyBuffer?.cursor.row == 0)
  #expect(try press("j", 38))
  #expect(ws.copyBuffer?.cursor.row == 0)
  #expect(try press("l", 37))
  #expect(ws.copyBuffer?.cursor.col == 0)
  #expect(try press("1", 18))
  #expect(try press("0", 29))
  #expect(try press("x", 7))
  #expect(ws.copyBuffer?.cursor == .init(row: 0, col: 10))
  #expect(try press("q", 12))
  #expect(ws.copyBuffer == nil)
  #expect(try !press("x", 7))
}

@Test func softWrapsAreVisualRowsAndNotNewlines() {
  var b = CopyBuffer("0123456789\r\nabcdef\n", columns: 4)
  #expect(b.lines == ["0123", "4567", "89", "abcd", "ef", ""])
  b.move("history_top")
  b.move("right", 2)
  b.toggle("char")
  b.move("down", 3)
  #expect(b.selected == "23456789\nabc")
  b.toggle("line")
  #expect(b.selected == "0123456789\nabcd\n")
  b.toggle("block")
  #expect(b.selected == "2\n6\n\nc")
  #expect(CopyBuffer("", columns: 10).lines == [""])
}

@Test func copyUsesCellWidthsAcrossDifferentScripts() {
  var b = CopyBuffer("界a界b\n0123\n🐾ab\ne\u{301}xyz", columns: 4)
  #expect(b.lines == ["界a", "界b", "0123", "🐾ab", "e\u{301}xyz"])
  b.move("history_top")
  b.move("right")
  #expect(b.column(b.cursor) == 2)
  b.toggle("block")
  b.move("down", 3)
  #expect(b.cursor.col == 1)
  #expect(b.selected == "a\nb\n2\na")
  b.move("down")
  #expect(b.cursor.col == 2 && b.selected.hasSuffix("\ny"))
  b.toggle("block")
  b.move("line_start")
  b.move("up", 4)
  b.toggle("char")
  b.move("down")
  #expect(b.selected == "界a界")
}

@Test func copyUnicodeGridMatchesTerminalWidths() {
  // Cursor positions measured with Ghostty, including sequences whose base
  // width changes when a presentation selector or a vowel sign follows it.
  let samples: [(String, Int)] = [
    ("⏰\u{fe0e}", 1), ("⏰", 2), ("☕\u{fe0e}", 1), ("☕️", 2),
    ("क्‍ष", 2), ("कि", 2), ("स्त्री", 2), ("நி", 2), ("กิ", 1),
    ("1\u{20e3}", 1), ("1️⃣", 2), ("e\u{301}", 1), ("🇯🇵", 2),
    ("👩🏽‍💻", 2), ("☝🏽", 2), ("日\u{fe0e}", 2), ("a\u{fe0f}", 1),
  ]
  for (text, cells) in samples {
    let line = ">" + text + "$"
    var b = CopyBuffer(line, columns: cells + 1)
    #expect(b.lines == [">" + text, "$"])
    b.move("history_top")
    b.move("right")
    b.toggle("block")
    #expect(b.selectedCells(0) == 1..<(1 + cells), "\(text)")
    #expect(b.selected == text)
    b.resize(columns: 20, rows: 10)
    b.move("right")
    #expect(b.column(b.cursor) == cells + 1, "\(text)")
    #expect(VisibleLinks.location(in: line, row: 0, column: cells + 1, columns: 20)
      == text.utf16.count + 1, "\(text)")
    var screen = CanvasScreen()
    screen.read(">" + text + "\u{1b}[32m$")
    #expect(screen.runs.last?.x == cells + 1, "\(text)")
  }
}

@Test func copyWrapKeepsGraphemesAtEveryColumn() {
  let inputs = [
    "", "\n\r\n\n", "a\r\nb\r\nc\r", "hello   world", "☕︎e\u{301}1️⃣X👨‍👩‍👧‍👦y", "x🇯🇵🇮🇳x",
    "a\u{0301}\u{0308}b☝🏽cd", "अक्षर नमस्ते\nதமிழ்", "λ界a界", "build › ./app\n✅",
  ]
  for text in inputs {
    let logical = text.split(
      omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }
    ).map(String.init)
    var b = CopyBuffer(text)
    #expect(b.source == logical)
    for width in 1...16 {
      var expected = [String]()
      for line in logical {
        var row = ""
        var cells = 0
        for c in line {
          let n = TerminalCells.width(c)
          if cells > 0 && cells + n > width {
            expected.append(row)
            row = ""
            cells = 0
          }
          row.append(c)
          cells += n
        }
        expected.append(row)
      }
      b.resize(columns: width, rows: 5)
      #expect(b.lines == expected)
    }
  }
}

@Test func copyLargeHistorySurvivesReflow() {
  let row = "    11:31:12    /src/components/long-path-to-build-output/symbols+build.log [complete]  some more text "
  let count = 20_000
  let text = Array(repeating: row + row, count: count).joined(separator: "\n")
  let start = ContinuousClock.now
  var b = CopyBuffer(text, columns: 120)
  let opened = ContinuousClock.now
  #expect(b.lines.count == count * 2)
  b.move("history_top")
  b.toggle("line")
  b.move("history_bottom")
  b.resize(columns: 52, rows: 34)
  let resized = ContinuousClock.now
  #expect(b.lines.count == count * 4)
  // The cursor stays on the first character of the original last visual row.
  #expect(b.cursor == .init(row: b.lines.count - 2, col: 16))
  b.move("history_bottom")
  #expect(b.selected.utf8.elementsEqual((text + "\n").utf8))
  print("Copy 20,000 lines opened in \(start.duration(to: opened)), resized in \(opened.duration(to: resized))")
}

@Test func copyResizePreservesReversedSelectionAndHardBreaks() {
  var b = CopyBuffer("head\r\n012界👩‍💻e\u{301}z\n\nabcdef\n", columns: 20)
  b.move("history_top")
  b.move("down", 3)
  b.move("right", 4)
  b.toggle("char")
  b.move("up", 2)
  let expected = "界👩‍💻e\u{301}z\n\nabcde"
  #expect(b.selected == expected)
  b.pending = "f"
  b.count = 2
  for width in [3, 1, 4, 8, 2, 20] {
    b.resize(columns: width, rows: 2)
    #expect(b.selected == expected)
    #expect(b.cursor < b.anchor!)
    #expect(b.lines[b.cursor.row].dropFirst(b.cursor.col).first == "界")
    #expect((b.top..<(b.top + b.page)).contains(b.cursor.row))
    #expect(b.pending == "f" && b.count == 2)
    b.swapEnds()
    #expect(b.selected == expected && b.cursor > b.anchor!)
    b.swapEnds()
  }
  b.resize(columns: 20, rows: 20)
  #expect(b.top == 0 && b.lines.last == "")
}

@Test func copyResizeRemapsVisualRowsAndPreferredColumn() {
  var b = CopyBuffer("0123456789\nabcde\nvwxyz", columns: 10)
  b.move("history_top")
  b.move("right", 8)
  b.move("down")
  b.toggle("block")
  b.move("up")
  b.resize(columns: 5, rows: 2)
  #expect(b.selected == "89\nde")
  b.move("down", 2)
  #expect(b.cursor == .init(row: 3, col: 3))
  b.toggle("line")
  #expect(b.selected == "abcde\nvwxyz\n")
  b.resize(columns: 10, rows: 4)
  #expect(b.selected == "abcde\nvwxyz\n")
}

@Test func copySearchSpansSoftWrapsOnly() {
  var b = CopyBuffer("xxab界de xxab界de\nab\n界de", columns: 4)
  b.move("history_top")
  b.query = "ab界de"
  let found = b.search()
  #expect(found && b.cursor == .init(row: 0, col: 2))
  b.resize(columns: 3, rows: 2)
  b.toggle("char")
  let next = b.search()
  #expect(next && b.selected == "ab界de xxa")
  let wrapped = b.search()
  #expect(wrapped && b.cursor == b.anchor)
  let back = b.search(opposite: true)
  #expect(back && b.selected == "ab界de xxa")
}

@Test func copyFindFromCursorInBothDirections() {
  var b = CopyBuffer("Ruby before ruby, and RUBY.\nMultiple Ruby releases ruby\nDraft > ")
  b.move("line_start")
  let hits = CopyMatches("Ruby", in: b.source)
  #expect(hits.count == 5)
  b.beginSearch(backward: true)
  b.previewSearch(hits)
  #expect(b.cursor == .init(row: 1, col: 23))
  b.finishSearch(accept: true)
  b.toggle("char")
  b.beginSearch(backward: true)
  b.previewSearch(hits)
  #expect(b.cursor == .init(row: 1, col: 9))
  #expect(b.selected == "Ruby releases r")
  b.previewSearch(hits, at: 1)
  #expect(b.cursor == .init(row: 0, col: 22))
  b.previewSearch(hits, at: 4)
  #expect(b.cursor == b.anchor)
  b.previewSearch(hits)
  b.finishSearch(accept: true)
  #expect(b.searchRanges(1).isEmpty)
  let twice = b.search(count: 2)
  #expect(twice)
  #expect(b.cursor == .init(row: 0, col: 12))
  let opposite = b.search(opposite: true)
  #expect(opposite)
  #expect(b.cursor == .init(row: 0, col: 22))
  b.beginSearch(backward: false)
  b.previewSearch(CopyMatches("draft", in: b.source))
  #expect(b.cursor == .init(row: 2, col: 0))
  b.finishSearch(accept: false)
  #expect(b.cursor == .init(row: 0, col: 22) && b.backward && b.query == "Ruby")
}

@Test func copyFindReflowAndCancel() {
  var b = CopyBuffer("🍁ab界d\ntext\nStraße\nline\nmarker\nlast row", columns: 6)
  b.resize(columns: 6, rows: 3)
  b.move("line_end")
  b.toggle("char")
  let start = b
  b.beginSearch(backward: false)
  let hits = CopyMatches("ab界d", in: b.source)
  b.previewSearch(hits)
  #expect(b.cursor == .init(row: 0, col: 1))
  #expect(b.searchRanges(0) == [1..<4] && b.searchRanges(1) == [0..<1])
  b.resize(columns: 12, rows: 2)
  #expect(b.searchRanges(0) == [1..<5])
  b.previewSearch(CopyMatches("dtext", in: b.source))
  var expected = start
  expected.resize(columns: 12, rows: 2)
  #expect(b.cursor == expected.cursor && b.top == expected.top)
  b.previewSearch(CopyMatches("ss", in: b.source))
  #expect(b.searchRanges(2) == [4..<5])
  b.finishSearch(accept: false)
  #expect(b.top == expected.top && b.cursor == expected.cursor && b.anchor == expected.anchor)
  #expect(b.query.isEmpty && b.searchRanges(2).isEmpty)
}

@Test func copyFindMixedScriptsAndRepeatedResults() {
  let lines = ["Test+TEST+test", "界Test+", "👩‍💻 e\u{301} and É", "Straße", "STRASSE"]
  let repeated = CopyMatches("tEsT+", in: lines)
  #expect(repeated.count == 3)
  #expect(repeated.ranges(from: .init(row: 0, col: 0), length: 14) == [0..<5, 5..<10])
  #expect(repeated.ranges(from: .init(row: 1, col: 2), length: 5) == [0..<4])
  let accent = CopyMatches("é", in: lines)
  #expect(accent.ranges(from: .init(row: 2, col: 0), length: 9) == [2..<3, 8..<9])
  let folded = CopyMatches("Straße", in: lines)
  #expect(folded.count == 2)
  #expect(folded.ranges(from: .init(row: 3, col: 0), length: 20) == [0..<6])
  #expect(folded.ranges(from: .init(row: 4, col: 0), length: 20) == [0..<7])
}

@Test func copyFindOverlappingBlockSelection() {
  var b = CopyBuffer("Releases\nAlpha\nRuby before ruby, and RUBY.\nTwo types of fruit banana")
  b.placeAtPrompt(row: 3, cell: 8)
  b.move("history_top")
  #expect(b.cursor == .init(row: 0, col: 0))
  b.toggle("block")
  b.move("down")
  b.move("right", 2)
  b.beginSearch(backward: false)
  let hits = CopyMatches("ana", in: b.source)
  #expect(hits.count == 2)
  b.previewSearch(hits, at: 1)
  #expect(b.searchRanges(3) == [20..<23, 22..<25])
  #expect(b.cursor == .init(row: 3, col: 22))
  b.finishSearch(accept: true)
  #expect(b.cursor == .init(row: 3, col: 20))
  #expect(b.selected.hasSuffix("fruit ba"))
  let next = b.search()
  #expect(next && b.cursor == .init(row: 3, col: 22))
  let back = b.search(opposite: true)
  #expect(back && b.cursor == .init(row: 3, col: 20))
}

@Test func copyViewportIgnoresOtherScreenScrollbar() {
  var editor = CopyBuffer("title\ntext\n")
  editor.page = 3
  #expect(editor.viewportTop(offset: 5, total: 100) { nil } == 0)
  var shell = CopyBuffer("1\n2\n3\n4\n5\n6\n7\n8")
  shell.page = 3
  #expect(shell.viewportTop(offset: 0, total: 3) { "3\n4\n5" } == 2)
  #expect(shell.viewportTop(offset: 0, total: 3) { "6\n7\n8" } == 5)
  #expect(shell.viewportTop(offset: 1, total: 7) { "a\nb\nc" } == 1)
  #expect(shell.viewportTop(offset: 4, total: 8) {
    Issue.record("The normal path should not reread the screen")
    return nil
  } == 4)
}

@Test func copyInsertionPositionAndShortBlockRows() {
  var b = CopyBuffer("12345678\nxy\n\nDraft > ", columns: 24)
  b.placeAtPrompt(row: 3, cell: 8)
  #expect(b.cursor == .init(row: 3, col: 8))
  #expect(b.column(b.cursor) == 8)
  b.toggle("block")
  b.move("history_top")
  b.move("line_start")
  #expect(b.selectedCells(1) == 0..<9 && b.selectedCells(2) == 0..<9)
  #expect(b.selected == "12345678\nxy\n\nDraft > ")
  b.swapEnds()
  #expect(b.cursor == .init(row: 3, col: 8))
  b.toggle("block")
  b.beginSearch(backward: true)
  b.previewSearch(CopyMatches("xy", in: b.source))
  b.resize(columns: 5, rows: 4)
  b.finishSearch(accept: false)
  #expect(b.cursor == .init(row: b.lines.count - 1, col: 3))
  b.resize(columns: 24, rows: 4)
  #expect(b.cursor == .init(row: 3, col: 8))
  b.move("word_backward")
  #expect(b.cursor.col == 6)
  b.move("line_end")
  #expect(b.cursor.col == 7)
  var wide = CopyBuffer("λ界", columns: 10)
  wide.placeAtPrompt(row: 0, cell: 7)
  #expect(wide.column(wide.cursor) == 7)
  wide.toggle("char")
  wide.move("line_start")
  #expect(wide.selected == "λ界")
}

@Test @MainActor func copyActionAvailabilityFollowsSelectionAndSearch() {
  let ws = activityFixture()
  #expect(ws.commandAvailable("pane.copy_mode.enter"))
  #expect(!ws.beginCopyMode()) // Fixture has no mounted terminal.
  #expect(!ws.commandAvailable("pane.copy_mode.exit"))
  #expect(!ws.commandAvailable("pane.copy_mode.yank"))
  ws.copyBuffer = CopyBuffer("one two")
  #expect(!ws.commandAvailable("pane.copy_mode.enter"))
  #expect(ws.commandAvailable("pane.copy_mode.exit"))
  #expect(!ws.commandAvailable("client.mode.exit"))
  #expect(ws.commandAvailable("pane.copy_mode.find_again"))
  #expect(!ws.commandAvailable("pane.copy_mode.swap_ends"))
  #expect(!ws.commandAvailable("pane.copy_mode.search_again"))
  ws.copyCommand("select", ["mode": "char"])
  ws.copyBuffer?.query = "two"
  ws.copyCommand("enter")
  #expect(ws.commandAvailable("pane.copy_mode.swap_ends"))
  #expect(ws.commandAvailable("pane.copy_mode.search_again"))
  ws.copyCommand("select", ["mode": "char"])
  #expect(!ws.commandAvailable("pane.copy_mode.swap_ends"))
  ws.copyCommand("exit")
  #expect(!ws.commandAvailable("pane.copy_mode.search_again"))
}
