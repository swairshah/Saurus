import Foundation
import Testing

@testable import Saurus

@Test func ghosttyColorImport() throws {
  let data = Data(
    """
    background = #191919
    foreground = efeeea
    cursor-color = #ff6677
    palette = 0=#abc456
    palette = 255=112233
    palette = 256=#654321
    command = ignore-all-non-color-directives
    """.utf8)
  let t = try ThemeFile.parse(data, name: "Example")
  #expect(t.palette == [0: "ABC456", 255: "112233"])
  #expect(t.background == "191919")
  #expect(t.cursorColor == "FF6677")
  #expect(throws: ThemeFile.Problem.invalid) {
    try ThemeFile.parse(Data("foreground = 000000".utf8), name: "Broken")
  }
}

@Test func itermColorImport() throws {
  let a = ["Red Component": 0.25, "Green Component": 0.5, "Blue Component": 0.75]
  let data = try PropertyListSerialization.data(
    fromPropertyList: ["Background Color": a, "Foreground Color": a, "Ansi 3 Color": a],
    format: .xml, options: 0)
  let t = try ThemeFile.parse(data, name: "Swatch")
  #expect(t.background == "4080BF")
  #expect(t.palette[3] == "4080BF")
}
