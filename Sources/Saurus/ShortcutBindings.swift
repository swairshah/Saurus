import AppKit

enum ListShortcutMode: String {
  case switcher, palette, activity
}

struct ShortcutSequence: Hashable, Codable {
  var mode = ""
  var keys = [String]()
  var isEmpty: Bool { keys.isEmpty }
  var chord: String { keys.joined(separator: ">") }
  var qualified: String { mode.isEmpty ? chord : mode + "/" + chord }
  func appending(_ key: String) -> Self {
    Self(mode: mode, keys: keys + [key])
  }

  // Match server/key_syntax.go. A > after a modifier or at the start of
  // a stroke can be the key itself, as in ctrl+>>x or cmd+p>>.
  static func parse(_ chord: String, mode: String = "") -> Self? {
    var keys = [String]()
    var start = chord.startIndex
    for index in chord.indices where chord[index] == ">" {
      let next = chord.index(after: index)
      let part = chord[start..<index].trimmingCharacters(in: .whitespacesAndNewlines)
      if (next == chord.endIndex || chord[next] == ">") &&
        (part.isEmpty || (part.hasSuffix("+") && part != "+" && !part.hasSuffix("++"))) {
        continue
      }
      guard let stroke = ShortcutStroke(part) else { return nil }
      keys.append(stroke.name)
      start = next
    }
    guard let last = ShortcutStroke(String(chord[start...])) else { return nil }
    return Self(mode: mode, keys: keys + [last.name])
  }
}

// Identify the source by its complete path as well as the action. A reload
// may give a different command the same key, or change the action's arguments.
struct ShortcutEdit: Codable, Hashable {
  let action: String
  let source: ShortcutSequence
  let replacement: String?

  static func load(_ defaults: UserDefaults = .standard) -> [Self] {
    guard let data = defaults.data(forKey: "shortcutEdits") else { return [] }
    return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
  }
}

