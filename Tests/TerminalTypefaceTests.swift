import AppKit
import CoreText
import SwiftUI
import Testing

@testable import Saurus

// These synchronous MainActor tests exercise actual settings persistence.
// Restore the keys before another workspace can inherit a test family's styles.
private func saveTypographyDefaults() -> () -> Void {
  let defaults = UserDefaults.standard
  let previous = ["font", "fontSize", "preferences"].map { ($0, defaults.object(forKey: $0)) }
  return {
    for (key, value) in previous { defaults.set(value, forKey: key) }
  }
}

@Test @MainActor func terminalTypographyDefaultsAndAdjustments() throws {
  _ = NSApplication.shared
  let restore = saveTypographyDefaults()
  defer { restore() }
  for key in ["font", "fontSize", "preferences"] {
    UserDefaults.standard.removeObject(forKey: key)
  }
  let ws = Workspace()
  #expect(ws.size == 12 && ws.font == "Menlo")
  let size = "client.setting.terminal.typography.size"
  let height = "client.setting.terminal.typography.line_height"
  ws.perform(size, ["value": 13.75])
  ws.perform(size, ["increase": 2])
  ws.perform(height, ["value": 1.75])
  ws.perform(height, ["decrease": 2])
  #expect(ws.size == 14.75 && ws.metric(TerminalTypography.heightKey) == -0.25)
  #expect(ws.controller.lastConfigurationIssue == nil)
  #expect(ws.controller.renderedConfig.contains("adjust-cell-height = -0.25%"))
  let restored = Workspace()
  #expect(restored.size == 14.75 && restored.metric(TerminalTypography.heightKey) == -0.25)
  ws.perform(height, ["value": 999])
  #expect(ws.metric(TerminalTypography.heightKey) == 100)
  ws.perform(height, ["value": -99])
  #expect(ws.metric(TerminalTypography.heightKey) == -25)
  ws.perform(height, ["reset": true])
  ws.perform(size, ["reset": true])
  #expect(ws.size == 12 && ws.option(TerminalTypography.heightKey) == "0")
}

@Test @MainActor func terminalCharacterSpacing() throws {
  _ = NSApplication.shared
  let restore = saveTypographyDefaults()
  defer { restore() }
  let ws = Workspace()
  ws.prefs = [:]
  let item = TerminalSpacing.setting
  for (input, expected) in [
    ("24.5%", "24.5%"), ("100%", "100%"), ("2", "2"), ("-5px", "-5"),
    ("20px", "20"), ("-50%", "-50%"), ("1.25%", "1.25%"),
  ] {
    ws.perform(item.action, ["value": input])
    #expect(ws.characterSpacing == expected)
    #expect(ws.controller.lastConfigurationIssue == nil)
    #expect(ws.controller.renderedConfig.contains("adjust-cell-width = " + expected))
  }
  #expect(Workspace().characterSpacing == "1.25%")
  ws.perform(item.action, ["value": "105%"])
  #expect(ws.characterSpacing == "1.25%")
  ws.change(item, [:])
  #expect(ws.palette?.text == "1.25%")
  ws.palette?.accept?("35%")
  #expect(ws.characterSpacing == "35%")
  ws.setPreference(TerminalSpacing.units, "px")
  #expect(ws.characterSpacing == "20")
  ws.setPreference(item, "-3.2")
  #expect(ws.characterSpacing == "-3")
  ws.setPreference(TerminalSpacing.units, "%")
  ws.setPreference(item, "5.25")
  #expect(ws.characterSpacing == "5.25%")
  #expect(ws.terminalSpacing.preview(font: ws.typeface.preview(size: ws.size), scale: 2).tracking > 0)
}

@Test @MainActor func previewSpacingFollowsRenderedFontAndDisplay() throws {
  let face = TerminalTypeface(family: "Menlo", style: "", size: 64, prefs: [:])
  // The cursor preview caps a 64 pt default at 36 pt. The copy overlay can
  // also start at a pane-specific zoom before receiving its first grid.
  for size: CGFloat in [18, 36, 64] {
    let font = face.preview(size: size)
    let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
    for scale: CGFloat in [1, 2] {
      let wide = TerminalSpacing(amount: 100, unit: "%").preview(font: font, scale: scale)
      #expect(abs(wide.tracking - advance) < 0.001)
      #expect(abs(wide.width - 2 * advance) < 0.001)
      let narrow = TerminalSpacing(amount: -50, unit: "%").preview(font: font, scale: scale)
      #expect(abs(narrow.width - advance / 2) < 0.001)
      let pixels = TerminalSpacing(amount: 4, unit: "px").preview(font: font, scale: scale)
      #expect(abs(pixels.tracking - 4 / scale) < 0.001)
    }
  }
  let tiny = TerminalSpacing(amount: -5, unit: "px").preview(font: face.preview(size: 8), scale: 1)
  #expect(tiny.width >= 1)
}

