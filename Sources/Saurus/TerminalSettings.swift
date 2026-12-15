import GhosttyTheme
import SwiftUI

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
      row(
        "terminal.cursor.force",
        detail: "Keep this cursor style even when a program requests a different shape.")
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
        if let item = preferences.first(where: { $0.id == "terminal.cursor.shader" }) {
          SettingsMenu(item: item, value: choice, options: ["off"] + item.options)
        }
      }.frame(height: 38)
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
    }.font(.custom(ws.previewFace, size: ws.size)).tracking(ws.previewCharacterSpacing).lineLimit(1)
      .foregroundStyle(fg).padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(bg, in: RoundedRectangle(cornerRadius: 9)).padding(.horizontal, -4)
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
          .buttonStyle(.plain).padding(.vertical, 4).padding(.horizontal, 10)
          .background(.primary.opacity(0.07), in: Capsule())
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
