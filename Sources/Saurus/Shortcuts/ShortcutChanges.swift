import Foundation

extension Workspace {
  var recordedShortcuts: ShortcutMap {
    let current = shortcuts
    return ShortcutMap(
      saved: shortcutOverrides, lua: current.luaKeys, edits: shortcutEdits, applied: current.applied,
      hostPrefix: host === local ? nil : "host:\(host.id):"
    )
  }

  // The recorder calls syncShortcuts only after the edit succeeds. Keep global
  // registration transactional so a rejected hot key preserves the old one.
  func changeShortcut(_ id: String, from key: String?, to candidate: String?) -> String? {
    let next = candidate?.nonempty.map { ShortcutSequence.parse($0)?.chord ?? $0 }
    let bindings = shortcuts
    guard shortcutAvailable(id) else { return "This action is no longer available." }
    if let key, !bindings.keys(for: id).contains(key) {
      return "This shortcut changed. Reopen the recorder to see the current keys."
    }
    if key == next { return nil }
    if let next, bindings.keys(for: id).contains(next) {
      return "This action already uses that shortcut."
    }
    if let next, let error = recordedShortcuts.problem(next, for: id) { return error }
    let global =
      GlobalShortcuts.actions.contains(id) && (key == nil || shortcutOverrides[id] == key)
    if global, !GlobalShortcuts.shared.apply(id, next) {
      return "The system could not register this shortcut. Try a different key."
    }
    if global || (key != nil && shortcutOverrides[id] == key) {
      // This includes settings recorded before per-key editing was available.
      shortcutOverrides[id] = next
      return nil
    }
    let existing = shortcutEdits.first {
      $0.action == id && $0.replacement == key && bindings.applied[$0] != nil
    }
    guard let source = existing?.source ?? key.map({ bindings.path(for: id, key: $0) }) else {
      shortcutOverrides[id] = next
      return nil
    }
    var changes = shortcutEdits.filter { $0.action != id || $0.source != source }
    if next != source.chord {
      changes.append(ShortcutEdit(action: id, source: source, replacement: next))
    }
    shortcutEdits = changes
    return nil
  }

  func resetShortcut(_ id: String, only change: ShortcutEdit? = nil) {
    if let change {
      shortcutEdits.removeAll { $0 == change }
    } else {
      _ = GlobalShortcuts.shared.apply(id, nil)
      shortcutOverrides[id] = nil
      shortcutEdits.removeAll { $0.action == id }
    }
  }
}
