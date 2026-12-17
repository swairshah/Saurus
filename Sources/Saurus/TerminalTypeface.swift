import AppKit
import CoreText

// Validate on the Mac that will render the text. A remote terminal host
// can have an entirely different set of installed families and faces.
enum TerminalFontAction: String {
  case family = "client.setting.terminal.typography.font"
  case style = "client.setting.terminal.typography.style"
  case fallbacks = "client.setting.terminal.advanced_fonts.fallback_fonts"

  static let styleSetting = Preference("terminal.typography.style", "Terminal font style", "")
  static let fallbackSetting = Preference(
    "terminal.advanced_fonts.fallback_fonts", "Fallback fonts (comma separated)", "")

  @MainActor func apply(_ raw: String, to ws: Workspace) -> String? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    switch self {
    case .family, .fallbacks:
      let installed = NSFontManager.shared.availableFontFamilies
      let requests = self == .family ? [value] : value.components(separatedBy: ",")
      var families = [String]()
      for part in requests {
        let requested = part.trimmingCharacters(in: .whitespacesAndNewlines)
        if self == .fallbacks && requested.isEmpty { continue }
        guard let name = installed.first(where: {
          $0.caseInsensitiveCompare(requested) == .orderedSame
        }) else {
          return "“\(requested)” isn’t an installed font family on this Mac."
        }
        if !families.contains(name) { families.append(name) }
      }
      if self == .fallbacks {
        // Commit only after every entry has been checked.
        ws.setPreference(Self.fallbackSetting, families.joined(separator: ", "))
      } else if let family = families.first, ws.font != family {
        // Keep the requested style. TerminalTypeface uses the default face
        // for families without that style until a compatible one is chosen.
        ws.font = family
        ws.commitAppearance()
      }
    case .style:
      let standard = TerminalTypeface(family: ws.font, style: "", size: ws.size, prefs: ws.prefs)
      guard let style = value.isEmpty ? standard.style : standard.styles.first(where: {
        $0.caseInsensitiveCompare(value) == .orderedSame
      }) else {
        return "“\(value)” isn’t a style of \(ws.font). Choose \(standard.styles.joined(separator: ", "))."
      }
      ws.setPreference(Self.styleSetting, style == standard.style ? "" : style)
    }
    return nil
  }
}

/// Resolve the same installed face for the settings samples and Ghostty's wght axis.
/// A named instance can start at a different weight from the font file's default.
struct TerminalTypeface {
  private static let weightID = NSNumber(value: 0x7767_6874)  // OpenType "wght"
  let face: NSFont
  let style: String
  let styles: [String]
  let names: [String: String]
  let missingStyles: Bool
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
    names = Dictionary(choices.map { ($0.style, $0.name) }, uniquingKeysWith: { first, _ in first })
    let traits = Set(
      members.compactMap { row -> UInt? in
        guard row.count > 3, let flags = row[3] as? NSNumber else { return nil }
        return flags.uintValue & NSFontTraitMask([.boldFontMask, .italicFontMask]).rawValue
      })
    missingStyles = traits.count < 4
    let regular = NSFont(name: family, size: size)
    let preferred = requested.nonempty ?? (family.hasPrefix("Iosevka") ? "Medium" : "Regular")
    let selected =
      choices.first { $0.style == preferred }
      ?? choices.first { $0.name == regular?.fontName }
      ?? choices.first { $0.style == "Regular" } ?? choices.first
    style = selected?.style ?? preferred
    var seen = Set<String>()
    styles = (choices.map(\.style) + [style]).filter { seen.insert($0).inserted }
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

/// Ghostty has three independent style slots. A combined SGR request still
/// needs the chosen single face when only one trait is enabled.
struct TerminalFontStyles {
  let bold, italic: Bool
  let boldFace, italicFace, combinedFace: String?
  private let names: [String: String]

  @MainActor init(_ ws: Workspace, typeface: TerminalTypeface) {
    let mode = ws.option("terminal.advanced_fonts.bold_italic")
    bold = mode == "both" || mode == "bold_only"
    italic = mode == "both" || mode == "italic_only"
    names = typeface.names
    func chosen(_ role: String) -> String? {
      guard let face = ws.option("terminal.advanced_fonts." + role + "_face").nonempty,
        typeface.names[face] != nil
      else { return nil }
      return face
    }
    boldFace = bold ? chosen("bold") : "false"
    italicFace = italic ? chosen("italic") : "false"
    switch (bold, italic) {
    case (true, true): combinedFace = chosen("bold_italic")
    case (true, false): combinedFace = boldFace ?? "Bold"
    case (false, true): combinedFace = italicFace ?? "Italic"
    case (false, false): combinedFace = "false"
    }
  }

  func customName(bold wantsBold: Bool, italic wantsItalic: Bool) -> String? {
    let face: String?
    switch (bold && wantsBold, italic && wantsItalic) {
    case (true, true): face = combinedFace
    case (true, false): face = boldFace
    case (false, true): face = italicFace
    case (false, false): face = nil
    }
    return face.flatMap { names[$0] }
  }
}
