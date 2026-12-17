import GhosttyTheme
import SwiftUI

extension Preferences {
  var themes: some View {
    scroll {
      card {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text("Appearance")
            Spacer()
            Picker("Appearance", selection: string(AppearanceMode.key)) {
              ForEach(AppearanceMode.allCases, id: \.self) { mode in
                Text(mode.title).tag(mode.rawValue)
              }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 218)
          }
          Text("System switches between your light and dark themes with macOS.")
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 10)
      }
      ThemeSection(ws: ws, dark: ws.dark)
      ThemeSection(ws: ws, dark: !ws.dark)
      card("Import Theme") {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text("Import a Ghostty or iTerm theme file")
            Text("Themes are matched to an appearance based on their background color.")
              .font(.callout).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
          }
          Spacer()
          Button("Import") { ws.importTheme() }
        }.padding(.vertical, 10)
      }
      card("Ghostty") {
        ForEach([false, true], id: \.self) { mode in
          if mode { Divider() }
          let name = mode ? ws.nightTheme : ws.dayTheme
          HStack {
            Text(mode ? "Dark Mode" : "Light Mode")
            Spacer()
            Menu(
              TerminalSchemes.byName[name] == nil && ws.customThemes[name] == nil
                ? name : "Choose Theme…"
            ) {
              ForEach(GhosttyThemeCatalog.search("").filter { $0.isDark == mode }) { item in
                Button(item.name) { ws.chooseTheme(dark: mode, requested: item.name) }
              }
            }.fixedSize()
          }.frame(height: 38)
        }
      }
    }
  }
}

private struct ThemeSection: View {
  @ObservedObject var ws: Workspace
  let dark: Bool
  @State private var editing: ThemeDraft?
  @State private var removing: String?
  private var selected: String { dark ? ws.nightTheme : ws.dayTheme }
  private var key: String { "themes." + (dark ? "dark" : "light") + ".extended_palette" }
  private var custom: [String] {
    ws.customThemes.values.filter { $0.isDark == dark }.map(\.name).sorted()
  }
  private var builtIn: [String] { TerminalSchemes.all.filter { $0.dark == dark }.map(\.name) }
  private func edit(_ name: String, copy: Bool) {
    let original =
      ws.customThemes[name] ?? TerminalSchemes.byName[name]?.definition(false) ?? ws.colors(name)
    editing = ThemeDraft(original, copy: copy)
  }
  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 4) {
        Text(dark ? "Dark Mode" : "Light Mode").fontWeight(.semibold)
        if ws.dark == dark { Text("— Active").foregroundStyle(.secondary) }
        Spacer()
        Button {
          edit(selected, copy: true)
        } label: {
          Label("New", systemImage: "plus.circle")
        }.buttonStyle(.plain).foregroundStyle(ws.themeAccent)
          .accessibilityLabel(dark ? "New Dark Theme" : "New Light Theme")
      }.padding(.horizontal, 10)
      VStack(alignment: .leading, spacing: 0) {
        if !custom.isEmpty {
          rail("Custom", custom)
          Divider().padding(.horizontal, 10)
        }
        rail("Built-in", builtIn)
        Divider().padding(.horizontal, 10)
        HStack {
          Text("Use extended theme palette")
          Spacer()
          Toggle(
            "Use extended theme palette",
            isOn: Binding(
              get: { ws.enabled(key) },
              set: { v in
                if let pref = preferences.first(where: { $0.id == key }) {
                  ws.setPreference(pref, String(v))
                }
              })
          ).labelsHidden().controlSize(.small)
            .help("Disable this option to use a standard set of extended colors.")
        }.padding(.horizontal, 10).frame(height: 38)
      }.background(ws.ink.opacity(0.046), in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
    .sheet(item: $editing) { value in ThemeEditor(ws: ws, draft: value) }
    .alert(
      "Remove \(removing ?? "theme")?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) { if let removing { ws.removeTheme(removing) } }
    }
  }
  private func rail(_ label: String, _ names: [String]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .padding(.leading, 15).padding(.top, 11)
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: 10) {
            ForEach(names, id: \.self) { name in
              let selected = selected == name
              Button {
                ws.chooseTheme(dark: dark, requested: name)
              } label: {
                VStack(spacing: 7) {
                  ThemeChip(item: ws.colors(name), wide: ws.wideGamut, selected: selected)
                  Text(name).lineLimit(1).font(
                    .system(size: 11.5, weight: selected ? .semibold : .medium)
                  )
                  .foregroundStyle(ws.ink.opacity(selected ? 1 : 0.77))
                }.frame(width: 110).contentShape(Rectangle())
              }.id(name).buttonStyle(.plain)
                .accessibilityLabel(name + " theme").accessibilityAddTraits(
                  selected ? .isSelected : []
                )
                .contextMenu {
                  if ws.customThemes[name] != nil {
                    Button("Edit Theme…") { edit(name, copy: false) }
                    Button("Remove Theme…", role: .destructive) { removing = name }
                  }
                  Button("Duplicate Theme") { edit(name, copy: true) }
                }
            }
          }.padding(.horizontal, 15).padding(.vertical, 11)
        }.scrollIndicators(.hidden)
          .task(id: selected) {
            guard names.contains(selected) else { return }
            await Task.yield()
            if !Task.isCancelled { proxy.scrollTo(selected, anchor: .center) }
          }
      }
    }
  }
}

struct ThemeChip: View {
  let item: GhosttyThemeDefinition
  let wide: Bool
  let selected: Bool
  private func color(_ code: String?) -> Color {
    Color(terminalHex: code ?? item.foreground, wide: wide)
  }
  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 7) {
        Text("Aa").font(.system(size: 19, weight: .medium))
        Spacer(minLength: 0)
        Text("~/").font(.system(size: 15, weight: .semibold, design: .monospaced))
          .frame(width: 24, height: 22).foregroundStyle(color(item.selectionForeground))
          .background(
            color(item.selectionBackground ?? item.palette[8]),
            in: RoundedRectangle(cornerRadius: 4))
        Text("_").font(.system(size: 14, weight: .bold, design: .monospaced))
          .frame(width: 12, height: 22).foregroundStyle(color(item.cursorText ?? item.background))
          .background(color(item.cursorColor), in: RoundedRectangle(cornerRadius: 4))
      }.padding(.horizontal, 12).foregroundStyle(color(item.foreground))
      HStack(spacing: -2) {
        ForEach(0..<8, id: \.self) { i in
          Circle().fill(color(item.palette[i])).frame(width: 14, height: 14)
            .overlay(Circle().strokeBorder(.black.opacity(0.09), lineWidth: 0.6))
            .background(Circle().fill(color(item.background)).padding(-1.5)).zIndex(Double(8 - i))
        }
      }
    }.padding(.top, 4).frame(width: 110, height: 67)
      .background(color(item.background), in: RoundedRectangle(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.06)))
      .overlay {
        if selected {
          RoundedRectangle(cornerRadius: 17).strokeBorder(
            Color(
              terminalHex: TerminalSchemes.byName[item.name]?.accent ?? item.cursorColor
                ?? item.foreground), lineWidth: 2.5
          ).padding(-5)
        }
      }
  }
}
