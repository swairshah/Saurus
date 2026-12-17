import SwiftUI

extension Workspace {
  // These actions require a key event or an active copy buffer. Keep them
  // searchable in Settings without adding inert entries to the palette.
  func shortcutChoices() -> [Choice] {
    var rows = choices(forShortcuts: true)
    let forward = "client.key.forward"
    rows.append(Choice(id: forward, title: "Send Key to Server",
                       keywords: ActionSearch.terms(forward, label: ""), run: {}))
    rows += CopyShortcut.all.map { item in
      Choice(id: item.id, title: item.title, detail: "Copy Mode",
             keywords: ActionSearch.terms(item.action, label: item.title), run: {})
    }
    return rows
  }
}

struct ShortcutMap {
  var saved: [String: String]
  var lua: Set<String>
  var edits = [ShortcutEdit]()
  var applied = [ShortcutEdit: ShortcutBindings.Binding]()
  var hostPrefix: String?
  var isEmpty: Bool { saved.isEmpty && edits.isEmpty }
  func origin(_ id: String, key: String) -> String {
    if saved[id] == key
      || applied.keys.contains(where: {
        $0.action == id && $0.replacement == key
      })
    {
      return "Settings"
    }
    let path = CopyShortcut.byID[id] == nil ? key : "copy/" + key
    return lua.contains(path) ? "init.lua" : "Built-in"
  }

  func unavailable(choices: [Choice]) -> [String] {
    let known = Set(choices.map(\.id))
    var missing = Set(saved.keys).subtracting(known)
    for edit in edits where !known.contains(edit.action) || applied[edit] == nil {
      missing.insert(edit.action)
    }
    return missing.sorted()
  }
  func shadowsLua(_ key: String) -> Bool {
    lua.contains { $0 == key || $0.hasPrefix(key + ">") || key.hasPrefix($0 + ">") }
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
    func literal(_ value: Any) -> String {
      if let s = value as? String { return quote(s) }
      if let n = value as? NSNumber {
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        return n.stringValue
      }
      if let fields = value as? Object {
        let pairs = fields.keys.sorted().map { "[\(quote($0))] = \(literal(fields[$0]!))" }
        return "{ " + pairs.joined(separator: ", ") + " }"
      }
      if let array = value as? [Any] {
        return "{ " + array.map(literal).joined(separator: ", ") + " }"
      }
      return "nil"
    }
    let recorded = saved.keys.sorted().compactMap { id -> String? in
      guard let raw = saved[id], let key = ShortcutSequence.parse(raw)?.chord else { return nil }
      // A remote action belongs to one configured Mac connection. Exporting
      // its synthetic ID would create an invalid or misdirected local action.
      if id.hasPrefix("host:") {
        let action = String(id.split(separator: ":").last ?? "")
        return "-- Record \(quote(key)) for remote action \(quote(action)) in Saurus Settings."
      }
      if let item = CopyShortcut.byID[id] {
        let original = item.keys[0]
        let unbind =
          original == key ? "" : "rex.unbind(\(quote("copy/" + original)), \(quote(item.action)))\n"
        let fields = item.args.keys.sorted().compactMap { name -> String? in
          switch item.args[name] {
          case let text as String: return name + " = " + quote(text)
          case let flag as Bool: return name + " = " + String(flag)
          case let digit as Int: return name + " = " + String(digit)
          default: return nil
          }
        }
        let args = fields.isEmpty ? "" : ", { " + fields.joined(separator: ", ") + " }"
        return unbind + "rex.bind(\(quote("copy/" + key)), \(quote(item.action))\(args))"
      }
      let original = commands.first(where: { $0.id == id })?.key ?? ""
      let unbind =
        original.isEmpty || original == key ? "" : "rex.unbind(\(quote(original)), \(quote(id)))\n"
      let note =
        GlobalShortcuts.actions.contains(id)
        ? "-- Use Saurus Settings to make this shortcut available from other apps.\n" : ""
      return note + unbind + "rex.bind(\(quote(key)), \(quote(id)))"
    }
    var removals = [String]()
    var replacements = [String]()
    for edit in edits {
      guard let binding = applied[edit] else { continue }
      let id = quote(binding.action)
      removals.append("rex.unbind(\(quote(edit.source.qualified)), \(id))")
      if let key = edit.replacement, let target = ShortcutSequence.parse(key, mode: edit.source.mode) {
        let args = binding.args.isEmpty ? "" : ", " + literal(binding.args)
        replacements.append("rex.bind(\(quote(target.qualified)), \(id)\(args))")
      }
    }
    return (recorded + removals + replacements).joined(separator: "\n")
  }
  func problem(_ key: String, for action: String) -> String? {
    let copy = CopyShortcut.byID[action] != nil
    let scope = copy ? "copy" : ""
    guard let path = ShortcutSequence.parse(key, mode: scope),
      let first = path.keys.first, let stroke = ShortcutStroke(first),
      copy || stroke.modifiers.contains(where: { $0 != "shift" })
    else {
      return "Include Command, Control or Option."
    }
    if path.keys.count > 1 && GlobalShortcuts.actions.contains(action) {
      return "Global shortcuts require a single key combination."
    }
    let key = path.chord
    func conflicts(_ raw: String?) -> Bool {
      guard let raw, let other = ShortcutSequence.parse(raw) else { return false }
      return other.keys.starts(with: path.keys) || path.keys.starts(with: other.keys)
    }
    func removed(_ id: String) -> Bool {
      applied.keys.contains {
        $0.action == id && $0.source == path
      }
    }
    if let other = applied.keys.first(where: {
      $0.source.mode == scope && $0.action != action && conflicts($0.replacement)
    }) {
      return "Assigned to " + (CopyShortcut.byID[other.action]?.title ?? other.action)
    }
    if [
      "cmd+q", "cmd+h", "cmd+m", "cmd+c", "cmd+v", "cmd+x", "cmd+a", "cmd+z", "cmd+space",
      "cmd+tab",
    ].contains(first) {
      return "This shortcut is reserved by macOS or the Edit menu."
    }
    // Two host-specific assignments never compete on different hosts.
    if let other = saved.first(where: { id, value in
      if let hostPrefix, action.hasPrefix(hostPrefix), id.hasPrefix("host:"),
        !id.hasPrefix(hostPrefix) { return false }
      return (CopyShortcut.byID[id] != nil) == copy && id != action && conflicts(value)
    }) {
      return "Assigned to " + (CopyShortcut.byID[other.key]?.title ?? other.key)
    }
    if copy {
      if let other = CopyShortcut.byKey[key], other.id != action, !removed(other.id),
        key != other.keys.first || saved[other.id] == nil
      {
        return "Assigned to " + other.title
      }
      let enter = "pane.copy_mode.enter"
      if key == (saved[enter] ?? commands.first { $0.id == enter }?.key) {
        return "Assigned to Enter Copy Mode"
      }
      return nil
    }
    if let item = commands.first(where: {
      $0.id != action && $0.key == key && saved[$0.id] == nil && !removed($0.id)
    }) {
      return "Assigned to " + item.title
    }
    if let alias = ShortcutBindings.aliases[key], alias != action, !removed(alias) {
      return "Assigned to " + (commands.first { $0.id == alias }?.title ?? alias)
    }
    if ShortcutBindings.defaultCommand(key) == "client.tab.goto" && action != "client.tab.goto" {
      return "Assigned to switching tabs"
    }
    return nil
  }
}