// Compile the ordered server operations once per configuration. Only the
// newest surviving definition at a node decides between an action and a
// prefix. Descendants remain available if a later removal exposes them.
struct ShortcutBindings {
  struct Binding {
    let action: String
    let args: Object
    let order: Int
  }
  enum Match {
    case run(Binding, ShortcutSequence)
    case prefix(ShortcutSequence)
    case leave, cancel, blocked, unbound, pass
  }
  private struct Edge {
    let order: Int
    let match: Match
  }
  private var graph = [ShortcutSequence: [String: Edge]]()
  private var declaredModes: Set<String> = ["copy"]
  private var exclusive = Set<String>()
  func containsMode(_ name: String) -> Bool {
    !name.isEmpty && (declaredModes.contains(name) || graph[ShortcutSequence(mode: name)] != nil)
  }
  private(set) var shortcuts = [String: String]()
  // Preserve declaration order in the editor, but keep a one-stroke
  // shortcut visible in menus and hints when a sequence is added.
  private(set) var preferredKeys = [String: String]()
  private var paletteKeys = [String: String]()
  private var alternatives = [String: [String]]()
  private var paths = [String: ShortcutSequence]()
  private(set) var applied = [ShortcutEdit: Binding]()
  private(set) var luaKeys = Set<String>()
  static let directoryKey = "shift+cmd+g"
  // Find Previous and Go to Directory share a key in different contexts.
  // A targeted removal only hides one of them. An unconditional removal
  // or replacement still affects both through the normal graph.
  private var hiddenDefaults = Set<String>()
  static let aliases = [
    "cmd+d": "pane.split.right", "shift+cmd+d": "pane.split.down", "ctrl+tab": "client.tab.next",
    "ctrl+shift+tab": "client.tab.previous", "shift+cmd+=": "client.font.increase",
    "alt+shift+cmd+n": "session.new.on_host",
  ]
  // A public Rex server returns the surviving bindings, including any
  // defaults it was given. Sending these lets the bridge distinguish a
  // removed default from a key that was never configured.
  static let serverDefaults: [Object] = {
    var rows = [Object]()
    func add(_ key: String, _ action: String, mode: String = "", args: Object = [:]) {
      var row: Object = ["keys": [ShortcutStroke.normalize(key)], "action": action]
      if !mode.isEmpty { row["mode"] = mode }
      if !args.isEmpty { row["args"] = args }
      rows.append(row)
    }
    for item in commands where !item.key.isEmpty { add(item.key, item.id) }
    for (key, action) in aliases.sorted(by: { $0.key < $1.key }) { add(key, action) }
    for n in 1...9 { add("cmd+\(n)", "client.tab.goto", args: ["index": n == 9 ? -1 : n]) }
    for item in CopyShortcut.all {
      for key in item.keys { add(key, item.action, mode: "copy", args: item.args) }
    }
    return rows
  }()
  static func defaultCommand(_ key: String, searching: Bool = false) -> String? {
    if key == directoryKey { return searching ? "client.find.previous" : "pane.go_to_directory" }
    if key.hasPrefix("cmd+"), let n = Int(key.dropFirst(4)), (1...9).contains(n) {
      return "client.tab.goto"
    }
    return commands.first(where: { $0.key == key })?.id ?? aliases[key]
  }
  init(config: Object, overrides: [String: String], edits: [ShortcutEdit] = []) {
    var definitions = [ShortcutSequence: [Binding]]()
    var blocked = Set<ShortcutSequence>()
    var order = 0
    for (key, item) in CopyShortcut.byKey {
      definitions[ShortcutSequence(mode: "copy", keys: [key])] = [
        Binding(action: item.action, args: item.args, order: -1)
      ]
    }
    for (mode, value) in config.object("modes") {
      declaredModes.insert(mode)
      if (value as? Object)?["exclusive"] as? Bool == true { exclusive.insert(mode) }
    }
    var steps = config.rows("key_steps")
    if steps.isEmpty {
      // Older servers only send a dictionary containing the final binding.
      let rows = config.object("bindings")
      steps = rows.keys.sorted().compactMap { name in
        let row = rows.object(name)
        var path = name
        var mode = ""
        if let split = name.firstIndex(of: "/"),
          name[..<split] == "copy" || ListShortcutMode(rawValue: String(name[..<split])) != nil
            || config.object("modes")[String(name[..<split])] != nil
        {
          mode = String(name[..<split])
          path = String(name[name.index(after: split)...])
        }
        guard let sequence = ShortcutSequence.parse(path) else { return nil }
        return [
          "op": row.text("action").isEmpty ? "remove" : "bind",
          "keys": sequence.keys, "mode": mode,
          "action": row.text("action").nonempty ?? row.text("target"), "args": row.object("args"),
        ]
      }
    }
    for row in steps {
      let mode = row.text("mode")
      let op = row.text("op")
      guard ["bind", "remove"].contains(op) else { continue }
      let rawKeys = row["keys"] as? [String] ?? []
      let keys = rawKeys.map(ShortcutStroke.normalize)
      if keys.isEmpty {
        if op == "remove" && !mode.isEmpty {
          definitions = definitions.filter { $0.key.mode != mode }
          blocked = blocked.filter { $0.mode != mode }
        }
        continue
      }
      let path = ShortcutSequence(mode: mode, keys: keys)
      let action = row.text("action")
      if op == "remove" {
        definitions[path]?.removeAll { $0.action == action || action.isEmpty }
        if mode == "copy", keys.count == 1, CopyShortcut.byKey[keys[0]]?.action == action {
          blocked.insert(path)
        } else if mode.isEmpty, keys == [Self.directoryKey], !action.isEmpty {
          hiddenDefaults.insert(action)
        } else if action.isEmpty
          || (mode.isEmpty && keys.count == 1 && Self.defaultCommand(keys[0]) == action)
        {
          blocked.insert(path)
        }
      } else {
        order += 1
        let handler = row["handler"] as? Bool == true
        definitions[path, default: []].append(
          Binding(
            action: handler ? "__key_" + rawKeys.joined(separator: ">") : action,
            args: row.object("args"), order: order))
      }
    }
    for path in blocked {
      definitions[path, default: []].insert(Binding(action: "", args: [:], order: 0), at: 0)
    }
    for (path, bindings) in definitions
    where path.mode.isEmpty && bindings.last?.action.isEmpty == false {
      luaKeys.insert(path.keys.joined(separator: ">"))
    }
    for (path, bindings) in definitions
    where path.mode == "copy" && (bindings.last?.order ?? 0) > 0 {
      luaKeys.insert("copy/" + path.keys.joined(separator: ">"))
    }
    for id in overrides.keys.sorted() {
      if let item = CopyShortcut.byID[id] {
        let path = ShortcutSequence(mode: "copy", keys: [item.keys[0]])
        definitions[path]?.removeAll { $0.order == -1 }
        if let raw = overrides[id], let target = ShortcutSequence.parse(raw, mode: "copy") {
          order += 1
          definitions[target, default: []].append(
            Binding(action: item.action, args: item.args, order: order))
        }
        continue
      }
      if let old = commands.first(where: { $0.id == id })?.key.nonempty {
        let path = ShortcutSequence(keys: [old])
        definitions[path]?.removeAll { $0.action == id }
        if old == Self.directoryKey {
          hiddenDefaults.insert(id)
        } else {
          definitions[path, default: []].insert(Binding(action: "", args: [:], order: 0), at: 0)
        }
      }
      if let key = overrides[id], let target = ShortcutSequence.parse(key) {
        order += 1
        definitions[target, default: []].append(
          Binding(action: id, args: [:], order: order))
      }
    }
    // Apply removals against the original definitions, then insert the new
    // strokes. Moving A to B must not make a later edit of B move A again.
    for edit in edits {
      let path = edit.source
      guard let key = path.keys.first, !key.isEmpty else { continue }
      let action = edit.action
      let original: Binding
      if let bound = definitions[path]?.last {
        guard !bound.action.isEmpty else { continue }
        if path.mode == "copy" {
          guard CopyShortcut.matches(bound)?.id == action else { continue }
        } else {
          guard path.mode.isEmpty, bound.action == action else { continue }
        }
        original = bound
        definitions[path]?.removeAll { $0.action == bound.action }
      } else {
        guard path.mode.isEmpty, path.keys.count == 1, !hiddenDefaults.contains(action),
          Self.defaultCommand(key, searching: action == "client.find.previous") == action
        else { continue }
        original = Binding(action: action, args: [:], order: -1)
      }
      applied[edit] = original
      if path.mode.isEmpty, path.keys.count == 1, key == Self.directoryKey {
        hiddenDefaults.insert(action)
      } else if path.mode == "copy" || (path.keys.count == 1 && Self.defaultCommand(key) == action)
      {
        definitions[path, default: []].insert(Binding(action: "", args: [:], order: 0), at: 0)
      }
    }
    for edit in edits {
      guard let original = applied[edit], let key = edit.replacement,
        let target = ShortcutSequence.parse(key, mode: edit.source.mode) else { continue }
      order += 1
      definitions[target, default: []].append(
        Binding(action: original.action, args: original.args, order: order))
    }
    paletteKeys = Self.paletteLabels(definitions, hiding: hiddenDefaults)
    // A removal suppresses just the corresponding key, never its children.
    let winners = definitions.compactMap { path, bindings in bindings.last.map { (path, $0) } }
      .sorted { $0.1.order < $1.1.order }
    for (path, binding) in winners {
      var scope = ShortcutSequence(mode: path.mode)
      for (index, stroke) in path.keys.enumerated() {
        let child = scope.appending(stroke)
        let match: Match
        if index != path.keys.count - 1 {
          match = .prefix(child)
        } else if binding.action.isEmpty {
          match = path.mode.isEmpty && path.keys.count == 1 ? .unbound : .blocked
        } else {
          match = .run(binding, child)
        }
        graph[scope, default: [:]][stroke] = Edge(order: binding.order, match: match)
        scope = child
      }
    }
    for command in commands where !command.key.isEmpty {
      let visible =
        graph[ShortcutSequence()]?[command.key] == nil
        && (command.key != Self.directoryKey || !hiddenDefaults.contains(command.id))
      shortcuts[command.id] = visible ? command.key : ""
    }
    for (key, action) in Self.aliases.sorted(by: { $0.key < $1.key })
    where graph[ShortcutSequence()]?[key] == nil {
      alternatives[action, default: []].append(key)
    }
    let copyRoot = ShortcutSequence(mode: "copy")
    for item in CopyShortcut.all {
      for key in item.keys {
        guard case .run(let binding, _) = graph[copyRoot]?[key]?.match, binding.order == -1 else {
          continue
        }
        if shortcuts[item.id] == nil {
          shortcuts[item.id] = key
        } else {
          alternatives[item.id, default: []].append(key)
        }
      }
    }
    for (path, binding) in winners where path.mode == "copy" && binding.order > 0 {
      guard let item = CopyShortcut.matches(binding),
        case .run(let current, _) = graph[
          ShortcutSequence(mode: "copy", keys: Array(path.keys.dropLast()))
        ]?[path.keys.last ?? ""]?.match, current.order == binding.order
      else { continue }
      if let previous = shortcuts[item.id] { alternatives[item.id, default: []].append(previous) }
      shortcuts[item.id] = path.chord
      paths[path.qualified] = path
    }
    for (path, binding) in winners where path.mode.isEmpty && !binding.action.isEmpty {
      var parent = ShortcutSequence()
      for stroke in path.keys {
        guard let edge = graph[parent]?[stroke] else { break }
        if case .prefix(let child) = edge.match {
          parent = child
          continue
        }
        if case .run(let current, _) = edge.match, current.order == binding.order {
          if let previous = shortcuts[binding.action]?.nonempty {
            alternatives[binding.action, default: []].append(previous)
          }
          shortcuts[binding.action] = path.chord
          paths[path.qualified] = path
        }
        break
      }
    }
    for (id, choices) in alternatives where shortcuts[id]?.nonempty == nil {
      shortcuts[id] = choices.first
    }
    preferredKeys = shortcuts
    for (id, choices) in alternatives {
      guard let primary = shortcuts[id], path(for: id, key: primary).keys.count > 1 else { continue }
      // Earlier winners are stored in ascending definition order. If all
      // shortcuts are sequences, keep the last one regardless of length.
      if let single = choices.last(where: { path(for: id, key: $0).keys.count == 1 }) {
        preferredKeys[id] = single
      }
    }
  }

