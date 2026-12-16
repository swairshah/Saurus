import AppKit
import CoreText
import Testing

@testable import Saurus

@Test @MainActor func variableTerminalWeight() throws {
  _ = NSApplication.shared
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
