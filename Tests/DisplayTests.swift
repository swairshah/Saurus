import Foundation
import Testing
import TerminalStream

@testable import Saurus

private let esc = "\u{1b}"
private let sgr = "\u{1b}["

private func fragments(_ text: String, into stream: inout DisplayStream, size: Int = 1) -> String {
  var body = Data()
  var remaining = Data(text.utf8)
  while !remaining.isEmpty {
    let piece = remaining.prefix(size)
    body.append(stream.render(piece))
    remaining.removeFirst(piece.count)
  }
  return String(decoding: body, as: UTF8.self)
}
@Test func fragmentedVT() {
  var stream = DisplayStream()
  let text =
    "x界" + sgr + "38;5;196mabc" + sgr + "?25l" + sgr + "4 q" + esc + "]0;title\u{7}hello" + esc
    + "Ppayload" + esc + "\\»"
  for n in 1...text.utf8.count {
    #expect(fragments(text, into: &stream, size: n) == text)
    #expect(stream.atBoundary)
    #expect(!stream.visible)
    #expect(stream.requestedStyle == 4)
    _ = fragments(sgr + "?25h", into: &stream)
    #expect(stream.visible)
  }
  let bytes = Data("界".utf8)
  #expect(stream.render(bytes.prefix(1)) == bytes.prefix(1))
  #expect(!stream.atBoundary)
  #expect(stream.render(bytes.dropFirst()) == bytes.dropFirst())
  #expect(stream.atBoundary)
  let overlong = sgr + String(repeating: "1", count: 1024) + "m"
  #expect(fragments(overlong, into: &stream) == overlong)
  #expect(stream.atBoundary)
}

@Test func foregroundOnly() {
  var stream = DisplayStream()
  stream.palette = TextPalette([1: "ff0000", 2: "#00ff00", 12: "0000ff", 7: "cccccc"])
  let samples = [
    "1;38;2;255;0;0;48;2;38;5;196;4": "1;31;48;2;38;5;196;4",
    "38;5;196": "31", "38:2::0:252:0": "32", "38:2:0:0:255": "94",
    "38:5:252;58;2;38;2;5": "37;58;2;38;2;5",
    "38;5;2": "38;5;2", "48;5;38;2;5": "48;5;38;2;5",
    "38;2;777;0;0": "38;2;777;0;0", "38;2;0": "38;2;0",
    "48:2::38:0:4": "48:2::38:0:4",
  ]
  for (sequence, replacement) in samples {
    let original = sgr + sequence + "m"
    #expect(fragments(original, into: &stream) == sgr + replacement + "m")
    let title = esc + "]0;" + original + "\u{7}"
    #expect(fragments(title, into: &stream) == title)
    let dcs = esc + "P" + original + esc + "\\"
    #expect(fragments(dcs, into: &stream) == dcs)
  }
}

@Test func mixedColorsInRedraw() {
  let palette = TextPalette([1: "#ff0000", 2: "#00ff00", 12: "#0000ff", 7: "#eeeeee"])
  let cases = [
    ("1;38;5;196;48;2;38;5;196;58;5;38;38:2:0:0:0:255", "1;31;48;2;38;5;196;58;5;38;94"),
    (";38:5:46;38;2;0;0;255;;4:3;", ";32;94;;4:3;"),
    ("38;5;255;58:2::38:5:196;48:5:38", "37;58:2::38:5:196;48:5:38"),
    ("38;5;9;38;2;000;255;0;48;5;38", "38;5;9;32;48;5;38"),
    ("38:2:1:255:0:0;38:5:196:;38:2::255::0;38;5;46", "38:2:1:255:0:0;38:5:196:;38:2::255::0;32"),
    ("38;2;255;0;0;48;2;1", "38;2;255;0;0;48;2;1"),
    ("38;2;255;0;0;58;9;38;5;46", "38;2;255;0;0;58;9;38;5;46"),
    ("38;5;9999999999999999999999999;38;5;16", "38;5;9999999999999999999999999;94"),
  ]
  for (input, expected) in cases {
    let packet = sgr + "?25l" + sgr + input + "mX" + sgr + "0m" + sgr + "?25h"
    let mapped = sgr + "?25l" + sgr + expected + "mX" + sgr + "0m" + sgr + "?25h"
    for size in 1...packet.utf8.count {
      var stream = DisplayStream()
      #expect(fragments(packet, into: &stream, size: size) == packet)
      stream.palette = palette
      #expect(fragments(packet, into: &stream, size: size) == mapped)
      #expect(stream.atBoundary && stream.visible)
    }
  }
}