@Test @MainActor func variableTerminalWeight() throws {
  _ = NSApplication.shared
  let restore = saveTypographyDefaults()
  defer { restore() }
  let ws = Workspace()
  ws.prefs = [:]
  ws.size = 18
  // Pick an actual installed variable family. The set varies with macOS language packs.
  let available = NSFontManager.shared.availableFontFamilies
  let candidates = ["Crimson Pro", "PingFang SC", "STIX Two Text", "Kefa III"] + available
  let family = try #require(
    candidates.first {
      available.contains($0)
        && TerminalTypeface(family: $0, style: "", size: 18, prefs: [:]).range != nil
    })
  ws.perform("client.setting.terminal.typography.font", ["value": family])
  let original = ws.typeface
  let bounds = try #require(original.range)
  let value = original.defaultWeight == bounds.upperBound ? bounds.lowerBound : bounds.upperBound
  ws.setFontWeight(value)
  #expect(ws.typeface.weight == value)
  #expect(ws.controller.lastConfigurationIssue == nil)
  #expect(ws.controller.renderedConfig.contains("font-variation = wght=\(value)"))
  for size: CGFloat in [13, 18, 26] {
    let preview = ws.typeface.preview(size: size)
    let axes = CTFontCopyVariation(preview) as? [NSNumber: NSNumber]
    #expect(axes?[0x7767_6874]?.intValue == value)
    #expect(preview.pointSize == size)
  }
  let restored = Workspace()
  #expect(restored.font == family && restored.typeface.weight == value)
  ws.perform("client.setting.terminal.typography.font", ["value": "Menlo"])
  #expect(ws.typeface.range == nil)
  ws.setFontWeight(540)
  #expect(!ws.controller.renderedConfig.contains("font-variation ="))
  #expect(ws.typeface.face.fontName == "Menlo-Regular")
  ws.perform("client.setting.terminal.typography.font", ["value": family])
  #expect(ws.typeface.weight == value)
  ws.setFontWeight(-1)
  #expect(ws.typeface.weight == bounds.lowerBound)
  ws.setFontWeight(10_000)
  #expect(ws.typeface.weight == bounds.upperBound)
  ws.setFontWeight(original.defaultWeight)
  #expect(!ws.controller.renderedConfig.contains("font-variation ="))
  #expect(ws.typeface.weightOverride == nil)
}

@Test @MainActor func terminalFontPickerAndActions() throws {
  _ = NSApplication.shared
  let restore = saveTypographyDefaults()
  defer { restore() }
  let fonts = TerminalFontList()
  #expect(fonts.matches("  mEnLo ", fixed: true).contains("Menlo"))
  #expect(!fonts.matches("Helvetica", fixed: true).contains("Helvetica"))
  #expect(fonts.matches("Helvetica", fixed: false).contains("Helvetica"))
  #expect(fonts.matches("MissingFamilyForTest", fixed: false).isEmpty)
  let ws = Workspace()
  ws.prefs = ["terminal.typography.style": "Bold"]
  ws.font = "Helvetica"
  let other = Workspace()
  other.prefs = ws.prefs
  other.font = ws.font
  ws.perform("client.setting.terminal.typography.font", ["value": "Helvetica"])
  #expect(ws.typeface.style == "Bold")
  ws.perform("client.setting.terminal.typography.font", ["value": "Menlo"])
  other.copyAppearance(from: ws)
  #expect(ws.typeface.face.fontName == "Menlo-Bold")
  #expect(other.typeface.face.fontName == ws.typeface.face.fontName)
  ws.perform(TerminalFontAction.style.rawValue, ["value": " Bold Italic "])
  ws.perform(TerminalFontAction.family.rawValue, ["value": " mOnAco "])
  #expect(ws.font == "Monaco" && ws.typeface.style == "Regular")
  #expect(ws.option(TerminalFontAction.styleSetting.id) == "Bold Italic")
  ws.perform(TerminalFontAction.style.rawValue, ["value": "Bold"])
  ws.perform(TerminalFontAction.family.rawValue, ["value": "menlo"])
  #expect(ws.typeface.face.fontName == "Menlo-BoldItalic")
  #expect(Workspace().typeface.face.fontName == ws.typeface.face.fontName)
  ws.perform(TerminalFontAction.style.rawValue, ["value": "regular"])
  #expect(ws.typeface.style == "Regular")
  #expect(Workspace().option(TerminalFontAction.styleSetting.id).isEmpty)
}

