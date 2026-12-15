import GhosttyTheme
import SwiftUI

extension Preferences {
  var terminalSettings: some View {
    scroll {
      VStack(spacing: 10) {
        card("Typography") { FontSettings(ws: ws) }
        card { link("Advanced font settings", "Advanced Fonts").frame(height: 38) }
      }
      card("Colors") {
        row("terminal.colors.display_p3")
        Divider()
        HStack {
          Text("Improve text contrast")
          Spacer()
          Toggle(
            "Improve text contrast",
            isOn: Binding(
              get: { ws.textContrast > 1 },
              set: { string("terminal.colors.contrast").wrappedValue = $0 ? "3" : "1" }
            )
          ).labelsHidden().controlSize(.small).disabled(ws.enabled("terminal.colors.palette"))
        }.frame(height: 38)
        if ws.textContrast > 1 && !ws.enabled("terminal.colors.palette") {
          row("terminal.colors.contrast")
        }
        Divider()
        row("terminal.colors.bold_bright")
        Divider()
        row("terminal.colors.palette")
      }
      card("Cursor") {
        CursorSample(ws: ws)
        HStack {
          Text("Cursor style")
          Spacer()
          Picker("Cursor style", selection: $ws.style) {
            Text("Block").tag("block")
            Text("Bar").tag("bar")
            Text("Underline").tag("underline")
          }.labelsHidden().pickerStyle(.segmented).frame(width: 242)
        }.frame(height: 40)
        Divider()
        row("terminal.cursor.blink")
        if ws.option("terminal.cursor.blink") == "custom" {
          Divider()
          row("terminal.cursor.interval")
        }
        Divider()
        row("terminal.cursor.thickness")
        Divider()
        row("terminal.cursor.corners")
        Divider()
        row("terminal.cursor.smooth")
        Divider()
        row("terminal.cursor.force")
        Divider()
        HStack {
          Text("Cursor shader")
          Spacer()
          let choice = Binding<String>(
            get: {
              ws.enabled("terminal.cursor.shaders") ? ws.option("terminal.cursor.shader") : "off"
            },
            set: { name in
              if name == "off" {
                string("terminal.cursor.shaders").wrappedValue = "false"
              } else {
                string("terminal.cursor.shader").wrappedValue = name
              }
            })
          Picker("Cursor shader", selection: choice) {
            Text("Off").tag("off")
            ForEach(
              preferences.first { $0.id == "terminal.cursor.shader" }?.options ?? [], id: \.self
            ) { key in Text(settingTitle(key)).tag(key) }
          }.labelsHidden().fixedSize()
        }.frame(height: 38)
      }
      card("Keyboard") { rows("terminal.keyboard") }
      card("Scrolling") { rows("terminal.scrolling") }
      card("Resizing") { rows("terminal.resizing") }
      card("Selection") {
        SelectionSample(ws: ws)
        rows("terminal.selection")
      }
      card("Permissions") {
        row(ClipboardReadAccess.preference.id)
        Divider()
        row("terminal.links.custom_schemes")
      }
      card("Integrated Path Browser") { rows("terminal.path_browser") }
      card("Titles") { rows("terminal.titles") }
      card("New Sessions") { rows("terminal.new_sessions") }
      card("Shell") { rows("terminal.shell") }
    }
  }
}

private struct SelectionSample: View {
  @ObservedObject var ws: Workspace
  private func color(_ hex: String?, fallback: Color) -> Color {
    guard let hex,
      let n = Int(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16)
    else { return fallback }
    return Color(
      ws.enabled("terminal.colors.display_p3") ? .displayP3 : .sRGB,
      red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255,
      blue: Double(n & 255) / 255)
  }
  var body: some View {
    let theme = ws.definition(dark: ws.dark)
    let fg = color(theme.foreground, fallback: ws.ink)
    let bg = color(theme.background, fallback: ws.background)
    func role(_ key: String, themeColor: String?, fallback: Color) -> Color {
      switch ws.option("terminal.selection." + key) {
      case "cell_foreground": return fg
      case "cell_background": return bg
      default: return color(themeColor, fallback: fallback)
      }
    }
    let text = role("foreground", themeColor: theme.selectionForeground, fallback: fg)
    let fill = role("background", themeColor: theme.selectionBackground, fallback: .accentColor)
    return HStack(spacing: 0) {
      Text("$ git log ")
      Text("--oneline").foregroundStyle(text)
        .padding(.vertical, 2).background(
          fill,
          in: RoundedRectangle(
            cornerRadius: ws.enabled("terminal.selection.corners") ? 4 : 0))
      Text(" -5")
    }.font(.custom(ws.font, size: min(ws.size, 18))).lineLimit(1)
      .foregroundStyle(fg).padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .background(bg, in: RoundedRectangle(cornerRadius: 9))
      .accessibilityElement(children: .ignore).accessibilityLabel("Selection preview")
  }
}