private struct KeyCapture: NSViewRepresentable {
  var value: String
  var record: (String) -> Void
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
      if event.isFunctionChord { return false }
      if window?.firstResponder === self, event.type == .keyDown,
        event.modifierFlags.contains(.command)
      {
        if !event.isARepeat { record?(keyName(event)) }
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
      if event.isFunctionChord || ["escape", "enter", "tab"].contains(keyName(event)) {
        super.keyDown(with: event)
      } else if !event.isARepeat {
        record?(keyName(event))
      }
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
  }
  func makeNSView(context: Context) -> Receiver { Receiver() }
  func updateNSView(_ view: Receiver, context: Context) {
    view.setAccessibilityValue(ShortcutStroke.spoken(value))
    view.record = record
  }
}

struct ShortcutSheet: View {
  @ObservedObject var ws: Workspace
  let choice: Choice
  @Environment(\.dismiss) var dismiss
  @State private var current: String?
  @State private var recording = ShortcutSequence()
  @State private var recordSequence = false
  private var candidate: String { recording.chord }
  @State private var registrationError = ""

  init(ws: Workspace, choice: Choice, preferring key: String? = nil) {
    self.ws = ws
    self.choice = choice
    _current = State(initialValue: key?.nonempty ?? ws.shortcuts.keys(for: choice.id).first)
  }