  // Rex's palette lists configured shortcuts even when a newer binding or
  // a sequence prefix takes the key. Menus and the recorder need live keys.
  private static func paletteLabels(
    _ definitions: [ShortcutSequence: [Binding]], hiding hidden: Set<String>
  ) -> [String: String] {
    var singles = [String: String]()
    var sequences = [String: String]()
    func removed(_ key: String) -> Bool {
      definitions[ShortcutSequence(keys: [key])]?.first?.action.isEmpty == true
    }
    for command in commands where !command.key.isEmpty && !removed(command.key) {
      if command.key == directoryKey && hidden.contains(command.id) { continue }
      singles[command.id] = command.key
    }
    for (key, id) in aliases where !removed(key) {
      if id == "client.font.increase" && singles[id] != nil { continue }
      singles[id] = key
    }
    let configured = definitions.filter { $0.key.mode.isEmpty }
      .flatMap { path, rows in rows.map { (path, $0) } }
      .sorted { $0.1.order < $1.1.order }
    for (path, binding) in configured where !binding.action.isEmpty {
      if path.keys.count == 1 {
        singles[binding.action] = path.chord
      } else {
        sequences[binding.action] = path.chord
      }
    }
    return singles.merging(sequences) { single, _ in single }
  }

  func paletteKey(for id: String, routes: [String: String] = [:]) -> String? {
    if routes[id] != nil { return nil }
    if let key = paletteKeys[id] ?? displayKey(for: id) { return key }
    guard let original = routes.first(where: { $0.value == id })?.key else { return nil }
    return paletteKeys[original] ?? displayKey(for: original)
  }

