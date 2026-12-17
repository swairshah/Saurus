import GhosttyTheme
import SwiftUI
import TerminalStream

extension Preferences {
  var terminalSettings: some View {
    scroll {
      VStack(spacing: 10) {
        card("Typography") { FontSettings(ws: ws) }
        card { link("Advanced font settings", "Advanced Fonts").frame(height: 38) }
      }
      terminalColors
      cursorOptions
      terminalInput
      terminalSessions
    }
  }

  private func footnote(_ text: String) -> some View {
    Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
      .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func group<Content: View>(
    _ name: String, shortcut: String = "", note: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      card(name, shortcut: shortcut, content: content)
      footnote(note).padding(.horizontal, 10)
    }
  }

  private var terminalColors: some View {
    let forced = ws.enabled("terminal.colors.palette")
    let ratio = string("terminal.colors.contrast")
    return card("Colors") {
      row("terminal.colors.display_p3")
      Divider()
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text("Improve text contrast")
          footnote("Adjust faint text so it’s easier to read against the background.")
        }.padding(.vertical, 9)
        Spacer()
        Toggle(
          "Improve text contrast",
          isOn: Binding(
            get: { ws.textContrast > 1 },
            set: { ratio.wrappedValue = $0 ? "3" : "1" }
          )
        ).labelsHidden().controlSize(.small).disabled(forced)
      }.contentShape(Rectangle())
        .contextMenu {
          Menu("Minimum contrast") {
            ForEach(1...21, id: \.self) { level in
              Button {
                ratio.wrappedValue = String(level)
              } label: {
                if Int(ws.textContrast) == level {
                  Label(String(level), systemImage: "checkmark")
                } else {
                  Text(String(level))
                }
              }.disabled(forced && level < 3)
            }
          }
        }
      Divider()
      row(
        "terminal.colors.palette",
        detail: "Use the nearest theme colors and improve text contrast.")
      Divider()
      row("terminal.colors.bold_bright")
    }
  }

  private var terminalInput: some View {
    Group {
      group(
        "Keyboard",
        note:
          "Automatic sends Alt on a U.S. keyboard and composes characters on other layouts. The keyboard layout on this Mac applies to remote terminals too."
      ) {
        row("terminal.keyboard.sequence_hints")
        Divider()
        row("terminal.keyboard.option")
      }
      card("Scrolling") {
        row(
          "terminal.scrolling.smooth",
          detail:
            "Follow precise trackpad movement. Find and programs that control scrolling still move by whole lines."
        )
      }
      card("Resizing") {
        row(
          "terminal.resizing.smooth",
          detail:
            "Reflow the terminal as you resize the window, without waiting for a reply from the server."
        )
      }
      card("Selection") {
        SelectionSample(ws: ws).padding(.top, 7)
        row("terminal.selection.copy_on_select")
        Divider()
        row("terminal.selection.play_animation_on_copy")
        Divider()
        row("terminal.selection.foreground", title: "Foreground")
        Divider()
        row("terminal.selection.background", title: "Background")
        Divider()
        row("terminal.selection.corners")
      }
      card("Permissions") {
        row(ClipboardReadAccess.preference.id)
        footnote(
          "Controls whether a program in the focused pane can read your clipboard. This includes programs on remote hosts."
        ).padding(.bottom, 10)
        Divider()
        row("terminal.links.custom_schemes")
        footnote(
          "Applies to links that launch another app. Web, email and file links open separately. Saurus checks files that could run code."
        ).padding(.bottom, 10)
      }
    }
  }

  private var terminalSessions: some View {
    let shortcut = pretty(ws.shortcuts.shortcuts["pane.insert_path"] ?? "")
    let startup = string("terminal.shell.command")
    return Group {
      group(
        "Integrated Path Browser", shortcut: shortcut,
        note: "Recent paths are shared across sessions on the same host."
      ) {
        row("terminal.path_browser.recent_paths")
      }
      group(
        "Titles",
        note:
          "Use the program and folder in place of titles set by the shell. Keep names you assign and titles set by other programs."
      ) {
        row("terminal.titles.prefer_generated")
      }
      group(
        "New Sessions",
        note:
          "New tabs and splits inherit the current pane’s folder. If the folder is unavailable, the terminal starts in your home folder on that host."
      ) {
        StartFolder(path: string("terminal.new_sessions.default_folder"))
      }
      group(
        "Shell",
        note:
          "Enter an executable and its arguments. Quote paths with spaces. This command runs on this Mac only. Remote hosts use their default shell."
      ) {
        HStack {
          Text("Startup command")
          Spacer(minLength: 12)
          TextField("Default login shell", text: startup)
            .textFieldStyle(.roundedBorder).frame(maxWidth: 270).accessibilityLabel(
              "Startup command")
        }.frame(minHeight: 38)
        if let issue = TerminalLaunch.issue(startup.wrappedValue) {
          Text(issue.rawValue).font(.callout).foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 9)
        }
      }
    }
  }

  private var cursorOptions: some View {
    card("Cursor") {
      CursorSample(ws: ws)
      HStack {
        Text("Cursor style")
        Spacer()
        CursorStyles(selection: $ws.style, thickness: ws.cursorThickness)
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
      row(
        "terminal.cursor.force",
        detail: "Ignore program requests to change cursor shape.")
      Divider()
      row(CursorShader.effect.id)
      if ws.enabled(CursorShader.enabled.id) {
        CursorSample(ws: ws, showTrail: true).padding(.bottom, 6)
      }
    }
  }
}