  var body: some View {
    let bindings = ws.shortcuts
    let check = ws.recordedShortcuts
    let keys = bindings.keys(for: choice.id)
    let changes = ws.shortcutEdits.filter { $0.action == choice.id }
    let copy = CopyShortcut.byID[choice.id] != nil
    let error =
      candidate != current && keys.contains(candidate)
      ? "This action already uses that shortcut." : check.problem(candidate, for: choice.id)
    let needsMore = recordSequence && recording.keys.count < 2
    let help = if let message = registrationError.nonempty {
      message
    } else if needsMore {
      "Press two or more keys in order, then click Save."
    } else if candidate.isEmpty {
      copy ? "Press a key or shortcut for copy mode." : "Include Command, Control or Option."
    } else if let error {
      error
    } else if check.shadowsLua(copy ? "copy/" + candidate : candidate) {
      "This shortcut will override init.lua."
    } else if recordSequence, let first = recording.keys.first,
      let item = commands.first(where: { $0.key == first && $0.id != choice.id }),
      bindings.keys(for: item.id).contains(first), !copy
    {
      "This will replace \(pretty(first)) for \(item.title)."
    } else {
      "Ready to use"
    }
    VStack(alignment: .leading, spacing: 14) {
      Label(choice.title, systemImage: "keyboard").font(.headline).lineLimit(2)
      if !keys.isEmpty || !changes.isEmpty {
        ScrollView {
          VStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
              HStack(spacing: 10) {
                Button {
                  current = key
                  recording = ShortcutSequence()
                  registrationError = ""
                } label: {
                  HStack(spacing: 10) {
                    Image(systemName: current == key ? "checkmark.circle.fill" : "circle")
                      .foregroundStyle(current == key ? Color.accentColor : Color.secondary)
                    Text(pretty(key)).fontWeight(.medium)
                    Spacer()
                    Text(check.origin(choice.id, key: key)).font(.callout).foregroundStyle(
                      .secondary)
                  }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                  .accessibilityLabel("Change " + ShortcutStroke.spoken(key))
                  .accessibilityAddTraits(current == key ? .isSelected : [])
                Button {
                  save(key, as: nil)
                } label: {
                  Image(systemName: "minus.circle").frame(width: 20, height: 20)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                  .help("Remove " + pretty(key))
                  .accessibilityLabel("Remove " + ShortcutStroke.spoken(key))
              }.padding(.horizontal, 10).frame(height: 34)
                .background(
                  current == key ? Color.accentColor.opacity(0.12) : .clear,
                  in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(changes, id: \.self) { edit in
              HStack(spacing: 8) {
                let original = pretty(edit.source.chord)
                if check.applied[edit] == nil {
                  Label(original + " unavailable", systemImage: "exclamationmark.triangle")
                } else if let replacement = edit.replacement {
                  Text(original + " → " + pretty(replacement))
                } else {
                  Text(original + " removed")
                }
                Spacer()
                Button("Reset") { reset(edit) }
                  .accessibilityLabel("Reset " + ShortcutStroke.spoken(edit.source.chord))
              }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10).frame(
                height: 30)
            }
          }
        }.frame(height: CGFloat(min(168, keys.count * 38 + changes.count * 34)))
      }
      if !GlobalShortcuts.actions.contains(choice.id) {
        HStack {
          Toggle("Record sequence", isOn: $recordSequence)
            .onChange(of: recordSequence) { _, _ in recording = ShortcutSequence() }
          Spacer()
          if recordSequence {
            Button("Clear") { recording = ShortcutSequence() }.disabled(recording.isEmpty)
          }
        }
      }
      Text(candidate.isEmpty ? "Press a shortcut" : pretty(candidate)).font(.title3)
        .frame(maxWidth: .infinity, minHeight: 48)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
          KeyCapture(value: candidate) { key in
            let prefix = recordSequence ? recording : ShortcutSequence()
            recording = prefix.appending(ShortcutStroke.normalize(key))
          }.accessibilityLabel("Record shortcut").id(recordSequence).id(current)
        }
      Text(help).foregroundStyle(.secondary).font(.callout)
      HStack {
        if ws.shortcutOverrides[choice.id] != nil || !changes.isEmpty {
          Button("Restore Default") { reset(nil) }
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") { save(current, as: candidate) }.keyboardShortcut(.defaultAction)
          .disabled(candidate.isEmpty || error != nil || needsMore)
      }
    }.padding(20).frame(width: 420)
      .onChange(of: candidate) { _, _ in registrationError = "" }
  }

  private func reset(_ edit: ShortcutEdit?) {
    ws.resetShortcut(choice.id, only: edit)
    AppPresence.shared.syncShortcuts(ws)
    dismiss()
  }

  private func save(_ key: String?, as next: String?) {
    if let error = ws.changeShortcut(choice.id, from: key, to: next) {
      registrationError = error
      return
    }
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
        let lua = ws.recordedShortcuts.export
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lua, forType: .string)
      }.disabled(ws.recordedShortcuts.isEmpty)
      Button("Reset All Shortcuts…") { confirmShortcutReset = true }.disabled(
        ws.recordedShortcuts.isEmpty)
    } label: {
      Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium))
        .frame(width: 36, height: 36).contentShape(Circle())
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(.primary).frame(
      width: 36, height: 36
    ).background(ws.chrome, in: Circle())
      .overlay(
        Circle().strokeBorder(.primary.opacity(0.10), lineWidth: 0.7).allowsHitTesting(false)
      )
      .accessibilityLabel("Configuration")
      .help("Open your configuration, copy shortcuts as Lua or reset recorded shortcuts.")
      .confirmationDialog("Reset all recorded shortcuts?", isPresented: $confirmShortcutReset) {
        Button("Reset Shortcuts", role: .destructive) {
          GlobalShortcuts.shared.load([:])
          ws.shortcutOverrides = [:]
          ws.shortcutEdits = []
          AppPresence.shared.syncShortcuts(ws)
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Your Lua bindings will be kept.")
      }
  }
  private func group(_ item: Choice) -> String {
    let name = item.id
    if CopyShortcut.byID[name] != nil { return "Copy Mode" }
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
    let title = item.id == "pane.close" ? "Close" : item.title
    return HStack {
      Text(title).lineLimit(1).help(
        ActionSearch.byName[item.id]?.help.map { $0 + "\n" + item.id } ?? item.id)
      Spacer()
      if !key.isEmpty {
        let origin = ws.recordedShortcuts.origin(item.id, key: key)
        if origin != "Built-in" {
          Text(origin).font(.caption).foregroundStyle(.secondary)
        }
      }
      Button {
        editingKey = key
        editing = item
      } label: {
        Text(key.isEmpty ? "Record Shortcut" : pretty(key))
          .font(.system(size: 12.5, weight: key.isEmpty ? .regular : .semibold))
          .foregroundStyle(key.isEmpty ? .secondary : .primary)
          .lineLimit(1).minimumScaleFactor(0.8)
          .frame(width: 160, height: 24)
          .background(
            .primary.opacity(key.isEmpty ? 0.06 : 0.14), in: RoundedRectangle(cornerRadius: 5))
      }.buttonStyle(.plain)
        .accessibilityLabel(
          (key.isEmpty ? "Record a shortcut for " : "Change the shortcut for ") + title
        )
        .accessibilityValue(ShortcutStroke.spoken(key))
        .help(
          key.isEmpty
            ? "Click to record a shortcut."
            : ws.recordedShortcuts.origin(item.id, key: key) + " · Change or remove this shortcut.")
    }.frame(minHeight: 38)
  }
  private func entries(_ items: [(Choice, String)], in title: String) -> [(Choice, String)] {
    let shown = items.filter { group($0.0) == title }
    let order: [String]
    switch title {
    case "Window":
      order = [
        "client.window.new", "client.window.close", "client.window.fullscreen.toggle", "pane.close",
      ]
    case "App":
      order = [
        "client.palette.toggle", "client.settings", "client.diagnostics", "client.onboarding",
        "client.permissions", "client.version.copy", "client.debug.copy", "client.pair_device",
        "client.update.accept", "client.update.accept_when_idle",
      ]
    default: return shown
    }
    return shown.sorted {
      (order.firstIndex(of: $0.0.id) ?? order.count)
        < (order.firstIndex(of: $1.0.id) ?? order.count)
    }
  }
  @ViewBuilder private var hostShortcutPicker: some View {
    let host = ws.host
    let matches = ws.matchingHostShortcuts
    let selected = ws.hostPreferences.hostShortcuts(host)
    let names = matches.union(selected).sorted()
    if host !== ws.local && !names.isEmpty {
      card("Lua Shortcuts") {
        HStack {
          Text("Run on \(host.label)").lineLimit(1).truncationMode(.middle)
          Spacer()
          Menu {
            Button("Select All Matching Actions") {
              ws.updateHostShortcuts(selected.union(matches), on: host)
            }.disabled(matches.isSubset(of: selected))
            Button("Clear Selection") { ws.updateHostShortcuts([], on: host) }
              .disabled(selected.isEmpty)
            Divider()
            ForEach(names, id: \.self) { name in
              let title = ws.local.config.object("actions").object(name).text("title").nonempty ?? name
              let keys = ws.shortcuts.keys(for: name).map(pretty).joined(separator: ", ")
              let detail = matches.contains(name) ? keys : "Unavailable"
              Toggle(title + "  ·  " + detail, isOn: Binding(
                get: { selected.contains(name) },
                set: { enabled in
                  var next = ws.hostPreferences.hostShortcuts(host)
                  if enabled { next.insert(name) } else { next.remove(name) }
                  ws.updateHostShortcuts(next, on: host)
                }))
            }
          } label: {
            Text(selected.isEmpty ? "Choose Actions…" : "\(selected.count) Selected")
          }.fixedSize()
        }.frame(minHeight: 32)
        Text("When this host is active, send the selected shortcuts and their arguments to its matching Lua actions. Keep editing the keys on this Mac.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 6)
      }
    }
  }

  var shortcutEditor: some View {
    let bindings = ws.shortcuts
    let query = ShortcutFilter(shortcutQuery)
    let actions = ws.shortcutChoices()
    let recorded = ws.recordedShortcuts
    let unavailable = recorded.unavailable(choices: actions).filter { id in
      query.query.isEmpty || id.localizedCaseInsensitiveContains(query.query)
        || query.matches(recorded.saved[id] ?? "")
        || recorded.edits.contains {
          $0.action == id && (query.matches($0.source.chord) || query.matches($0.replacement ?? ""))
        }
    }
    let keys = actions.compactMap { item in
      bindings.matchingKey(query, for: item).map { (item, $0) }
    }
    let groups = [
      "Global", "Window", "App", "Sessions", "Tabs", "Panes", "Copy Mode", "Remote Hosts",
      "Actions", "Settings",
    ]
    return VStack(spacing: 0) {
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Filter Shortcuts…", text: $shortcutQuery).textFieldStyle(.plain)
          .focused($filteringShortcuts)
          .accessibilityLabel("Filter Shortcuts")
          .background(
            Button("") { filteringShortcuts = true }
              .keyboardShortcut("f", modifiers: [.command, .shift])
              .opacity(0).accessibilityHidden(true))
        if !shortcutQuery.isEmpty {
          Button {
            shortcutQuery = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.buttonStyle(.plain)
        }
      }.padding(.horizontal, 10).frame(height: 28).background(ws.chrome, in: Capsule())
        .overlay(
          Capsule().strokeBorder(.primary.opacity(0.13), lineWidth: 0.7).allowsHitTesting(false)
        )
        .padding(.top, 12).padding(.horizontal, 20)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 32) {
          Text(
            "Shortcuts recorded here override your Lua configuration. Search for a key such as cmd+k to see what it does."
          )
          .font(.system(size: 11)).lineSpacing(1.5).foregroundStyle(.secondary).padding(
            .horizontal, 10)
          if shortcutQuery.isEmpty { hostShortcutPicker }
          if !unavailable.isEmpty {
            card("Unavailable Shortcuts") {
              ForEach(unavailable, id: \.self) { id in
                HStack {
                  Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                  VStack(alignment: .leading) {
                    Text(id).lineLimit(1).truncationMode(.middle)
                    Text(
                      id.hasPrefix("host:")
                        ? "This host’s action is unavailable here."
                        : "The original action or shortcut is unavailable."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Button("Reset") {
                    if actions.contains(where: { $0.id == id }) {
                      ws.shortcutEdits.removeAll { $0.action == id && bindings.applied[$0] == nil }
                    } else {
                      ws.resetShortcut(id)
                    }
                    AppPresence.shared.syncShortcuts(ws)
                  }
                }.frame(minHeight: 38)
              }
            }
          }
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
                  Text("These shortcuts work from any app, even when Saurus is in the background.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 10)
                } else if title == "Copy Mode" {
                  Text(
                    "These shortcuts work only in copy mode. You can assign a single key without modifiers."
                  )
                  .font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 10)
                }
              }
            }
          }
          if keys.isEmpty && unavailable.isEmpty {
            ContentUnavailableView.search(text: shortcutQuery)
          }
        }.padding(.horizontal, 20).padding(.vertical, 16)
      }
    }.sheet(item: $editing) { choice in
      ShortcutSheet(ws: ws, choice: choice, preferring: editingKey)
    }
  }
}