  func keys(for id: String) -> [String] {
    let primary = shortcuts[id]?.nonempty.map { [$0] } ?? []
    return (primary + (alternatives[id] ?? [])).reduce(into: []) {
      if !$0.contains($1) { $0.append($1) }
    }
  }

  // Prefer the palette alias only while both defaults are active.
  // A recorded binding or a Lua removal takes precedence.
  func displayKey(for id: String) -> String? {
    guard let primary = preferredKeys[id]?.nonempty else { return nil }
    let alias: String
    switch (id, primary) {
    case ("pane.split.right", "shift+cmd+right"): alias = "cmd+d"
    case ("pane.split.down", "shift+cmd+down"): alias = "shift+cmd+d"
    case ("client.tab.next", "shift+cmd+]"): alias = "ctrl+tab"
    case ("client.tab.previous", "shift+cmd+["): alias = "ctrl+shift+tab"
    case ("session.new.on_host", "alt+cmd+n"): alias = "alt+shift+cmd+n"
    default: return primary
    }
    return alternatives[id]?.contains(alias) == true ? alias : primary
  }

  func path(for id: String, key: String) -> ShortcutSequence {
    let mode = CopyShortcut.byID[id] == nil ? "" : "copy"
    let fallback = ShortcutSequence(mode: mode, keys: [key])
    return paths[fallback.qualified] ?? fallback
  }