struct CursorControl: View {
  @ObservedObject var ws: Workspace
  let item: Preference

  static func supports(_ key: String) -> Bool {
    key == CursorStroke.key || key == CursorTiming.key || key == CursorShader.effect.id
  }

  var body: some View {
    switch item.id {
    case CursorStroke.key:
      let width = Binding<Double>(
        get: { ws.cursorThickness }, set: { ws.setPreference(item, String($0)) })
      let label = CursorStroke.text(ws.cursorThickness)
      HStack(spacing: 8) {
        Slider(value: width, in: CursorStroke.limits, step: CursorStroke.step)
          .frame(width: 160).accessibilityLabel(item.title)
          .accessibilityValue(label + (ws.cursorThickness == 1 ? " pixel" : " pixels"))
        Text(label + "px").monospacedDigit().foregroundStyle(.secondary)
          .frame(width: 46, alignment: .trailing)
      }
    case CursorTiming.key:
      let ms = Binding<Int>(
        get: { Int(ws.option(item.id)) ?? 500 },
        set: { ws.setPreference(item, String($0)) })
      HStack(spacing: 4) {
        TextField(item.title, value: ms, format: .number.grouping(.never))
          .textFieldStyle(.roundedBorder).frame(width: 54).multilineTextAlignment(.trailing)
        Stepper(item.title, value: ms, in: CursorTiming.limits, step: CursorTiming.step)
          .labelsHidden().accessibilityValue("\(ms.wrappedValue) milliseconds")
        Text("ms").foregroundStyle(.secondary)
      }
    default:
      SettingsMenu(item: item, value: $ws.cursorShaderSelection)
    }
  }
}

private struct StartFolder: View {
  @Binding var path: String
  @State private var editing = false
  @State private var draft = ""

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    let current = (path as NSString).expandingTildeInPath
    if current.hasPrefix("/") {
      panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true)
    }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    path = url.path.shortPath
  }

  var body: some View {
    HStack {
      Text("Default folder")
      Spacer(minLength: 16)
      Menu {
        Button("Choose Folder…", action: chooseFolder)
        Button("Enter Path…") {
          draft = path
          editing = true
        }
        Button("Use Home Folder") { path = "~" }
      } label: {
        Label(path.nonempty ?? "~", systemImage: "folder")
          .lineLimit(1).truncationMode(.middle)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden)
        .frame(
          width: min(
            265,
            37
              + (path as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 13.25)
              ]).width)
        )
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.primary.opacity(0.05), in: Capsule())
        .help(path.nonempty ?? "~")
        .popover(isPresented: $editing) {
          VStack(alignment: .leading, spacing: 12) {
            Text("Default folder").font(.headline)
            TextField("~/Projects", text: $draft).textFieldStyle(.roundedBorder)
            HStack {
              Spacer()
              Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
              Button("Save") {
                path = draft.nonempty ?? "~"
                editing = false
              }
              .keyboardShortcut(.defaultAction)
              .disabled(draft.rangeOfCharacter(from: .controlCharacters) != nil)
            }
          }.padding(14).frame(width: 320)
        }
    }.frame(minHeight: 38)
  }
}

