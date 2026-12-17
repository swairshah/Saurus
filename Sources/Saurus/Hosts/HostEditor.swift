import SwiftUI

struct HostEditor: View {
  @ObservedObject var ws: Workspace
  @Environment(\.dismiss) var dismiss
  @State var draft: HostDraft
  @State private var saving = false
  @State private var error = ""
  @State private var port = ""
  @State private var ports = [Int]()
  @State private var showAddressTools = false
  @FocusState private var focus: UUID?
  @FocusState private var portActive: Bool
  @FocusState private var nameActive: Bool
  private let icons = [
    ("", "Desktop"), ("server.rack", "Server"), ("laptopcomputer", "Laptop"),
    ("macmini", "Mac mini"), ("externaldrive", "Drive"), ("cloud", "Cloud"),
    ("network", "Network"), ("terminal", "Terminal"), ("globe", "Globe"),
  ]
  private var symbol: String { draft.icon.nonempty ?? "desktopcomputer" }
  private var accent: Color { ws.themeAccent }
  private var muted: Color { ws.ink.opacity(0.55) }
  private var card: some View {
    RoundedRectangle(cornerRadius: 12).fill(ws.ink.opacity(ws.dark ? 0.085 : 0.048))
  }
  private var remote: Bool {
    !draft.macOnly && (draft.editing ? !draft.sourceHome.isEmpty : ws.homeList.remote)
  }
  private var subtitle: String {
    if !remote { return "Changes are saved locally on this Mac." }
    return ws.homeList.online
      ? "Saved to \(ws.homeList.title)." : "Saved here until \(ws.homeList.title) reconnects."
  }
  private var newPort: Int? {
    guard let value = Int(port), (1...65535).contains(value), !ports.contains(value) else {
      return nil
    }
    return value
  }
  private func save() {
    guard !saving, draft.valid else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        try await ws.saveHost(draft, ports: ports + [newPort].compactMap { $0 })
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }
  private func entry(_ focused: Bool) -> some View {
    RoundedRectangle(cornerRadius: 5)
      .fill(ws.dark ? Color.white.opacity(0.055) : Color.white.opacity(0.68))
      .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(ws.ink.opacity(0.2)))
      .overlay(
        RoundedRectangle(cornerRadius: 8).strokeBorder(
          accent.opacity(focused ? 0.50 : 0), lineWidth: 3.5
        ).padding(-3))
  }
  private var header: some View {
    HStack(spacing: 18) {
      Image(systemName: symbol).font(.system(size: 25, weight: .medium)).frame(width: 30)
      VStack(alignment: .leading, spacing: 4) {
        Text(draft.editing ? "Edit Host" : "Add Remote Host").font(.system(size: 17, weight: .bold))
        Text(subtitle).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: 0)
    }.padding(.horizontal, 20).frame(height: 64)
  }
  private var detailsTitle: some View {
    HStack(spacing: 10) {
      Text("Host Details").fontWeight(.semibold)
      Spacer()
      if !draft.editing && !ws.usesRex
        && FileManager.default.fileExists(atPath: HostEndpoint.localRexPath)
      {
        Button("Use Rex on This Mac") {
          draft.addresses[0].value = HostEndpoint.localRex
          if draft.label.isEmpty { draft.label = draft.suggestion }
        }.buttonStyle(.plain).foregroundStyle(accent).font(.callout)
      }
      Button {
        let row = HostDraft.Address(value: "")
        draft.addresses.append(row)
        focus = row.id
      } label: {
        Image(systemName: "plus.circle")
      }
      .accessibilityLabel("Add fallback URL").help("Add fallback URL")
      .buttonStyle(.plain).foregroundStyle(muted)
      .opacity(!draft.editing || showAddressTools || draft.addresses.count > 1 ? 1 : 0)
    }.padding(.horizontal, 10).frame(height: 18)
  }
  private func urlRow(_ address: Binding<HostDraft.Address>) -> some View {
    let id = address.wrappedValue.id
    let i = draft.addresses.firstIndex { $0.id == id } ?? 0
    return HStack(spacing: 0) {
      Text(i == 0 ? "URL" : "Fallback").frame(width: 72, alignment: .leading)
      TextField(
        "", text: address.value, prompt: Text(verbatim: "https://host, ssh://host or /path/to/socket"))
        .focused($focus, equals: id).padding(.horizontal, 6).frame(height: 22).background(
          entry(focus == id)
        ).accessibilityLabel(i == 0 ? "URL" : "Fallback URL")
      if draft.addresses.count > 1 {
        HStack(spacing: 7) {
          Button {
            draft.addresses.swapAt(i, i - 1)
          } label: {
            Image(systemName: "chevron.up")
          }
          .disabled(i == 0).accessibilityLabel("Move endpoint up")
          Button {
            draft.addresses.swapAt(i, i + 1)
          } label: {
            Image(systemName: "chevron.down")
          }
          .disabled(i + 1 >= draft.addresses.count).accessibilityLabel("Move endpoint down")
          Button {
            draft.addresses.removeAll { $0.id == id }
          } label: {
            Image(systemName: "minus.circle")
          }
          .accessibilityLabel("Remove endpoint")
        }.buttonStyle(.plain).padding(.leading, 10)
      }
    }.frame(height: 39).id(id)
  }
  private var addressList: some View {
    VStack(spacing: 0) {
      ForEach($draft.addresses) { $address in
        if address.id != draft.addresses.first?.id { Divider() }
        urlRow($address)
      }
    }
  }
  private var details: some View {
    VStack(spacing: 10) {
      detailsTitle
      VStack(spacing: 0) {
        if draft.addresses.count > 3 {
          ScrollViewReader { reader in
            ScrollView { addressList.padding(.horizontal, 4) }
              .padding(.horizontal, -4).frame(height: 120)
              .onChange(of: focus) { _, new in if let new { reader.scrollTo(new) } }
          }
        } else {
          addressList
        }
        Divider()
        HStack(spacing: 0) {
          Text("Name").frame(width: 72, alignment: .leading)
          TextField(
            "", text: $draft.label, prompt: Text(verbatim: draft.suggestion.nonempty ?? "Name")
          ).focused($nameActive).padding(.horizontal, 6).frame(height: 22).background(
            entry(nameActive)
          ).accessibilityLabel("Name")
        }.frame(height: 38)
        Divider()
        HStack {
          Text("Icon")
          Spacer()
          Menu {
            ForEach(icons, id: \.0) { item in
              Button {
                draft.icon = item.0
              } label: {
                Label(item.1, systemImage: item.0.nonempty ?? "desktopcomputer")
              }
            }
          } label: {
            HStack(spacing: 4) {
              Image(systemName: symbol)
              Text(
                icons.first { $0.0 == draft.icon }?.1
                  ?? (draft.icon == "desktopcomputer" ? "Desktop" : draft.icon))
              Image(systemName: "chevron.up.chevron.down").font(
                .system(size: 10, weight: .semibold)
              )
              .frame(width: 20, height: 20).background(ws.ink.opacity(0.1), in: Circle()).padding(
                .leading, 8)
            }
          }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.primary).accessibilityLabel("Host icon")
        }.frame(height: 38)
      }.padding(.horizontal, 10).background(card)
    }.onHover { showAddressTools = $0 }
  }
  private func portRow(_ saved: Int?) -> some View {
    HStack(spacing: 8) {
      HStack(spacing: 3) {
        Text((draft.name.nonempty ?? "host") + ":").lineLimit(1).truncationMode(.middle)
        if let saved {
          Text(String(saved)).foregroundStyle(ws.ink)
        } else {
          TextField("port", text: $port).focused($portActive).font(.system(size: 13)).padding(
            .horizontal, 6
          ).frame(width: 55, height: 22).background(entry(portActive))
            .foregroundStyle(ws.ink).accessibilityLabel("Forward port")
            .onSubmit { addPort() }
        }
      }
      Image(systemName: "arrow.right")
      Text("localhost:" + (saved.map(String.init) ?? (port.nonempty ?? "port"))).lineLimit(1)
        .fixedSize()
      Spacer(minLength: 0)
      if let saved {
        Button {
          ports.removeAll { $0 == saved }
        } label: {
          Image(systemName: "minus.circle")
        }
        .buttonStyle(.plain).accessibilityLabel("Remove forward \(saved)")
      } else {
        Button("Add") { addPort() }.buttonStyle(HostButton(color: accent, small: true)).disabled(
          newPort == nil)
      }
    }.font(.system(size: 11, design: .monospaced)).foregroundStyle(muted).frame(height: 40)
  }
  private func addPort() {
    guard let newPort else { return }
    ports.append(newPort)
    port = ""
  }
  private var forwards: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Forwards").fontWeight(.semibold).padding(.leading, 10).frame(height: 18)
      VStack(spacing: 0) {
        if !ports.isEmpty {
          ScrollView {
            VStack(spacing: 0) {
              ForEach(ports, id: \.self) { value in portRow(value) }
            }
          }.frame(height: CGFloat(min(ports.count, 3)) * 40)
          Divider()
        }
        portRow(nil)
      }.padding(.horizontal, 10).background(card)
      Text("Links to localhost in this host’s terminals open through a forward on their own.")
        .font(.system(size: 10.5)).foregroundStyle(muted).padding(.leading, 10).fixedSize(
          horizontal: false, vertical: true)
    }
  }
  private var footer: some View {
    HStack(spacing: 8) {
      if draft.editing {
        Button {
          if let peer = ws.hosts.first(where: { $0.id == draft.original.text("id") }),
            ws.confirmRemoveHost(peer)
          {
            dismiss()
          }
        } label: {
          Label("Remove Host…", systemImage: "trash")
        }
        .buttonStyle(HostButton(color: ws.dark ? .red : Color(red: 0.78, green: 0.25, blue: 0.19)))
        .disabled(saving)
      }
      Spacer()
      Button("Cancel") { dismiss() }.buttonStyle(HostButton(color: accent)).keyboardShortcut(
        .cancelAction)
      Button(draft.editing ? "Save" : "Add Host") { save() }
        .buttonStyle(HostButton(color: accent, primary: true)).keyboardShortcut(.defaultAction)
        .disabled(
          !draft.valid || (!port.isEmpty && newPort == nil)
            || (!draft.macOnly && !ws.local.connected) || saving || ws.homeBusy
            || (!draft.macOnly && !draft.editing && !ws.homeList.remote && HomeDirectory.configured)
        )
    }.padding(16)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        details
        forwards.padding(.top, 30)
        if let source = draft.original.text("source").nonempty {
          Text("Saving overrides the declaration at \(source). The Lua file stays unchanged.").font(
            .callout
          ).foregroundStyle(muted).padding(.top, 8)
        }
        if !error.isEmpty {
          Text(error).foregroundStyle(.red).padding(.top, 8)
        } else if !ws.local.connected && !draft.macOnly {
          Text("The local server is offline.").foregroundStyle(muted).padding(.top, 8)
        } else if !port.isEmpty && newPort == nil {
          Text("Enter an unused port from 1 to 65535.").foregroundStyle(.red).padding(.top, 8)
        } else if draft.endpoints.contains(where: { !$0.isEmpty && !HostEndpoint.valid($0) }) {
          Text("Use HTTPS, SSH, a Unix socket path or an HTTP address on your tailnet.")
            .foregroundStyle(.red)
            .padding(.top, 8)
        }
      }.padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 14)
      Divider()
      footer
    }.frame(width: 480).fixedSize(horizontal: false, vertical: true)
      .background(ws.settingsBackground).foregroundStyle(ws.ink).tint(accent)
      .textFieldStyle(.plain).controlSize(.small).font(.system(size: 13)).environment(
        \.colorScheme, ws.dark ? .dark : .light
      )
      .onAppear {
        ports = ws.hostPreferences.ports(draft.original)
        focus = draft.addresses.first?.id
      }
      .onChange(of: draft.suggestion) { old, new in
        if !draft.editing && (draft.label.isEmpty || draft.label == old) { draft.label = new }
      }
      .onChange(of: focus) { old, _ in
        if let old, let i = draft.addresses.firstIndex(where: { $0.id == old }) {
          draft.addresses[i].value = HostEndpoint.normalized(draft.addresses[i].value)
        }
      }
  }
}

extension Color {
  var legibleInk: Color {
    guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return .white }
    let light = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    return light > 0.55 ? .black : .white
  }
}

struct HostButton: ButtonStyle {
  @Environment(\.isEnabled) var enabled
  let color: Color
  var primary = false
  var small = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: small ? 10 : 13, weight: primary ? .bold : .semibold))
      .foregroundStyle(primary ? color.legibleInk : color)
      .padding(.horizontal, small ? 9 : 14).frame(height: small ? 20 : 30)
      .background(color.opacity(primary ? 1 : 0.14), in: Capsule())
      .contentShape(Capsule()).opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.52)
  }
}
