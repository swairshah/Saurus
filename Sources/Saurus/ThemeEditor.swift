import GhosttyTheme
import SwiftUI

struct ThemeDraft: Identifiable {
  let id = UUID()
  static let roles = [
    "background", "foreground", "cursor-color", "cursor-text", "selection-background",
    "selection-foreground",
  ]
  let original: String?
  var name: String
  var values: [String]
  var palette: [Int: String]

  init(_ item: GhosttyThemeDefinition, copy: Bool) {
    original = copy ? nil : item.name
    name = copy ? item.name + " Copy" : item.name
    values = [
      item.background, item.foreground, item.cursorColor ?? item.foreground,
      item.cursorText ?? item.background,
      item.selectionBackground ?? item.palette[8] ?? item.foreground,
      item.selectionForeground ?? item.foreground,
    ]
    palette = item.palette
  }
  var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  var data: Data {
    var lines = zip(Self.roles, values).map { "\($0) = #\($1)" }
    for key in palette.keys.sorted() { lines.append("palette = \(key)=#\(palette[key]!)") }
    return Data(lines.joined(separator: "\n").utf8)
  }
  var item: GhosttyThemeDefinition? { try? ThemeFile.parse(data, name: title) }
}

private struct ThemeEditorColor: View {
  let label: String
  @Binding var value: String
  var body: some View {
    ColorPicker(
      label,
      selection: Binding(
        get: { Color(terminalHex: value) },
        set: { color in
          if let rgb = NSColor(color).usingColorSpace(.sRGB) {
            value = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
              String(format: "%02X", Int(($0 * 255).rounded()).clampedToByte)
            }.joined()
          }
        }), supportsOpacity: false)
  }
}

extension Int {
  fileprivate var clampedToByte: Int { Swift.min(255, Swift.max(0, self)) }
}

struct ThemeEditor: View {
  @ObservedObject var ws: Workspace
  @State var draft: ThemeDraft
  @Environment(\.dismiss) private var dismiss
  private var conflict: Bool {
    draft.title != draft.original && ws.themeNames.contains(draft.title)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 17) {
      Text(draft.original == nil ? "New Theme" : "Edit Theme").font(.title2.bold())
      HStack(spacing: 15) {
        if let item = draft.item { ThemeChip(item: item, wide: false, selected: false) }
        VStack(alignment: .leading) {
          TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder)
          if conflict {
            Text("Choose a different name.").foregroundStyle(.red)
          } else {
            Text(draft.item?.isDark == true ? "Dark Mode" : "Light Mode").foregroundStyle(
              .secondary)
          }
        }
      }
      Divider()
      Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
        ForEach(0..<3, id: \.self) { row in
          GridRow {
            ForEach(0..<2, id: \.self) { col in
              let i = row * 2 + col
              ThemeEditorColor(
                label: ThemeDraft.roles[i].replacingOccurrences(of: "-", with: " ").capitalized,
                value: $draft.values[i])
            }
          }
        }
      }
      Text("Terminal palette").font(.headline)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8)) {
        ForEach(0..<16, id: \.self) { i in
          ThemeEditorColor(
            label: "Color \(i)",
            value: Binding(
              get: { draft.palette[i] ?? draft.values[1] }, set: { draft.palette[i] = $0 })
          ).labelsHidden()
        }
      }
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") {
          if let item = draft.item {
            ws.saveTheme(item, data: draft.data, dark: item.isDark, replacing: draft.original)
            dismiss()
          }
        }.disabled(conflict || draft.item == nil).keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 440).background(ws.settingsBackground).foregroundStyle(ws.ink).tint(
      ws.themeAccent)
  }
}
