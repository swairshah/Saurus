import AppKit
import SwiftUI

enum TerminalTypography {
  static let defaultSize = 12.0
  static let sizes = 8.0...64.0
  static let sizeStep = 0.5
  static let heightKey = "terminal.typography.line_height"
  static let heights = -25...100

  static func size(_ points: Double) -> Double {
    min(sizes.upperBound, max(sizes.lowerBound, points))
  }

  static func height(_ raw: String) -> String {
    guard let number = Double(raw), number.isFinite else { return "0" }
    let n = min(Double(heights.upperBound), max(Double(heights.lowerBound), number))
    return n.rounded() == n ? String(Int(n)) : String(n)
  }
}

// Settings supplies the default. View > Increase/Decrease Font Size changes
// only the focused pane, in whole points, even for a fractional default.
struct PaneFontZoom: Equatable {
  enum Command: String {
    case increase = "client.font.increase"
    case decrease = "client.font.decrease"
    case reset = "client.font.reset"
  }

  let base: Double
  let adjusted: Double?
  var points: Double { adjusted ?? base }

  func target(_ command: Command) -> Double? {
    let bounds = TerminalTypography.sizes
    switch command {
    case .increase: return points < bounds.upperBound ? min(bounds.upperBound, points + 1) : nil
    case .decrease: return points > bounds.lowerBound ? max(bounds.lowerBound, points - 1) : nil
    case .reset: return adjusted == nil ? nil : base
    }
  }
}

extension Workspace {
  var paneFontZoom: PaneFontZoom? {
    guard host.connected, let block, !block.plugin, !block.onboarding,
      !host.closingBlocks.contains(block.id), host.surfaces[block.id] != nil else { return nil }
    return PaneFontZoom(base: size, adjusted: host.fontOverrides[block.id])
  }

  func performFontZoom(_ name: String, requireKeyWindow: Bool = false) -> Bool? {
    guard let command = PaneFontZoom.Command(rawValue: name) else { return nil }
    guard !requireKeyWindow || window?.isKeyWindow == true,
      let id = block?.id, let zoom = paneFontZoom, let target = zoom.target(command),
      let state = host.surfaces[id]?.state else { return false }
    // Stepping back to the default must also release Ghostty's manual
    // adjustment, so the next Settings change applies to this pane again.
    let reset = target == zoom.base
    let action = reset ? "reset_font_size" : "set_font_size:\(target)"
    guard state.performBindingAction(action) else { return false }
    // Ghostty publishes fontSize asynchronously. Keep repeats in the same
    // event turn cumulative and remember the override across view eviction.
    objectWillChange.send()
    host.fontOverrides[id] = reset ? nil : target
    return true
  }

  static let preferredTerminalFont = "Menlo"
  var typeface: TerminalTypeface {
    TerminalTypeface(family: font, style: option("terminal.typography.style"), size: size, prefs: prefs)
  }
  func setFontWeight(_ value: Int) {
    let face = typeface
    guard let bounds = face.range else { return }
    setPreference(face.weightPreference, String(max(bounds.lowerBound, min(bounds.upperBound, value))))
  }
  var textContrast: Double {
    max(enabled("terminal.colors.palette") ? 3 : 1, metric("terminal.colors.contrast"))
  }
  var characterSpacing: String {
    option("terminal.advanced_fonts.character_spacing")
      + (option("terminal.advanced_fonts.character_spacing_unit") == "%" ? "%" : "")
  }
  var previewCharacterSpacing: Double {
    let value = metric("terminal.advanced_fonts.character_spacing")
    if option("terminal.advanced_fonts.character_spacing_unit") == "%" {
      let face = typeface.preview(size: size)
      return value * ("0" as NSString).size(withAttributes: [.font: face]).width / 100
    }
    return value / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
  }
}