@Test func cursorControl() {
  var stream = DisplayStream()
  stream.forcedStyle = DisplayStream.shape("bar")
  for shape in 0...6 {
    #expect(fragments(sgr + "\(shape) q", into: &stream) == sgr + "6 q")
  }
  stream.forcedStyle = nil
  stream.customBlink = true
  #expect(fragments(sgr + "1 q", into: &stream) == sgr + "2 q")
  #expect(fragments(sgr + "3 q", into: &stream) == sgr + "4 q")
  #expect(fragments(sgr + "5 q", into: &stream) == sgr + "6 q")
  #expect(fragments(sgr + "?1;25l", into: &stream) == sgr + "?1;25l")
  #expect(!stream.visible)
  _ = fragments(esc + "c", into: &stream)
  #expect(stream.visible)
  #expect(CursorTiming.delay("custom", 150) == 0.15)
  #expect(CursorTiming.delay("custom", 0) == 0)
  #expect(CursorTiming.delay("custom", 537) == 0.537)
  #expect(CursorTiming.delay("custom", 9999) == 2)
  #expect(CursorTiming.delay("fast", 0) == 0.25)
  #expect(CursorTiming.delay("off", 500) == 0)
  #expect(CursorTiming.delay("fast", 500) < CursorTiming.delay("slow", 500))
}

@Test func redrawAcrossPacketBoundaries() {
  let row = String(repeating: "界.", count: 42)
  let draw = sgr + "?2026h" + sgr + "38;5;196m" + row + sgr + "0m" + sgr + "1 q"
  let clear = sgr + "2K" + sgr + "?2026l" + esc + "]2;done\u{7}"
  let want = sgr + "?2026h" + sgr + "31m" + row + sgr + "0m" + sgr + "2 q" + clear
  for size in [1, 2, 7, 64, 127, 256, 8192] {
    var stream = DisplayStream()
    stream.palette = TextPalette([1: "#ff0000"])
    stream.customBlink = true
    #expect(fragments(draw + clear, into: &stream, size: size) == want)
    #expect(stream.atBoundary)
  }
}

@Test func focusTrackingAcrossReplayAndMixedModePackets() {
  let enter = sgr + "?1000;1004;1006;12;25h"
  for chunk in 1...enter.utf8.count {
    var stream = DisplayStream()
    stream.customBlink = true
    stream.serverFocus = true
    #expect(fragments(enter, into: &stream, size: chunk) == sgr + "?1000;1006;25h")
    #expect(stream.focusReporting)
    let save = sgr + "?1004s" + sgr + "?1004;25l"
    #expect(fragments(save, into: &stream, size: chunk) == sgr + "?25l")
    #expect(!stream.focusReporting && !stream.visible)
    #expect(fragments(sgr + "?1004r", into: &stream, size: chunk).isEmpty)
    #expect(stream.focusReporting)
    let query = sgr + "?1004$p"
    #expect(fragments(query, into: &stream, size: chunk) == query)
    stream.beginReplay()
    #expect(!stream.focusReporting)
    #expect(fragments(sgr + "?1004r", into: &stream).isEmpty)
    #expect(!stream.focusReporting)
  }
  var standalone = DisplayStream()
  #expect(fragments(enter, into: &standalone) == enter)
}

@Test func screenTransitionAcrossPacketBoundaries() {
  for flag in ["47", "1047", "1049"] {
    let enter = sgr + "?25;" + flag + ";1006h"
    let leave = sgr + "?" + flag + "l"
    for chunk in 1...enter.utf8.count {
      var stream = DisplayStream()
      #expect(fragments(enter, into: &stream, size: chunk) == enter)
      #expect(stream.alternateScreen && stream.visible)
      #expect(fragments(leave, into: &stream, size: chunk) == leave)
      #expect(!stream.alternateScreen)
      _ = fragments(enter + esc + "c", into: &stream, size: chunk)
      #expect(!stream.alternateScreen)
    }
  }
  for prefix in [esc + "]0;", esc + "P", esc + "_"] {
    var stream = DisplayStream()
    let body = prefix + "a" + sgr + "?1049h" + esc + "\\"
    #expect(fragments(body, into: &stream) == body)
    #expect(!stream.alternateScreen)
  }
}

