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

@Test func themeActionsResolveIDsAndFragments() {
  let names = TerminalSchemes.all.map(\.name)
  for theme in TerminalSchemes.all {
    let id = theme.name.lowercased().replacingOccurrences(of: " ", with: "-")
    #expect(theme.identifier == id)
    #expect(TerminalSchemes.byIdentifier[id]?.name == theme.name)
    #expect(ThemeLookup.resolve(id, among: names, fuzzy: false) == theme.name)
  }
  #expect(ThemeLookup.resolve(" buttercream_DINER ", among: names, fuzzy: false) == "Buttercream Diner")
  #expect(ThemeLookup.resolve("butter", among: names, fuzzy: false) == nil)
  #expect(ThemeLookup.resolve("btrcrm", among: names, fuzzy: true) == "Buttercream Diner")
  #expect(ThemeLookup.resolve("silver point", among: names, fuzzy: true) == "Silver Point Dark")
  #expect(ThemeLookup.resolve("spt", among: names, fuzzy: true) == "Silver Point Dark")
  #expect(ThemeLookup.resolve("MÉRINO", among: names, fuzzy: true) == "Merino Dark")
  #expect(ThemeLookup.resolve("City Lights", among: ["City Lights 2", "City Lights"], fuzzy: true)
          == "City Lights")
  #expect(ThemeLookup.resolve("!!!", among: names, fuzzy: true) == nil)
  #expect(ThemeLookup.resolve("missing scheme", among: names, fuzzy: true) == nil)
}

@Test func builtInTerminalPalettes() throws {
  // Values reported by a fresh Rex 2439 terminal via OSC 4, 10, 11 and 12.
  let light = try #require(TerminalSchemes.byName[TerminalSchemes.defaultLight])
  let night = try #require(TerminalSchemes.byName[TerminalSchemes.defaultDark])
  #expect(light.name == "Merino Light")
  #expect(night.name == "Merino Dark")
  #expect(light.definition(false).palette[20] == "6284E2")
  #expect(night.definition(false).palette[20] == "4A85CB")
  #expect(night.definition(true).palette[20] == "5483CB")
  let buttercream = try #require(TerminalSchemes.byName["Buttercream Diner"])
  #expect(buttercream.definition(false).palette[20] == "6B8CB3")
  for wide in [true, false] {
    let noir = try #require(TerminalSchemes.byName["Static Noir"]).definition(wide)
    #expect(noir.palette[8] == "666666")
    #expect(noir.palette[237] == "3A3A3A")
  }
}