struct TerminalSelectionColors {
  let foreground, background, text, fill, cursor, cursorText: Color
  let palette: [Int: String]
  let forcedPalette: TextPalette?
  let wide, bright: Bool
  let styles: TerminalFontStyles
  let pointSize: CGFloat
  let selectionText, selectionFill: String

  @MainActor init(_ ws: Workspace) {
    let item = ws.definition(dark: ws.dark)
    let wide = ws.wideGamut
    self.wide = wide
    palette = item.palette
    forcedPalette = ws.enabled("terminal.colors.palette") ? TextPalette(item.palette) : nil
    let brightness = ws.option("terminal.colors.bold_bright")
    bright = brightness == "always" || brightness == (ws.dark ? "dark_themes" : "light_themes")
    styles = TerminalFontStyles(ws, typeface: ws.typeface)
    pointSize = ws.surface?.fontSize.map { CGFloat($0) } ?? ws.size
    selectionText = ws.option("terminal.selection.foreground")
    selectionFill = ws.option("terminal.selection.background")
    let fg = Color(terminalHex: item.foreground, wide: wide)
    let bg = Color(terminalHex: item.background, wide: wide)
    func role(_ key: String, themeColor: String?, fallback: Color) -> Color {
      switch ws.option("terminal.selection." + key) {
      case "cell_foreground": return fg
      case "cell_background": return bg
      default: return themeColor.map { Color(terminalHex: $0, wide: wide) } ?? fallback
      }
    }
    foreground = fg
    background = bg
    text = role("foreground", themeColor: item.selectionForeground, fallback: fg)
    fill = role("background", themeColor: item.selectionBackground, fallback: .accentColor)
    cursor = item.cursorColor.map { Color(terminalHex: $0, wide: wide) } ?? fg
    cursorText = item.cursorText.map { Color(terminalHex: $0, wide: wide) } ?? bg
  }
}

private struct SelectionSample: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    let colors = TerminalSelectionColors(ws)
    return HStack(spacing: 0) {
      Text("$ git log ")
      Text("--oneline").foregroundStyle(colors.text)
        .padding(.vertical, 2).background(
          colors.fill,
          in: RoundedRectangle(
            cornerRadius: ws.enabled("terminal.selection.corners") ? 4 : 0))
      Text(" -5")
    }.font(Font(ws.typeface.preview(size: ws.size))).tracking(ws.previewCharacterSpacing).lineLimit(1)
      .foregroundStyle(colors.foreground).padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(colors.background, in: RoundedRectangle(cornerRadius: 9)).padding(.horizontal, -4)
      .accessibilityElement(children: .ignore).accessibilityLabel("Selection preview")
  }
}

struct LineHeightControl: View {
  @ObservedObject var ws: Workspace

  var body: some View {
    let height = Binding<Double>(
      get: { ws.metric(TerminalTypography.heightKey) },
      set: { n in ws.perform("client.setting.terminal.typography.line_height", ["value": n]) })
    let limits = TerminalTypography.heights
    HStack(spacing: 4) {
      TextField("Line height", value: height, format: .number)
        .textFieldStyle(.roundedBorder).frame(width: 53)
      Stepper("Line height", value: height, in: Double(limits.lowerBound)...Double(limits.upperBound))
        .labelsHidden()
      Text("%").foregroundStyle(.secondary)
    }
  }
}