@Test func replaceTerminalReplayClearsOldParserState() {
  for partial in [esc, sgr + "?104", esc + "]0;old title", esc + "Punfinished"] {
    var stream = DisplayStream()
    stream.forcedStyle = 6
    let start = sgr + "?1049h" + sgr + "?25l" + partial
    _ = fragments(start, into: &stream)
    #expect(!stream.atBoundary && stream.alternateScreen && !stream.visible)
    stream.beginReplay()
    #expect(stream.atBoundary && !stream.alternateScreen && stream.visible)
    let redraw = esc + "cprimary>" + sgr + "?1049h" + sgr + "2 q"
    #expect(fragments(redraw, into: &stream) == esc + "cprimary>" + sgr + "?1049h" + sgr + "6 q")
    #expect(stream.alternateScreen && stream.visible)
  }
}

@Test func cursorRequestsSurviveFragmentsAndModeRestore() {
  let changes = sgr + "?12;25s" + sgr + "?12;25l" + sgr + "?12;25r"
  for chunk in 1...changes.utf8.count {
    var stream = DisplayStream()
    stream.customBlink = true
    for n in 0...6 {
      _ = fragments(sgr + "\(n) q", into: &stream, size: chunk)
      #expect(stream.wantsBlink == (n == 0 || n % 2 == 1))
      #expect(stream.effectiveStyle == n + n % 2)
    }
    stream.forcedStyle = 6
    _ = fragments(sgr + "2 q", into: &stream, size: chunk)
    #expect(!stream.wantsBlink && stream.effectiveStyle == 6)
    #expect(fragments(sgr + "?12h", into: &stream, size: chunk).isEmpty)
    #expect(stream.wantsBlink)
    #expect(fragments(changes, into: &stream, size: chunk) == changes)
    #expect(stream.visible && stream.wantsBlink)
    #expect(fragments(sgr + "?12;25;1049h", into: &stream, size: chunk) == sgr + "?25;1049h")
    #expect(stream.alternateScreen && stream.visible && stream.wantsBlink)
    _ = fragments(sgr + "?12;25l", into: &stream, size: chunk)
    #expect(!stream.visible && !stream.wantsBlink)
    _ = fragments(sgr + "!p", into: &stream, size: chunk)
    #expect(stream.visible && stream.wantsBlink && stream.requestedStyle == 0)
  }
}

@Test func programCursorColorsFollowTheStream() {
  let osc = esc + "]"
  let st = esc + "\\"
  for chunk in [1, 2, 5, 15, 65536] {
    var stream = DisplayStream()
    for (spec, color) in [
      ("#f83", "FF8833"), ("#124ABC", "124ABC"), ("rgb:1/80/ffff", "1180FF"),
      ("rgbi:1/0.5/0", "FF7F00"), ("medium spring green", "00FA9A"), ("OrAnGe", "FFA500"),
    ] {
      for end in [st, "\u{7}"] {
        let raw = osc + "12;" + spec + end
        #expect(fragments(raw, into: &stream, size: chunk) == raw)
        #expect(stream.cursorColor == color)
      }
    }
    for bad in [
      osc + "12;?" + st, osc + "12;not-a-color" + st, osc + "12;#123\u{18}",
      osc + "12;rgbi:nan/0/1" + st, esc + "P12;#fff" + st,
      osc + "12;" + String(repeating: " ", count: 300) + "red" + st,
      osc + "52;c;YWJj" + st, osc + "2;cursor" + st,
    ] {
      #expect(fragments(bad, into: &stream, size: chunk) == bad)
      #expect(stream.cursorColor == "FFA500")
    }
    _ = fragments(osc + "10;?;?;#369" + st, into: &stream, size: chunk)
    #expect(stream.cursorColor == "336699")
    _ = fragments(osc + "112" + st, into: &stream, size: chunk)
    #expect(stream.cursorColor == nil)
    _ = fragments(osc + "12;#fff" + st + esc + "c", into: &stream, size: chunk)
    #expect(stream.cursorColor == nil)
    _ = fragments(osc + "12;#fff" + st + osc + "12;#123", into: &stream, size: chunk)
    stream.beginReplay()
    _ = stream.render(Data(st.utf8))
    #expect(stream.cursorColor == nil && stream.atBoundary)
  }
}