private struct FontSettings: View {
  @ObservedObject var ws: Workspace
  @State private var showing = false
  @State private var filter = ""
  private var style: Binding<String> {
    Binding(
      get: {
        ws.option("terminal.typography.style").nonempty
          ?? (ws.font.hasPrefix("Iosevka") ? "Medium" : "Regular")
      },
      set: { p in ws.perform("client.setting.terminal.typography.style", ["value": p]) })
  }
  private var height: Binding<Int> {
    Binding(
      get: { Int(ws.metric("terminal.typography.line_height")) },
      set: { n in ws.perform("client.setting.terminal.typography.line_height", ["value": n]) })
  }
  private var members: [(name: String, style: String, weight: Int)] {
    (NSFontManager.shared.availableMembers(ofFontFamily: ws.font) ?? []).compactMap { row in
      guard row.count > 2, let post = row[0] as? String, let face = row[1] as? String,
        let weight = row[2] as? NSNumber
      else { return nil }
      return (post, face, weight.intValue)
    }
  }
  private var face: String {
    members.first { $0.style == style.wrappedValue }?.name ?? members.first?.name ?? ws.font
  }
  private var preview: some View {
    let theme = ws.definition(dark: ws.dark)
    func color(_ index: Int) -> Color {
      let code = theme.palette[index] ?? theme.foreground
      return Color(terminalHex: code, wide: ws.wideGamut)
    }
    let spacing = ws.size * Double(height.wrappedValue) / 100
    return GeometryReader { g in
      VStack(alignment: .leading, spacing: spacing) {
        HStack(spacing: 0) {
          Text("~/saurus ").foregroundStyle(color(4))
          Text("⑂ main ").foregroundStyle(color(5))
          Text("$ swift build && test")
        }
        HStack(spacing: 0) {
          Text("main.swift:4: ")
          Text("warning: ").foregroundStyle(color(3))
          Text("unused result")
        }
        HStack(spacing: 0) {
          Text("Build complete! ").bold().foregroundStyle(color(2))
          Text("(1.24 sec)").italic().opacity(0.6)
        }
      }.font(.custom(face, size: ws.size)).tracking(
        ws.previewCharacterSpacing
      )
      .lineLimit(1).fixedSize(horizontal: true, vertical: true).padding(10)
      .frame(width: g.size.width, height: g.size.height, alignment: .leading)
    }.frame(height: min(140, max(98, ws.size * 3.6 + spacing * 2 + 18)))
      .foregroundStyle(Color(terminalHex: theme.foreground, wide: ws.wideGamut)).background(
        ws.background
      )
      .clipShape(RoundedRectangle(cornerRadius: 9))
      .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.10)))
      .padding(.horizontal, -4).padding(.bottom, 7).accessibilityElement(children: .ignore)
      .accessibilityLabel("Terminal font preview")
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Terminal font")
        Spacer()
        Text(ws.font).font(.custom(face, size: 13)).lineLimit(1)
        Button("Choose…") { showing = true }
          .popover(isPresented: $showing) {
            VStack {
              TextField("Filter Fonts", text: $filter).textFieldStyle(.roundedBorder)
              List(
                NSFontManager.shared.availableFontFamilies.sorted().filter {
                  filter.isEmpty || $0.localizedCaseInsensitiveContains(filter)
                }, id: \.self
              ) { family in
                Button {
                  ws.font = family
                  style.wrappedValue = family.hasPrefix("Iosevka") ? "Medium" : ""
                  filter = ""
                  showing = false
                } label: {
                  HStack {
                    Text(family).font(.custom(family, size: 14))
                    Spacer()
                    if family == ws.font { Image(systemName: "checkmark") }
                  }.contentShape(Rectangle())
                }.buttonStyle(.plain)
              }
            }.padding(12).frame(width: 310, height: 330)
          }
      }.frame(height: 38)
      Divider()
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 7) {
          Text("Font style").foregroundStyle(.secondary)
          Picker("Font style", selection: style) {
            let styles = Set(members.map { $0.style } + [style.wrappedValue])
            ForEach(styles.sorted(), id: \.self) { v in Text(v).tag(v) }
          }.labelsHidden()
        }.frame(maxWidth: .infinity)
        Divider().frame(height: 49)
        VStack(alignment: .leading, spacing: 7) {
          Text("Font size").foregroundStyle(.secondary)
          HStack(spacing: 4) {
            TextField(
              "Font size",
              value: Binding(get: { Int(ws.size) }, set: { ws.size = Double(min(72, max(7, $0))) }),
              format: .number
            )
            .textFieldStyle(.roundedBorder).frame(width: 52)
            Stepper("Font size", value: $ws.size, in: 7...72).labelsHidden()
            Text("pt").foregroundStyle(.secondary)
          }
        }
        Divider().frame(height: 49)
        VStack(alignment: .leading, spacing: 7) {
          Text("Weight").foregroundStyle(.secondary)
          let weight = members.first { $0.style == style.wrappedValue }?.weight ?? 5
          Text(
            String(
              [2: 100, 3: 200, 4: 300, 5: 400, 6: 500, 7: 500, 8: 600, 9: 700, 10: 800, 11: 900][
                weight] ?? 400)
          )
          .monospacedDigit().frame(width: 65, height: 22).background(
            .quaternary, in: RoundedRectangle(cornerRadius: 4))
        }
        Divider().frame(height: 49)
        VStack(alignment: .leading, spacing: 7) {
          Text("Line height").foregroundStyle(.secondary)
          HStack(spacing: 4) {
            TextField("Line height", value: height, format: .number).textFieldStyle(.roundedBorder)
              .frame(width: 53)
            Stepper("Line height", value: height, in: -20...60).labelsHidden()
            Text("%").foregroundStyle(.secondary)
          }
        }
      }.font(.system(size: 12.5)).frame(height: 66)
      preview
    }
  }
}