@Test @MainActor func installedTerminalFontsAndQueuedActions() throws {
  _ = NSApplication.shared
  let restore = saveTypographyDefaults()
  defer { restore() }
  let ws = Workspace()
  ws.prefs = [:]
  ws.font = "Menlo"
  let fallback = TerminalFontAction.fallbackSetting
  let style = TerminalFontAction.styleSetting
  let family = TerminalFontAction.family.rawValue
  ws.perform(fallback.action, ["value": " Monaco, , MENLO, monaco, "])
  #expect(ws.option(fallback.id) == "Monaco, Menlo")
  #expect(ws.controller.renderedConfig.contains("font-family = Monaco"))
  ws.performQueuedActions([
    ["action": style.action, "args": ["value": "bold"]],
    ["action": fallback.action, "args": ["value": "Menlo, NonexistentTestFont"]],
    ["action": family, "args": ["value": "Helvetica"]],
  ])
  #expect(ws.option(style.id) == "Bold")
  #expect(ws.font == "Menlo" && ws.option(fallback.id) == "Monaco, Menlo")
  #expect(ws.notice.contains("NonexistentTestFont"))
  ws.perform(family, ["value": "Menlo-Bold"])
  ws.perform(style.action, ["value": "Missing Style"])
  #expect(Workspace().font == "Menlo" && ws.typeface.face.fontName == "Menlo-Bold")
  ws.perform(fallback.action, ["value": " , "])
  ws.perform(style.action, ["value": ""])
  #expect(Workspace().option(fallback.id).isEmpty)
  #expect(!ws.controller.renderedConfig.contains("font-family = Monaco"))
  #expect(ws.typeface.face.fontName == "Menlo-Regular")
}

@Test @MainActor func mixedTerminalFaces() throws {
  _ = NSApplication.shared
  let restore = saveTypographyDefaults()
  defer { restore() }
  let ws = Workspace()
  ws.prefs = [
    "terminal.advanced_fonts.bold_face": "Regular",
    "terminal.advanced_fonts.italic_face": "Bold Italic",
    "terminal.advanced_fonts.bold_italic_face": "Italic",
  ]
  ws.font = "Menlo"
  #expect(!ws.typeface.missingStyles)
  for (mode, bold, italic, both, expected) in [
    ("both", "Regular", "Bold Italic", "Italic", "Menlo-Italic"),
    ("bold_only", "Regular", "false", "Regular", "Menlo-Regular"),
    ("italic_only", "false", "Bold Italic", "Bold Italic", "Menlo-BoldItalic"),
    ("neither", "false", "false", "false", nil),
  ] {
    ws.perform("client.setting.terminal.advanced_fonts.bold_italic", ["value": mode])
    #expect(ws.controller.lastConfigurationIssue == nil)
    let config = ws.controller.renderedConfig.split(separator: "\n")
    for (suffix, face) in [("bold", bold), ("italic", italic), ("bold-italic", both)] {
      let key = "font-style-" + suffix + " = "
      let entries = config.filter { $0.hasPrefix(key) }.map(String.init)
      #expect(entries == [key + face], "Wrong \(suffix) in \(mode)")
    }
    let colors = TerminalSnapshotStyle(ws)
    #expect(colors.styles.customName(bold: true, italic: true) == expected)
    var buffer = CopyBuffer("xyz", columns: 20)
    buffer.remember(try #require(buffer.sample.decode("\u{1b}[1;3mxyz\u{1b}[0m")))
    let row = CopyOverlay(ws: ws, buffer: buffer).row(0, colors)
    // Copy mode adds a separate trailing cursor cell after the actual text.
    let end = row.characters.index(row.startIndex, offsetBy: 3)
    let span = row[row.startIndex..<end]
    let font = expected.map { Font.custom($0, fixedSize: colors.pointSize) }
    #expect(span.font == font)
    #expect(span[CopyFontName.self] == expected)
    #expect(row[end..<row.endIndex][CopyFontName.self] == nil)
    #expect(row[end..<row.endIndex].font == nil)
    #expect(span.inlinePresentationIntent == nil)
  }
  ws.font = "Monaco"
  #expect(ws.typeface.missingStyles)
  ws.perform("client.setting.terminal.advanced_fonts.bold_italic", ["value": "both"])
  #expect(!ws.controller.renderedConfig.contains("font-style-italic = Bold Italic"))
}
