import SwiftUI

extension Preferences {
  var quickHostPicker: some View {
    let live = ws.hosts.contains(where: { $0.id == ws.quick("host") })
    return HStack {
      Text("Host")
      Spacer()
      Picker("Host", selection: string("interface.quick_terminal.host")) {
        ForEach(ws.hosts) { host in
          Text(host.label.nonempty ?? host.address).tag(host.id)
        }
        if !live { Text("Unavailable").tag(ws.quick("host")) }
      }.labelsHidden().buttonStyle(.plain).fixedSize()
    }.frame(minHeight: 38)
  }

  var quickTerminalSettings: some View {
    let action = "client.quick_terminal.toggle"
    let key = ws.shortcutOverrides[action] ?? ""
    return card("Quick Terminal") {
      HStack {
        Text("Shortcut")
        Spacer()
        Button(key.isEmpty ? "Record Shortcut" : pretty(key)) {
          editing = ws.choices().first(where: { $0.id == action })
        }.buttonStyle(.bordered)
      }.frame(height: 38)
      Divider()
      quickHostPicker
      Divider()
      row("interface.quick_terminal.close_on_focus_loss")
      Divider()
      link("Customize quick terminal", "Quick Terminal Window").frame(height: 38)
    }.sheet(item: $editing) { choice in ShortcutSheet(ws: ws, choice: choice) }
  }

  var quickWindowSettings: some View {
    scroll {
      card {
        row("interface.quick_terminal.open_on")
        Divider()
        row("interface.quick_terminal.toolbar")
      }
      card("Position") {
        HStack {
          Text("Pin to")
          Spacer()
          segments(
            "interface.quick_terminal.pin_to",
            icons: [
              "rectangle.topthird.inset.filled", "rectangle.leftthird.inset.filled",
              "rectangle.rightthird.inset.filled", "rectangle.bottomthird.inset.filled",
            ]
          )
          .frame(width: 278)
        }.frame(height: 43)
        Divider()
        HStack(spacing: 15) {
          GeometryReader { proxy in
            let f = ws.quickPosition.frame(in: CGRect(x: 0, y: 0, width: 1800, height: 1200))
            let sx = proxy.size.width / 1800
            let sy = proxy.size.height / 1200
            RoundedRectangle(cornerRadius: 3)
              .fill(accent.opacity(0.8)).frame(width: f.width * sx, height: f.height * sy)
              .position(x: f.midX * sx, y: (1200 - f.midY) * sy)
          }.frame(width: 102, height: 68).padding(4)
            .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.secondary.opacity(0.35)))
            .accessibilityHidden(true)
          VStack(spacing: 0) {
            row("interface.quick_terminal.width")
            row("interface.quick_terminal.height")
          }
        }.padding(.vertical, 10)
      }
      card {
        row("interface.quick_terminal.hide_sharing")
        if ws.enabled("interface.quick_terminal.hide_sharing") {
          Text("Some recording apps can still capture this window.")
            .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      card("Appearance") {
        row("interface.quick_terminal.style")
        if ws.quick("style") == "custom" {
          Divider()
          row("interface.quick_terminal.density")
          Divider()
          row("interface.quick_terminal.transparency")
        }
      }
    }
  }
}