private struct CursorSample: View {
  @ObservedObject var ws: Workspace
  @State var index = 8
  var body: some View {
    let delay = CursorTiming.delay(
      ws.option("terminal.cursor.blink"), ws.metric("terminal.cursor.interval"))
    let theme = ws.definition(dark: ws.dark)
    let cursor = Color(terminalHex: theme.cursorColor ?? theme.foreground, wide: ws.wideGamut)
    let text = Color(terminalHex: theme.cursorText ?? theme.background, wide: ws.wideGamut)
    let foreground = Color(terminalHex: theme.foreground, wide: ws.wideGamut)
    let radius: CGFloat = ws.enabled("terminal.cursor.corners") ? 3 : 0
    let thickness =
      (1 + ws.metric("terminal.cursor.thickness")) / (ws.window?.backingScaleFactor ?? 2)
    TimelineView(.periodic(from: .now, by: delay > 0 ? delay : 1)) { tick in
      HStack(spacing: 0) {
        Text("$ ").foregroundStyle(
          Color(terminalHex: theme.palette[2] ?? theme.foreground, wide: ws.wideGamut))
        ForEach(Array("echo hello ".enumerated()), id: \.offset) { i, c in
          let on =
            index == i
            && (delay == 0 || Int(tick.date.timeIntervalSinceReferenceDate / delay) % 2 == 0)
          Text(String(c)).foregroundStyle(on && ws.style == "block" ? text : foreground)
            .background(
              on && ws.style == "block" ? cursor : .clear,
              in: RoundedRectangle(cornerRadius: radius)
            )
            .overlay(alignment: .leading) {
              if on && ws.style == "bar" {
                RoundedRectangle(cornerRadius: radius).fill(cursor).frame(width: thickness)
              }
            }
            .overlay(alignment: .bottom) {
              if on && ws.style == "underline" {
                RoundedRectangle(cornerRadius: radius).fill(cursor).frame(height: thickness)
              }
            }
            .contentShape(Rectangle()).onTapGesture {
              withAnimation(ws.enabled("terminal.cursor.smooth") ? .easeOut(duration: 0.09) : nil) {
                index = i
              }
            }
        }
        Spacer()
      }.font(.custom(ws.font, size: min(ws.size, 30))).padding(12)
        .background(ws.background, in: RoundedRectangle(cornerRadius: 8))
    }.padding(.top, 7).accessibilityElement(children: .ignore).accessibilityLabel("Cursor preview")
  }
}
