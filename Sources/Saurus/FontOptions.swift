import AppKit
import SwiftUI

extension Workspace {
  static let preferredTerminalFont: String = {
    let available = NSFontManager.shared.availableFontFamilies
    return ["IosevkaTerm Nerd Font Mono", "Iosevka Slab", "Menlo"].first(where: available.contains)
      ?? "Menlo"
  }()
  var previewFace: String {
    let style = option("terminal.typography.style").nonempty
      ?? (font.hasPrefix("Iosevka") ? "Medium" : "Regular")
    let members = NSFontManager.shared.availableMembers(ofFontFamily: font) ?? []
    return members.first { $0.count > 1 && $0[1] as? String == style }?.first as? String ?? font
  }
  var customCursor: Bool { enabled("terminal.cursor.smooth") || enabled("terminal.cursor.corners") }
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
      let face =
        NSFont(name: font, size: size)
        ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
      return value * ("0" as NSString).size(withAttributes: [.font: face]).width / 100
    }
    return value / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
  }
  func applyScheme(_ choice: String) {
    window?.appearance =
      choice == "auto" ? nil : NSAppearance(named: choice == "dark" ? .darkAqua : .aqua)
    let systemDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    dark = choice == "dark" || (choice == "auto" && systemDark)
    updateAppearance()
  }
}

extension Preferences {
  var advancedFontSettings: some View {
    let path = "terminal.advanced_fonts."
    let names = string(path + "fallback_fonts")
    let families = names.wrappedValue.components(separatedBy: ",").map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    let faces = (NSFontManager.shared.availableMembers(ofFontFamily: ws.font) ?? []).compactMap {
      $0.count > 1 ? $0[1] as? String : nil
    }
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
          let face = string(path + role + "_face")
          Divider()
          HStack {
            Text(settingTitle(role) + " face")
            Spacer()
            Picker(settingTitle(role) + " face", selection: face) {
              Text("Automatic").tag("")
              ForEach(faces, id: \.self) { Text($0).tag($0) }
              if !face.wrappedValue.isEmpty && !faces.contains(face.wrappedValue) {
                Text(face.wrappedValue).tag(face.wrappedValue)
              }
            }.labelsHidden().fixedSize()
              .disabled(render != "both" && render != role + "_only")
          }.frame(height: 38)
        }
        Divider()
        row(path + "synthesize")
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