private struct FontSettings: View {
  @ObservedObject var ws: Workspace
  @State private var showing = false
  private var style: Binding<String> {
    Binding(
      get: { ws.typeface.style },
      set: { p in ws.perform("client.setting.terminal.typography.style", ["value": p]) })
  }
  private var preview: some View {
    let theme = ws.definition(dark: ws.dark)
    func color(_ index: Int) -> Color {
      let code = theme.palette[index] ?? theme.foreground
      return Color(terminalHex: code, wide: ws.wideGamut)
    }
    let face = ws.typeface
    let styles = TerminalFontStyles(ws, typeface: face)
    let baseFont = Font(face.preview(size: ws.size))
    func sampleFont(bold: Bool) -> Font {
      if let name = styles.customName(bold: bold, italic: !bold) {
        return .custom(name, fixedSize: ws.size)
      }
      if bold && styles.bold { return baseFont.bold() }
      if !bold && styles.italic { return baseFont.italic() }
      return baseFont
    }
    let spacing = ws.size * ws.metric(TerminalTypography.heightKey) / 100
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
          Text("Build complete! ").font(sampleFont(bold: true)).foregroundStyle(color(2))
          Text("(1.24 sec)").font(sampleFont(bold: false)).opacity(0.6)
        }
      }.font(baseFont).tracking(ws.previewCharacterSpacing)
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
        Text(ws.font).font(Font(ws.typeface.preview(size: 13))).lineLimit(1)
        Button("Choose…") { showing = true }
          .buttonStyle(.plain).padding(.vertical, 4).padding(.horizontal, 10)
          .background(.primary.opacity(0.07), in: Capsule())
          .popover(isPresented: $showing) {
            TerminalFontPicker(selected: ws.font) { family in
              ws.perform("client.setting.terminal.typography.font", ["value": family])
              showing = false
            }
          }
      }.frame(height: 38)
      Divider()
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 7) {
          Text("Font style").foregroundStyle(.secondary)
          Picker("Font style", selection: style) {
            ForEach(ws.typeface.styles, id: \.self) { v in Text(v).tag(v) }
          }.labelsHidden()
        }.frame(maxWidth: .infinity)
        Divider().frame(height: 49)
        VStack(alignment: .leading, spacing: 7) {
          Text("Font size").foregroundStyle(.secondary)
          HStack(spacing: 4) {
            let points = Binding(get: { ws.size }, set: { ws.size = TerminalTypography.size($0) })
            TextField("Font size", value: points, format: .number)
              .textFieldStyle(.roundedBorder).frame(width: 52)
            Stepper("Font size", value: points, in: TerminalTypography.sizes, step: TerminalTypography.sizeStep)
              .labelsHidden()
            Text("pt").foregroundStyle(.secondary)
          }
        }
        Divider().frame(height: 49)
        VStack(alignment: .leading, spacing: 7) {
          Text("Weight").foregroundStyle(.secondary)
          let face = ws.typeface
          if let bounds = face.range {
            let weight = Binding(get: { ws.typeface.weight }, set: { ws.setFontWeight($0) })
            HStack(spacing: 4) {
              TextField("Font weight", value: weight, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).frame(width: 52)
              Stepper("Font weight", value: weight, in: bounds).labelsHidden()
            }
            .help("Available weights \(bounds.lowerBound)–\(bounds.upperBound)")
            .contextMenu {
              Button("Reset Weight") { ws.setFontWeight(face.defaultWeight) }
            }
          } else {
            Text(String(face.weight)).monospacedDigit().frame(width: 65, height: 22)
              .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
              .help("Choose a variable font to adjust the weight.")
          }
        }
        Divider().frame(height: 49)
        VStack(alignment: .leading, spacing: 7) {
          Text("Line height").foregroundStyle(.secondary)
          LineHeightControl(ws: ws)
        }
      }.font(.system(size: 12.5)).frame(height: 66)
      preview
    }
  }
}
