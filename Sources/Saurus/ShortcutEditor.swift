import SwiftUI

struct ShortcutMap {
  var saved: [String: String]
  var lua: Set<String>
  func shadowsLua(_ key: String) -> Bool {
    lua.contains(key) || lua.contains(where: { $0.hasPrefix(key + ">") })
  }
  var export: String {
    func quote(_ text: String) -> String {
      let bytes = text.utf8.map { byte in
        byte < 32 || byte == 34 || byte == 92
          ? String(format: "\\%03d", Int(byte)) : String(decoding: [byte], as: UTF8.self)
      }
      if !text.utf8.allSatisfy({ $0 < 128 }) {
        return "\"" + text.utf8.map { String(format: "\\%03d", Int($0)) }.joined() + "\""
      }
      return "\"" + bytes.joined() + "\""
    }
    return saved.keys.sorted().compactMap { id in
      guard let key = saved[id], !key.isEmpty else { return nil }
      let original = commands.first(where: { $0.id == id })?.key ?? ""
      let unbind =
        original.isEmpty || original == key ? "" : "rex.unbind(\(quote(original)), \(quote(id)))\n"
      return unbind + "rex.bind(\(quote(key)), \(quote(id)))"
    }.joined(separator: "\n")
  }
  func problem(_ key: String, for action: String) -> String? {
    guard let stroke = ShortcutStroke(key),
      stroke.modifiers.contains(where: { $0 != "shift" })
    else {
      return "Include Command, Control or Option."
    }
    let key = stroke.name
    if [
      "cmd+q", "cmd+h", "cmd+m", "cmd+c", "cmd+v", "cmd+x", "cmd+a", "cmd+z", "cmd+space",
      "cmd+tab",
    ].contains(key) {
      return "This shortcut is reserved by macOS or the Edit menu."
    }
    if let other = saved.first(where: { ShortcutStroke.normalize($0.value) == key && $0.key != action }) {
      return "Assigned to " + other.key
    }
    if let item = commands.first(where: { $0.id != action && $0.key == key && saved[$0.id] == nil })
    {
      return "Assigned to " + item.title
    }
    if let alias = ShortcutBindings.aliases[key], alias != action {
      return "Assigned to " + (commands.first { $0.id == alias }?.title ?? alias)
    }
    if ShortcutBindings.defaultCommand(key) == "client.tab.goto" && action != "client.tab.goto" {
      return "Assigned to switching tabs"
    }
    return nil
  }
}

