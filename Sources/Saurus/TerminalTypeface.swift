import AppKit
import CoreText

/// Resolve the same installed face for the settings samples and Ghostty's wght axis.
/// A named instance can start at a different weight from the font file's default.
struct TerminalTypeface {
  private static let weightID = NSNumber(value: 0x7767_6874)  // OpenType "wght"
  let face: NSFont
  let style: String
  let styles: [String]
  let range: ClosedRange<Int>?
  let defaultWeight: Int
  let weightOverride: Int?
  var weight: Int { weightOverride ?? defaultWeight }
  var weightPreference: Preference {
    Preference(Self.weightKey(face), "Font weight", String(defaultWeight), [], range)
  }
  private static func weightKey(_ font: NSFont) -> String {
    "terminal.typography.weight." + font.fontName
  }

  @MainActor init(family: String, style requested: String, size: CGFloat, prefs: [String: String]) {
    let members = NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []
    let choices = members.compactMap { row -> (name: String, style: String, weight: Int)? in
      guard row.count > 2, let name = row[0] as? String, let style = row[1] as? String,
        let weight = row[2] as? NSNumber
      else { return nil }
      return (name, style, weight.intValue)
    }
    let regular = NSFont(name: family, size: size)
    let preferred = requested.nonempty ?? (family.hasPrefix("Iosevka") ? "Medium" : "Regular")
    let selected =
      choices.first { $0.style == preferred }
      ?? choices.first { $0.name == regular?.fontName }
      ?? choices.first { $0.style == "Regular" } ?? choices.first
    style = selected?.style ?? preferred
    styles = Array(Set(choices.map(\.style) + [style])).sorted()
    let base =
      selected.flatMap { NSFont(name: $0.name, size: size) } ?? regular
      ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    if let axes = CTFontCopyVariationAxes(base) as? [[CFString: Any]],
      let axis = axes.first(where: {
        $0[kCTFontVariationAxisIdentifierKey] as? NSNumber == Self.weightID
      }),
      let minValue = axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber,
      let maxValue = axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber,
      let initial = axis[kCTFontVariationAxisDefaultValueKey] as? NSNumber,
      minValue.intValue < maxValue.intValue
    {
      let bounds = minValue.intValue...maxValue.intValue
      let current = (CTFontCopyVariation(base) as? [NSNumber: NSNumber])?[Self.weightID]
      let original = (current ?? initial).intValue
      defaultWeight = original
      range = bounds
      let stored = prefs[Self.weightKey(base)].flatMap(Int.init)
      weightOverride = stored.flatMap { bounds.contains($0) && $0 != original ? $0 : nil }
    } else {
      defaultWeight =
        [
          2: 100, 3: 200, 4: 300, 5: 400, 6: 500, 7: 500, 8: 600, 9: 700,
          10: 800, 11: 900,
        ][selected?.weight ?? 5] ?? 400
      range = nil
      weightOverride = nil
    }
    face = base
  }

  func preview(size: CGFloat) -> NSFont {
    var descriptor = face.fontDescriptor
    if let weightOverride {
      var variations = CTFontCopyVariation(face) as? [NSNumber: NSNumber] ?? [:]
      variations[Self.weightID] = NSNumber(value: weightOverride)
      descriptor = descriptor.addingAttributes([.variation: variations])
    } else if size == face.pointSize {
      return face
    }
    return NSFont(descriptor: descriptor, size: size) ?? face
  }
}