  func matchingKey(_ filter: ShortcutFilter, for item: Choice) -> String? {
    let key = shortcuts[item.id] ?? ""
    if filter.query.isEmpty { return preferredKeys[item.id] ?? "" }
    if filter.matches(key) { return key }
    if let hit = alternatives[item.id]?.first(where: filter.matches) { return hit }
    return filter.matches(item) ? key : nil
  }

  private func find(_ key: String, _ physical: String, in scope: ShortcutSequence) -> Match? {
    guard let table = graph[scope] else { return nil }
    let character = table[key]
    if let position = table[physical], position.order > (character?.order ?? -1) {
      return position.match
    }
    return character?.match
  }
  func resolve(
    _ key: String, physical: String, modes: [(String, Bool)], sequence: ShortcutSequence,
    searching: Bool = false, list: ListShortcutMode? = nil
  )
    -> Match
  {
    let logical =
      key == "escape" || key.hasSuffix("+escape") ? String(key.dropLast(6)) + "esc" : key
    if !sequence.isEmpty {
      if logical == "esc" { return .cancel }
      return find(logical, physical, in: sequence) ?? .cancel
    }
    // Only explicit list bindings may intercept text in the filter. A
    // global binding or a mode underneath the list must not take a letter.
    if let list {
      return find(logical, physical, in: ShortcutSequence(mode: list.rawValue)) ?? .pass
    }
    for (mode, _) in modes.reversed() {
      if let match = find(logical, physical, in: ShortcutSequence(mode: mode)) { return match }
      if logical == "esc" { return .leave }
      if exclusive.contains(mode) { return .blocked }
    }
    if let match = find(logical, physical, in: ShortcutSequence()) { return match }
    if hidesDefault(logical, searching: searching) { return .unbound }
    return .pass
  }

  func hidesDefault(_ key: String, searching: Bool) -> Bool {
    guard key == Self.directoryKey, let id = Self.defaultCommand(key, searching: searching)
    else { return false }
    return hiddenDefaults.contains(id)
  }

  func overlayAction(_ key: String, physical: String) -> String? {
    switch resolve(key, physical: physical, modes: [], sequence: ShortcutSequence()) {
    case .run(let binding, _): return binding.action
    case .pass: return Self.defaultCommand(key)
    default: return nil
    }
  }
  func hints(in scope: ShortcutSequence, actions: Object) -> [(String, String)] {
    guard let edges = graph[scope] else { return [] }
    return edges.keys.sorted().compactMap { key in
      switch edges[key]?.match {
      case .prefix: return (key, "More…")
      case .run(let binding, _):
        let name = binding.action
        if name == "client.key_hints.show" { return nil }
        if name.hasPrefix("__key_") { return (key, "Lua Function") }
        let title =
          actions.object(name).text("title").nonempty
          ?? commands.first(where: { $0.id == name })?.title
          ?? ClientActions.contextual[name] ?? name
        return (key, title)
      default: return nil
      }
    }
  }
}

