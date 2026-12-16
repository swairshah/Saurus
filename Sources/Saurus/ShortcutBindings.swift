import AppKit

struct ShortcutSequence: Hashable {
  var mode = ""
  var keys = [String]()
  var isEmpty: Bool { keys.isEmpty }
  func appending(_ key: String) -> Self {
    Self(mode: mode, keys: keys + [key])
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
  private var exclusive = Set<String>()
  private(set) var shortcuts = [String: String]()
  private var alternatives = [String: [String]]()
  private(set) var luaKeys = Set<String>()
  static let directoryKey = "shift+cmd+g"
  // Find Previous and Go to Directory share a key in different contexts.
  // A targeted removal only hides one of them. An unconditional removal
  // or replacement still affects both through the normal graph.
  private var hiddenDefaults = Set<String>()
  static let aliases = [
    "cmd+d": "pane.split.right", "shift+cmd+d": "pane.split.down", "ctrl+tab": "client.tab.next",
    "ctrl+shift+tab": "client.tab.previous", "shift+cmd+=": "client.font.increase",
  ]
  static func defaultCommand(_ key: String, searching: Bool = false) -> String? {
    if key == directoryKey { return searching ? "client.find.previous" : "pane.go_to_directory" }
    if key.hasPrefix("cmd+"), let n = Int(key.dropFirst(4)), (1...9).contains(n) {
      return "client.tab.goto"
    }
    return commands.first(where: { $0.key == key })?.id ?? aliases[key]
  }
  init(config: Object, overrides: [String: String]) {
    var definitions = [ShortcutSequence: [Binding]]()
    var blocked = Set<ShortcutSequence>()
    var order = 0
    for (key, item) in CopyShortcut.byKey {
      definitions[ShortcutSequence(mode: "copy", keys: [key])] = [
        Binding(action: item.action, args: item.args, order: -1)
      ]
    }
    for (mode, value) in config.object("modes") {
      if (value as? Object)?["exclusive"] as? Bool == true { exclusive.insert(mode) }
    }
    var steps = config.rows("key_steps")
    if steps.isEmpty {
      // Older servers only send a dictionary containing the final binding.
      let rows = config.object("bindings")
      steps = rows.keys.sorted().map { name in
        let row = rows.object(name)
        var path = name
        var mode = ""
        if let split = name.firstIndex(of: "/"),
          name[..<split] == "copy" || config.object("modes")[String(name[..<split])] != nil
        {
          mode = String(name[..<split])
          path = String(name[name.index(after: split)...])
        }
        return [
          "op": row.text("action").isEmpty ? "remove" : "bind",
          "keys": path.components(separatedBy: ">"), "mode": mode,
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
        if let raw = overrides[id]?.nonempty {
          order += 1
          let target = ShortcutSequence(mode: "copy", keys: [ShortcutStroke.normalize(raw)])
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
      if let key = overrides[id]?.nonempty {
        order += 1
        definitions[ShortcutSequence(keys: [ShortcutStroke.normalize(key)]), default: []].append(
          Binding(action: id, args: [:], order: order))
      }
    }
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
    for (key, action) in Self.aliases where graph[ShortcutSequence()]?[key] == nil {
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
      shortcuts[item.id] = path.keys.joined(separator: ">")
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
          shortcuts[binding.action] = path.keys.joined(separator: ">")
        }
        break
      }
    }
  }

  func matchingKey(_ filter: ShortcutFilter, for item: Choice) -> String? {
    let key = shortcuts[item.id] ?? ""
    if filter.query.isEmpty { return key }
    if filter.matches(key) { return key }
    if let hit = alternatives[item.id]?.first(where: filter.matches) { return hit }
    if CopyShortcut.byID[item.id] != nil,
      item.detail.localizedCaseInsensitiveContains(filter.query)
        || item.keywords.localizedCaseInsensitiveContains(filter.query)
    { return key }
    return item.title.localizedCaseInsensitiveContains(filter.query)
      || item.id.localizedCaseInsensitiveContains(filter.query) ? key : nil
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
    searching: Bool = false
  )
    -> Match
  {
    let logical =
      key == "escape" || key.hasSuffix("+escape") ? String(key.dropLast(6)) + "esc" : key
    if !sequence.isEmpty {
      if logical == "esc" { return .cancel }
      return find(logical, physical, in: sequence) ?? .cancel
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
  // Remote actions are choices on the current host only. Their saved keys
  // must release the local binding when the host changes or the action goes away.
  var shortcuts: ShortcutBindings {
    let visible = shortcutOverrides.filter { id, _ in
      !id.hasPrefix("host:") || remoteAction(id) != nil
    }
    return local.keyboard(overrides: visible)
  }

  func shortcutHelp(_ title: String, _ action: String) -> String {
    guard let key = shortcuts.shortcuts[action]?.nonempty else { return title }
    return title + " (" + pretty(key) + ")"
  }

  func remoteAction(_ id: String) -> String? {
    guard host !== local, host.connected else { return nil }
    let prefix = "host:\(host.id):"
    guard id.hasPrefix(prefix) else { return nil }
    let action = String(id.dropFirst(prefix.count))
    return host.config.object("actions")[action] is Object ? action : nil
  }

  func performRemoteAction(_ id: String, origin: String, args: Object = [:]) {
    guard let action = remoteAction(id) else { return }
    var params: Object = ["origin": origin, "action": action, "args": args]
    if let sid = host.session?.id {
      params["session_id"] = sid
      params["block_id"] = block?.id
    }
    host.call("client.action", params)
  }
}