extension Preferences {
  var advancedFontSettings: some View {
    let path = "terminal.advanced_fonts."
    let names = string(path + "fallback_fonts")
    let families = names.wrappedValue.components(separatedBy: ",").map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    let typeface = ws.typeface
    let faces = typeface.styles
    let render = ws.option(path + "bold_italic")
    return scroll {
      card {
        row(path + "character_spacing")
        Divider()
        row(path + "character_spacing_unit")
        Divider()
        row(path + "ligatures")
        Divider()
        row(path + "bold_italic")
        ForEach(["bold", "italic", "bold_italic"], id: \.self) { role in
          let saved = string(path + role + "_face")
          let face = Binding<String>(
            get: { faces.contains(saved.wrappedValue) ? saved.wrappedValue : "" },
            set: { saved.wrappedValue = $0 })
          Divider()
          HStack {
            Text(settingTitle(role) + " face")
            Spacer()
            Picker(settingTitle(role) + " face", selection: face) {
              Text("Automatic").tag("")
              ForEach(faces, id: \.self) { Text($0).tag($0) }
            }.labelsHidden().fixedSize()
              .disabled(render != "both" && render != role + "_only")
          }.frame(height: 38)
        }
        if typeface.missingStyles {
          Divider()
          row(path + "synthesize", title: "Force bold and italic styles")
        }
      }
      card { row(path + "smoothing") }
      card {
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text("Fallback fonts")
            Text("Used in order for characters the terminal font doesn’t have.").font(.callout)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Menu("Add…") {
            ForEach(
              NSFontManager.shared.availableFontFamilies.sorted().filter {
                !families.contains($0) && $0 != ws.font
              }, id: \.self
            ) { name in
              Button(name) { names.wrappedValue = (families + [name]).joined(separator: ", ") }
            }
          }.fixedSize()
        }.padding(.vertical, 10)
        ForEach(families.indices, id: \.self) { i in
          Divider()
          HStack {
            Text(families[i]).font(.custom(families[i], size: 13))
            Spacer()
            Button {
              var v = families
              v.swapAt(i, i - 1)
              names.wrappedValue = v.joined(separator: ", ")
            } label: {
              Image(systemName: "chevron.up")
            }.disabled(i == 0).accessibilityLabel("Move up")
            Button {
              var v = families
              v.swapAt(i, i + 1)
              names.wrappedValue = v.joined(separator: ", ")
            } label: {
              Image(systemName: "chevron.down")
            }.disabled(i + 1 == families.count).accessibilityLabel("Move down")
            Button {
              var v = families
              v.remove(at: i)
              names.wrappedValue = v.joined(separator: ", ")
            } label: {
              Image(systemName: "minus.circle")
            }.accessibilityLabel("Remove")
          }.buttonStyle(.plain).frame(height: 36)
        }
      }
    }
  }
}

struct TerminalFontList {
  let families: [String]
  let monospaced: Set<String>

  @MainActor init() {
    let manager = NSFontManager.shared
    families = manager.availableFontFamilies.sorted()
    let fixed = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
    monospaced = Set(fixed.compactMap { NSFont(name: $0, size: 14)?.familyName })
  }

  func matches(_ query: String, fixed: Bool) -> [String] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return families.filter {
      (!fixed || monospaced.contains($0)) && (term.isEmpty || $0.localizedCaseInsensitiveContains(term))
    }
  }
}

struct TerminalFontPicker: View {
  let selected: String
  let choose: (String) -> Void
  @State private var fonts: TerminalFontList?
  @State private var fixed = true
  @State private var filter = ""

  var body: some View {
    VStack(spacing: 10) {
      Picker("Font families", selection: $fixed) {
        Text("Monospaced").tag(true)
        Text("All Fonts").tag(false)
      }.pickerStyle(.segmented).labelsHidden()
      TextField("Filter Fonts", text: $filter)
      let matches = fonts?.matches(filter, fixed: fixed) ?? []
      List(matches, id: \.self) { family in
        Button {
          choose(family)
        } label: {
          HStack {
            Text(family).font(.custom(family, size: 14))
            Spacer()
            if family == selected { Image(systemName: "checkmark") }
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }.overlay {
        if fonts != nil && matches.isEmpty { Text("No matching fonts").foregroundStyle(.secondary) }
      }
    }.padding(12).frame(width: 310, height: 360)
      .onAppear {
        let installed = TerminalFontList()
        fonts = installed
        fixed = installed.monospaced.contains(selected)
      }
  }
}