extension Workspace {
  private static let editableActions = Set(
    commands.map(\.id) + preferences.map(\.action) + CopyShortcut.all.map(\.id)
      + ["plugin.open", "client.key.forward"])

  func shortcutAvailable(_ id: String) -> Bool {
    if id.hasPrefix("host:") { return remoteAction(id) != nil }
    return Self.editableActions.contains(id) || local.config.object("actions")[id] != nil
      || host.config.object("block_actions")[id] != nil
  }

  // Remote actions are choices on the current host only. Their saved keys
  // must release the local binding when the host changes or the action goes away.
  var shortcuts: ShortcutBindings {
    let visible = shortcutOverrides.filter { shortcutAvailable($0.key) }
    return local.keyboard(overrides: visible, edits: shortcutEdits)
  }

  func shortcutHelp(_ title: String, _ action: String) -> String {
    guard let key = shortcuts.displayKey(for: action) else { return title }
    return title + " (" + pretty(key) + ")"
  }

  // Resolve the Mac's existing key graph first. A server can never supply
  // keystrokes, override built-ins, or opt another action into this list.
  private func localLuaShortcut(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix("__") && !name.hasPrefix("host:")
      && !name.hasPrefix("client.") && !name.hasPrefix("com.superlogical.")
      && !Self.editableActions.contains(name) && ClientActions.contextual[name] == nil
      && local.config.object("actions")[name] is Object
  }

  var matchingHostShortcuts: Set<String> {
    guard host !== local, host.connected else { return [] }
    let keys = shortcuts
    return Set(host.config.object("actions").keys.filter {
      localLuaShortcut($0) && !keys.keys(for: $0).isEmpty && host.config.object("actions")[$0] is Object
    })
  }

  func updateHostShortcuts(_ names: Set<String>, on target: Host) {
    guard target === host, target !== local else { return }
    // Keep previously chosen names when a plugin is temporarily missing.
    let allowed = matchingHostShortcuts.union(hostPreferences.hostShortcuts(target))
    hostPreferences.setHostShortcuts(names.intersection(allowed), for: target)
    for window in AppPresence.shared.relatedWindows(self) { window.objectWillChange.send() }
  }

  var shortcutDestinations: [String: String] {
    guard host !== local else { return [:] }
    var routes = [String: String]()
    for name in hostPreferences.hostShortcuts(host) where localLuaShortcut(name) {
      routes[name] = "host:\(host.id):\(name)"
    }
    return routes
  }

  func shortcutDestination(_ name: String) -> String {
    guard host !== local, localLuaShortcut(name), hostPreferences.hostShortcuts(host).contains(name)
    else { return name }
    // Keep the target even if the plugin disappeared. Never retry locally.
    return "host:\(host.id):\(name)"
  }

  func remoteAction(_ id: String) -> String? {
    guard host !== local, host.connected else { return nil }
    let prefix = "host:\(host.id):"
    guard id.hasPrefix(prefix) else { return nil }
    let action = String(id.dropFirst(prefix.count))
    return host.config.object("actions")[action] is Object ? action : nil
  }

  func performRemoteAction(_ id: String, origin: String, args: Object = [:]) {
    guard let action = remoteAction(id), let bridge = host.bridge else { return }
    let source = host
    var params: Object = ["origin": origin, "action": action, "args": args]
    if let sid = source.session?.id {
      params["session_id"] = sid
      params["block_id"] = block?.id
    }
    // Each picker has a different call ID. Keep the original request until
    // the Lua action returns, including between a pick and its follow-up.
    let token = UUID().uuidString
    source.pendingHostActions[token] = (action, source.session?.id, block?.id)
    source.routes[token] = { [weak self, weak source] response in
      source?.pendingHostActions[token] = nil
      guard let self, let source else { return }
      if palette?.hostActionToken == token { dismiss(cancel: false) }
      if source.connected, let error = response.object("error").text("message").nonempty {
        show(error)
      }
    }
    bridge.send("client.action", params, id: token)
  }
}
