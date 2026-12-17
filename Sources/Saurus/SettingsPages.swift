import AppKit
import ServiceManagement
import SwiftUI

struct SettingsMenu: View {
  let item: Preference
  @Binding var value: String
  var options: [String]? = nil

  var body: some View {
    Menu {
      if item.id == CursorShader.effect.id {
        shaderChoice("off")
        ForEach(CursorShader.groups, id: \.title) { group in
          Section(group.title) {
            ForEach(group.effects, id: \.self) { shaderChoice($0) }
          }
        }
      } else {
        Picker(item.title, selection: $value) {
          ForEach(options ?? item.options, id: \.self) { key in
            Text(item.choiceTitle(key)).tag(key)
          }
        }
        .labelsHidden().pickerStyle(.inline)
      }
    } label: {
      HStack(spacing: 6) {
        Text(item.choiceTitle(value)).lineLimit(1)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
          .frame(width: 20, height: 20).background(.primary.opacity(0.06), in: Circle())
      }.contentShape(Rectangle())
    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel(item.title).accessibilityValue(item.choiceTitle(value))
  }

  private func shaderChoice(_ key: String) -> some View {
    Button { value = key } label: {
      if key == value {
        Label(item.choiceTitle(key), systemImage: "checkmark")
      } else {
        Text(item.choiceTitle(key))
      }
    }
  }
}

extension Preferences {
  func card<Content: View>(
    _ title: String = "", shortcut: String = "", @ViewBuilder content: () -> Content
  )
    -> some View
  {
    VStack(alignment: .leading, spacing: 12) {
      if !title.isEmpty {
        HStack(spacing: 7) {
          Text(title).font(.system(size: 13.5, weight: .semibold))
          if !shortcut.isEmpty {
            Text(shortcut).font(.system(size: 11, weight: .medium, design: .rounded))
              .foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 2)
              .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
          }
        }.padding(.leading, 10)
      }
      VStack(spacing: 0) {
        content()
      }.padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(dark ? 0.035 : 0.043), in: RoundedRectangle(cornerRadius: 12))
    }
  }
  func scroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 30) { content() }
        .padding(.top, 12).padding(.horizontal, 20).padding(.bottom, 26)
    }.toggleStyle(.switch).font(.system(size: 13.25, weight: .regular))
  }
  func string(_ key: String) -> Binding<String> {
    Binding(
      get: { ws.option(key) },
      set: { v in
        if let p = settingsPreferences.first(where: { $0.id == key }) { ws.setPreference(p, v) }
      })
  }
  func row(_ id: String, title: String? = nil, detail: String? = nil) -> some View {
    let value = string(id)
    let item = settingsPreferences.first { $0.id == id }
    return HStack(spacing: 10) {
      if let item {
        VStack(alignment: .leading, spacing: 3) {
          Text(title ?? item.title)
          if let detail {
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }.padding(.vertical, detail == nil ? 0 : 9)
        Spacer(minLength: 4)
        if CursorControl.supports(id) {
          CursorControl(ws: ws, item: item)
        } else if item.toggle {
          Toggle(
            item.title,
            isOn: Binding(
              get: { value.wrappedValue == "true" }, set: { value.wrappedValue = String($0) })
          )
          .labelsHidden().controlSize(.small)
        } else if let range = item.limits {
          let number = Binding<Double>(
            get: { Double(value.wrappedValue) ?? 0 },
            set: { value.wrappedValue = String(Int($0.rounded())) })
          let bounds = Double(range.lowerBound)...Double(range.upperBound)
          Group {
            // AppKit draws a tick per step, which overlaps on large ranges.
            if range.count > 32 {
              Slider(value: number, in: bounds)
            } else {
              Slider(value: number, in: bounds, step: 1)
            }
          }.frame(width: 155).accessibilityLabel(item.title)
          Text(value.wrappedValue)
            .monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 20)
          if id == SidebarGrid.key {
            Button("Use System Size", systemImage: "arrow.counterclockwise") {
              ws.change(item, ["reset": true])
            }.labelStyle(.iconOnly).buttonStyle(.plain).help("Use System Size")
              .disabled(ws.prefs[id] == nil)
          }
        } else if !item.options.isEmpty {
          SettingsMenu(item: item, value: value)
        } else {
          TextField(item.title, text: value, prompt: id == "general.client.label" ? Text(ws.clientLabel) : nil)
            .labelsHidden().textFieldStyle(.roundedBorder).frame(
            maxWidth: 230)
        }
      }
    }.frame(minHeight: 38)
  }
  func rows(_ group: String, except: [String] = []) -> some View {
    let settings = preferences.filter { $0.id.hasPrefix(group + ".") && !except.contains($0.id) }
    return ForEach(settings) { p in
      if settings.first?.id != p.id { Divider() }
      row(p.id)
    }
  }
  var general: some View {
    scroll {
      card { UpdateControls(ws: ws) }
      card("Startup") {
        HStack {
          Text("Open Saurus at login")
          Spacer()
          Toggle(
            "Open Saurus at login",
            isOn: Binding(
              get: { loginState == .enabled || loginState == .requiresApproval },
              set: { on in
                do {
                  if on {
                    try SMAppService.mainApp.register()
                  } else {
                    try SMAppService.mainApp.unregister()
                  }
                  loginError = ""
                } catch { loginError = error.localizedDescription }
                loginState = SMAppService.mainApp.status
              })
          ).labelsHidden()
        }.frame(minHeight: 38)
        if !loginError.isEmpty {
          Text(loginError).font(.caption).foregroundStyle(.secondary).padding(.bottom, 5)
        }
        if loginState == .requiresApproval {
          Button("Review Login Items…") { SMAppService.openSystemSettingsLoginItems() }.padding(
            .bottom, 5)
        }
        Divider()
        row("interface.launch.show_window")
      }
      card("App Icon") {
        HStack {
          Text("Dynamic").frame(width: 201, alignment: .leading)
          Text("Alternates")
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).padding(.leading, 5)
          .padding(.top, 10)
        ScrollView(.horizontal) {
          HStack(spacing: 10) {
            ForEach(["default", "bright", "twilight", "vibe", "shell", "spook"], id: \.self) { v in
              if v == "bright" { Divider().frame(height: 44).padding(.horizontal, 2) }
              sample(
                "interface.app_icon.selection", v, v == "default" ? "Saurus" : settingTitle(v),
                width: v == "default" ? 184 : 88
              ) {
                HStack(spacing: 0) {
                  if v == "default" {
                    ForEach([1.0, 0.6, 0.2], id: \.self) { amount in
                      Image(nsImage: AppPresence.icon(v)).resizable().saturation(amount).frame(
                        width: 50, height: 50)
                    }
                  } else {
                    Image(nsImage: AppPresence.icon(v)).resizable().frame(width: 50, height: 50)
                  }
                }
              }
            }
          }.padding(.horizontal, 5).padding(.top, 6).padding(.bottom, 10)
        }.scrollIndicators(.hidden).padding(.top, 6)
        Divider()
        row("interface.app_icon.show_app_icon")
      }
      card("Client Info") {
        row("general.client.label")
        Divider()
        row("general.client.remote_control")
        Text("Let other clients send actions to this window.").font(.caption).foregroundStyle(
          .secondary
        ).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 10)
      }
    }.onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in loginState = SMAppService.mainApp.status }
  }
  private func sample<Content: View>(
    _ key: String, _ value: String, _ label: String, width: CGFloat? = nil,
    @ViewBuilder _ content: () -> Content
  ) -> some View {
    let active = ws.option(key) == value
    return Button {
      string(key).wrappedValue = value
    } label: {
      VStack(spacing: 7) {
        ZStack {
          LinearGradient(
            colors: [
              Color(red: 0.02, green: 0.31, blue: 0.56), Color(red: 0.01, green: 0.09, blue: 0.23),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing)
          GeometryReader { g in
            Rectangle().fill(.blue.opacity(0.22)).frame(width: g.size.width * 1.9, height: 15)
              .rotationEffect(.degrees(-32)).position(
                x: g.size.width * 0.7, y: g.size.height * 0.75)
            Rectangle().fill(.cyan.opacity(0.09)).frame(width: g.size.width * 2, height: 20)
              .rotationEffect(.degrees(-58)).position(
                x: g.size.width * 0.18, y: g.size.height * 0.32)
          }
          content()
        }.frame(width: width, height: 59).clipShape(RoundedRectangle(cornerRadius: 12))
          .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)))
          .overlay(
            RoundedRectangle(cornerRadius: 15).inset(by: -3).stroke(
              active ? accent : .clear, lineWidth: 2.4))
        Text(label).lineLimit(1).fixedSize().font(
          .system(size: 11.5, weight: active ? .bold : .regular)
        ).foregroundStyle(
          active ? .primary : .secondary)
      }.frame(width: width)
    }.buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(
      active ? .isSelected : [])
  }
  private func windowSample(_ name: String) -> some View {
    let colors: [Color] =
      name == "auto"
      ? [.white, .white, .black, .black] : [name == "dark" ? Color(white: 0.07) : .white]
    return VStack(spacing: 2) {
      HStack(spacing: 1.2) {
        ForEach([Color.red, .orange, .green], id: \.self) { color in
          Circle().fill(color).frame(width: 3.5, height: 3.5)
        }
        Spacer()
      }
      RoundedRectangle(cornerRadius: 3).stroke(.gray.opacity(0.65), lineWidth: 0.45)
      HStack(spacing: 2) {
        ForEach(0..<2, id: \.self) { _ in
          RoundedRectangle(cornerRadius: 3).stroke(.gray.opacity(0.65), lineWidth: 0.45)
        }
      }
    }.padding(3).frame(width: 45, height: 40)
      .background(
        LinearGradient(
          colors: colors, startPoint: UnitPoint(x: 0.38, y: 0.45),
          endPoint: UnitPoint(x: 0.62, y: 0.55)), in: RoundedRectangle(cornerRadius: 7)
      )
      .shadow(color: .black.opacity(0.15), radius: 2)
  }
  private var appearance: some View {
    card("Appearance") {
      HStack(spacing: 17) {
        VStack(alignment: .leading, spacing: 10) {
          Text("Color scheme").foregroundStyle(.secondary)
          HStack(spacing: 12) {
            ForEach(AppearanceMode.allCases, id: \.self) { mode in
              sample(AppearanceMode.key, mode.rawValue, mode.title, width: 76.5) {
                windowSample(mode.rawValue)
              }.help(mode == .system ? "Follow the macOS appearance" : "Always use \(mode.title) mode")
            }
          }
        }
        Divider().frame(height: 104)
        VStack(alignment: .leading, spacing: 10) {
          Text("Interface style").foregroundStyle(.secondary)
          HStack(spacing: 12) {
            ForEach(["classic", "glass"], id: \.self) { v in
              sample("interface.appearance.style", v, settingTitle(v), width: 76.5) {
                Circle().fill(dark ? Color(white: 0.07) : Color.white).opacity(
                  v == "glass" ? 0.62 : 1
                )
                .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.6)).frame(
                  width: 41, height: 41)
              }
            }
          }
        }
      }.padding(.horizontal, 5).padding(.vertical, 11).font(.system(size: 12, weight: .medium))
      Divider()
      row("interface.appearance.tint")
      Divider()
      link("Advanced customization", "Advanced Customization").frame(height: 38)
    }
  }
  func segments(_ key: String, icons: [String]) -> some View {
    let options = preferences.first { $0.id == key }?.options ?? []
    return HStack(spacing: 0) {
      ForEach(options.indices, id: \.self) { i in
        let v = options[i]
        let active = ws.option(key) == v
        Button {
          string(key).wrappedValue = v
        } label: {
          HStack(spacing: 4) {
            Image(systemName: icons[i]).font(.system(size: 12))
            Text(settingTitle(v)).lineLimit(1).minimumScaleFactor(0.85)
          }.frame(maxWidth: .infinity, minHeight: 24)
            .contentShape(Capsule())
            .background(.primary.opacity(active ? 0.14 : 0), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(active ? 0.10 : 0), lineWidth: 0.6))
        }.buttonStyle(.plain).accessibilityLabel(settingTitle(v)).accessibilityAddTraits(
          active ? .isSelected : [])
      }
    }.padding(2).background(.primary.opacity(0.075), in: Capsule())
  }
  var interface: some View {
    scroll {
      appearance
      card("Toolbar") {
        HStack {
          Text("Toolbar layout")
          Spacer()
          segments(
            "interface.toolbar.layout",
            icons: [
              "macwindow", "sidebar.left", "sidebar.right", "rectangle.bottomthird.inset.filled",
            ]
          ).frame(width: 311)
        }.frame(height: 44)
        Divider()
        row("interface.toolbar.auto_hide_toolbar")
        Divider()
        row("interface.toolbar.navigation_buttons")
        Divider()
        link("Customize tabs", "Tabs").frame(height: 38)
      }
      card("Panes") {
        HStack {
          Text("Pane style")
          Spacer()
          segments("interface.panes.density", icons: ["rectangle.grid.2x2", "square.grid.2x2"])
            .frame(width: 220)
        }.frame(height: 44)
        Divider()
        row("interface.panes.headers")
        Divider()
        link("Customize panes", "Panes").frame(height: 38)
      }
      card("Window") { rows("interface.window") }
      card("Undo Close") { rows("interface.undo_close") }
      card("Keyboard and Trackpad") { rows("interface.keyboard_trackpad") }
      card("Animation") { rows("interface.animation") }
      quickTerminalSettings
    }
  }
  var tabs: some View {
    scroll {
      card("Tab icons") {
        VStack(spacing: 2) {
          ForEach(["Feature work", "Code review"], id: \.self) { name in
            HStack(spacing: 7) {
              TabIconStack(count: Int(ws.metric("interface.tabs.count"))) { index in
                ProgramIcon(
                  ws: ws, block: Block(["program": ["zsh", "python", "node"][index]]),
                  selected: name == "Feature work", focused: index == 0)
              }
              Text(name)
              Spacer()
            }.padding(.horizontal, 12).frame(width: 220, height: 30)
              .background(.primary.opacity(name == "Feature work" ? 0.16 : 0), in: Capsule())
          }
        }.frame(maxWidth: .infinity, minHeight: 78)
          .background(ws.chrome, in: RoundedRectangle(cornerRadius: 6))
          .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.gray.opacity(0.14))).padding(
            .top, 7)
        row("interface.tabs.count")
        Divider()
        rows("interface.tabs", except: ["interface.tabs.count"])
      }
      card("Closing tabs") { rows("interface.tab_closing") }
      card("Horizontal tab behavior") { rows("interface.tab_behavior") }
    }
  }
  var panes: some View {
    scroll {
      card("Padding") { rows("interface.pane_padding") }
      card("Active Pane") { rows("interface.active_panes") }
      card("Inactive Panes") { rows("interface.inactive_panes") }
      card("Splits & Focus") { rows("interface.splits_focus") }
      card("Floating Windows") { rows("interface.floating_windows") }
    }
  }
  var developer: some View {
    scroll {
      card("Developer") { row("developer.mode.enabled") }
      if ws.enabled("developer.mode.enabled") {
        card("Experimental Features") {
          rows("developer.experimental")
          Divider()
          row("interface.advanced_customization.enabled")
          Divider()
          outboundSwitch
        }
        card("Local API") {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Text("Local API URL")
              Text(serverSettings.policy.endpoint.nonempty ?? "Unavailable")
                .textSelection(.enabled).font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            Spacer()
            Button("Copy") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(serverSettings.policy.endpoint, forType: .string)
            }.disabled(serverSettings.policy.endpoint.isEmpty || !ws.local.connected)
          }.padding(.vertical, 9)
        }
        card("Web Client Origins") {
          WebOriginSettings(ws: ws, server: serverSettings)
        }
        card("Diagnostics") {
          Button("Server Diagnostics") { ws.perform("client.diagnostics") }.padding(.vertical, 9)
          Divider()
          Button("Copy Debug Info") { ws.perform("client.debug.copy") }.padding(.vertical, 9)
        }
        card("Configuration") {
          Text(ws.configurationURL.path).font(.system(size: 12, design: .monospaced)).textSelection(
            .enabled
          ).padding(.vertical, 10)
          Divider()
          ReloadConfigurationRow(ws: ws)
        }
      }
    }.task(id: ws.enabled("developer.mode.enabled")) {
      if ws.enabled("developer.mode.enabled") { await serverSettings.watch(ws.local) }
    }
  }
  private var outboundSwitch: some View {
    let policy = serverSettings.policy
    let detail: String = {
      if !ws.local.connected { return "The local server is offline." }
      if serverSettings.capable == false { return "Update the local server to use this feature." }
      if !policy.active { return "Enable built-in Tailscale in Server settings first." }
      return "Reach saved tailnet hosts without running the Tailscale app on this Mac."
    }()
    return HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(TailnetPolicy.title)
        Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
        if !serverSettings.issue.isEmpty {
          Text(serverSettings.issue).foregroundStyle(.red).font(.callout)
        }
      }
      Spacer()
      Toggle(
        TailnetPolicy.title,
        isOn: Binding(
          get: { policy.outbound },
          set: { serverSettings.change(.outbound, to: $0, on: ws.local) }
        )
      ).labelsHidden().disabled(
        !ws.local.connected || !policy.active || !policy.supportsOutbound
          || serverSettings.changing)
    }.padding(.vertical, 9)
  }
}