private struct KeyCapture: NSViewRepresentable {
  @Binding var value: String
  class Receiver: NSView {
    var record: ((String) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window else { return }
        window.makeFirstResponder(self)
      }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if window?.firstResponder === self, event.type == .keyDown,
        event.modifierFlags.contains(.command)
      {
        record?(keyName(event))
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
      if ["escape", "enter", "tab"].contains(keyName(event)) {
        super.keyDown(with: event)
      } else {
        record?(keyName(event))
      }
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
  }
  func makeNSView(context: Context) -> Receiver { Receiver() }
  func updateNSView(_ view: Receiver, context: Context) { view.record = { value = ShortcutStroke.normalize($0) } }
}

struct ShortcutSheet: View {
  @ObservedObject var ws: Workspace
  let choice: Choice
  @Environment(\.dismiss) var dismiss
  @State private var candidate = ""
  @State private var registrationError = ""
  var body: some View {
    let check = ShortcutMap(
      saved: ws.shortcutOverrides, lua: ws.shortcuts.luaKeys)
    let error = check.problem(candidate, for: choice.id)
    VStack(alignment: .leading, spacing: 14) {
      Text(choice.title).font(.headline)
      Text(candidate.isEmpty ? "Press a shortcut" : pretty(candidate)).font(.title3)
        .frame(maxWidth: .infinity, minHeight: 48).background(
          .quaternary, in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(KeyCapture(value: $candidate).accessibilityLabel("Record shortcut"))
      Text(
        registrationError.nonempty
          ?? (candidate.isEmpty
            ? "Include Command, Control or Option."
            : error
              ?? (check.shadowsLua(candidate)
                ? "This shortcut will override init.lua." : "Ready to use"))
      )
      .foregroundStyle(.secondary).font(.callout)
      HStack {
        if ws.shortcutOverrides[choice.id] != nil {
          Button("Restore Default") { save(nil) }
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") { save(candidate) }.keyboardShortcut(.defaultAction).disabled(error != nil)
      }
    }.padding(20).frame(width: 400)
  }
  func save(_ key: String?) {
    guard GlobalShortcuts.shared.apply(choice.id, key) else {
      registrationError = "The system could not register this shortcut. Try a different key."
      return
    }
    ws.shortcutOverrides[choice.id] = key
    AppPresence.shared.syncShortcuts(ws)
    dismiss()
  }
}

extension Preferences {
  var shortcutMenu: some View {
    Menu {
      Button("Open Configuration File") { ws.perform("config.edit") }
      Button("Copy Configuration Path") { ws.perform("client.config.copy_path") }
      Button("Reload Configuration") { ws.perform("config.reload") }
      Divider()
      Button("Copy Shortcuts as Lua") {
        let lua = ShortcutMap(saved: ws.shortcutOverrides, lua: []).export
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lua, forType: .string)
      }.disabled(ws.shortcutOverrides.isEmpty)
      Button("Reset All Shortcuts…") { confirmShortcutReset = true }.disabled(
        ws.shortcutOverrides.isEmpty)
    } label: {
      Image(systemName: "ellipsis").frame(width: 36, height: 36).background(
        .primary.opacity(0.09), in: Circle())
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(.primary).frame(
      width: 36, height: 36
    ).background(.primary.opacity(0.085), in: Circle()).accessibilityLabel(
      "Configuration"
    )
    .confirmationDialog("Reset all recorded shortcuts?", isPresented: $confirmShortcutReset) {
      Button("Reset Shortcuts", role: .destructive) {
        GlobalShortcuts.shared.load([:])
        ws.shortcutOverrides = [:]
        AppPresence.shared.syncShortcuts(ws)
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Your Lua bindings will be kept.")
    }
  }
  private func group(_ item: Choice) -> String {
    let name = item.id
    if GlobalShortcuts.actions.contains(name) { return "Global" }
    if name.hasPrefix("client.window.") || name == "pane.close" { return "Window" }
    if name.hasPrefix("client.tab.") { return "Tabs" }
    if name.hasPrefix("client.setting.") { return "Settings" }
    if name.hasPrefix("session.") { return "Sessions" }
    if name.hasPrefix("pane.") { return "Panes" }
    if name.hasPrefix("client.host.") { return "Remote Hosts" }
    return name.hasPrefix("client.") || name.hasPrefix("config.") ? "App" : "Actions"
  }
  private func shortcutRow(_ item: Choice, key: String) -> some View {
    HStack {
      Text(item.title).lineLimit(1).help(item.id)
      Spacer()
      Button {
        editing = item
      } label: {
        Text(key.isEmpty ? "Record Shortcut" : pretty(key))
          .font(.system(size: 12.5, weight: key.isEmpty ? .regular : .semibold))
          .foregroundStyle(key.isEmpty ? .secondary : .primary)
          .frame(width: 160, height: 24)
          .background(
            .primary.opacity(key.isEmpty ? 0.06 : 0.14), in: RoundedRectangle(cornerRadius: 5))
      }.buttonStyle(.plain).accessibilityLabel("Edit shortcut for " + item.title)
        .accessibilityValue(pretty(key))
    }.frame(minHeight: 38)
  }
  private func entries(_ items: [(Choice, String)], in title: String) -> [(Choice, String)] {
    let shown = items.filter { group($0.0) == title }
    guard title == "Window" else { return shown }
    let order = [
      "client.window.new", "client.window.close", "client.window.fullscreen.toggle", "pane.close",
    ]
    return shown.sorted {
      (order.firstIndex(of: $0.0.id) ?? 10) < (order.firstIndex(of: $1.0.id) ?? 10)
    }
  }
  var shortcutEditor: some View {
    let bindings = ws.shortcuts.shortcuts
    let keys = ws.choices().map { item in
      return (item, bindings[item.id] ?? "")
    }.filter { item, key in
      shortcutQuery.isEmpty
        || [item.title, item.id, key, pretty(key)].joined(separator: " ")
          .localizedCaseInsensitiveContains(shortcutQuery)
    }
    let groups = [
      "Global", "Window", "App", "Sessions", "Tabs", "Panes", "Remote Hosts", "Actions", "Settings",
    ]
    return VStack(spacing: 0) {
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Filter Shortcuts…", text: $shortcutQuery).textFieldStyle(.plain)
        if !shortcutQuery.isEmpty {
          Button {
            shortcutQuery = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.buttonStyle(.plain)
        }
      }.padding(.horizontal, 10).frame(height: 28).background(.primary.opacity(0.07), in: Capsule())
        .padding(.top, 12).padding(.horizontal, 20)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 32) {
          Text(
            "Recorded shortcuts take precedence over init.lua. Search for a key such as cmd+k to see its action."
          )
          .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 10)
          ForEach(groups, id: \.self) { title in
            let rows = entries(keys, in: title)
            if !rows.isEmpty {
              VStack(alignment: .leading, spacing: 8) {
                card(title) {
                  ForEach(rows.indices, id: \.self) { i in
                    if i > 0 { Divider() }
                    shortcutRow(rows[i].0, key: rows[i].1)
                  }
                }
                if title == "Global" {
                  Text("Use these shortcuts from any app while Saurus is running.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 10)
                }
              }
            }
          }
          if keys.isEmpty { ContentUnavailableView.search(text: shortcutQuery) }
        }.padding(.horizontal, 20).padding(.vertical, 16)
      }
    }.sheet(item: $editing) { choice in ShortcutSheet(ws: ws, choice: choice) }
  }
}
