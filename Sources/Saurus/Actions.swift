import AppKit
import SwiftUI

struct Command {
  let id, title, key, icon: String
  init(_ id: String, _ title: String, _ key: String = "", _ icon: String = "terminal") {
    self.id = id
    self.title = title
    self.key = key
    self.icon = icon
  }
}
let baseCommands: [Command] = [
  Command("client.palette.toggle", "Command Palette…", "shift+cmd+p", "command"),
  Command("session.new", "New Session", "cmd+n", "rectangle.stack.badge.plus"),
  Command("session.switch", "Change Session…", "cmd+k", "rectangle.stack"),
  Command("session.rename", "Rename Session…", "", "pencil"),
  Command("session.close", "Close Session", "", "xmark"),
  Command("session.next", "Next Session"), Command("session.previous", "Previous Session"),
  Command("session.collapse_others", "Collapse Other Sessions", "", "chevron.right.2"),
  Command("session.undo_close", "Reopen Closed Pane or Tab", "shift+cmd+t", "arrow.uturn.backward"),
  Command("session.refresh", "Refresh Sessions", "cmd+r", "arrow.clockwise"),
  Command("client.tab.new", "New Tab", "cmd+t", "plus"),
  Command("client.tab.close", "Close Tab", "alt+cmd+w", "xmark"),
  Command("client.tab.next", "Show Next Tab", "shift+cmd+]", "chevron.down"),
  Command("client.tab.previous", "Show Previous Tab", "shift+cmd+[", "chevron.up"),
  Command("client.tab.rename", "Rename Tab…", "", "pencil"),
  Command("client.tab.move.backward", "Move Tab Backward", "ctrl+shift+up", "arrow.up"),
  Command("client.tab.move.forward", "Move Tab Forward", "ctrl+shift+down", "arrow.down"),
  Command("client.tab.move_to_next_session", "Move Tab to Next Session"),
  Command("client.tab.move_to_previous_session", "Move Tab to Previous Session"),
  Command("pane.go_to", "Go to Pane…", "cmd+p", "square.grid.2x2"),
  Command("pane.split.auto", "Split Pane", "cmd+enter", "rectangle.split.2x1"),
  Command("pane.focus_next", "Focus Next Pane", "cmd+]", "arrow.right"),
  Command("pane.focus_previous", "Focus Previous Pane", "cmd+[", "arrow.left"),
  Command("pane.float", "Float Pane", "alt+cmd+enter", "rectangle.on.rectangle"),
  Command("pane.new_floating", "New Floating Pane", "", "plus.rectangle.on.rectangle"),
  Command("pane.minimize_floating", "Minimize Floating Window", "alt+cmd+m", "minus"),
  Command(
    "pane.minimize_all_floating", "Minimize All Floating Windows", "alt+shift+cmd+enter",
    "minus.rectangle"),
  Command("pane.zoom", "Zoom Pane", "shift+cmd+enter", "arrow.up.left.and.arrow.down.right"),
  Command("pane.balance", "Balance Splits", "", "rectangle.split.2x1"),
  Command("pane.close", "Close Pane", "cmd+w", "xmark"),
  Command("pane.rename", "Rename Pane…", "", "pencil"),
  Command("pane.copy_mode.enter", "Enter Copy Mode", "shift+cmd+c", "doc.on.doc"),
  Command("pane.copy_id", "Copy Pane ID", "", "doc.on.doc"),
  Command("pane.go_to_directory", "Go to Directory…", "shift+cmd+g", "folder"),
  Command("pane.insert_path", "Insert Path…", "ctrl+cmd+i", "folder"),
  Command("client.navigate.back", "Go Back", "alt+cmd+[", "arrowshape.backward"),
  Command("client.find.open", "Find…", "cmd+f", "magnifyingglass"),
  Command("client.find.next", "Find Next", "cmd+g", "chevron.down"),
  Command("client.find.previous", "Find Previous", "shift+cmd+g", "chevron.up"),
  Command("client.prompt.previous", "Previous Prompt", "cmd+up", "arrow.up"),
  Command("client.prompt.next", "Next Prompt", "cmd+down", "arrow.down"),
  Command("client.scroll.top", "Scroll to Top", "cmd+home"),
  Command("client.scroll.bottom", "Scroll to Bottom", "cmd+end"),
  Command("client.scroll.page_up", "Scroll Page Up", "cmd+pageup"),
  Command("client.scroll.page_down", "Scroll Page Down", "cmd+pagedown"),
  Command("client.font.increase", "Increase Font Size", "cmd+=", "plus.magnifyingglass"),
  Command("client.font.decrease", "Decrease Font Size", "cmd+-", "minus.magnifyingglass"),
  Command("client.font.reset", "Reset Font Size", "cmd+0", "textformat.size"),
  Command("client.sidebar.toggle", "Toggle Sidebar", "cmd+/", "sidebar.left"),
  Command("client.sidebar.activity.toggle", "Toggle Activity", "cmd+.", "waveform.path.ecg"),
  Command(
    "client.sidebar.filter.focus", "Focus Tab Filter", "alt+cmd+f",
    "line.3.horizontal.decrease.circle"),
  Command(
    "client.tab_style.toggle", "Toggle Tab Style", "shift+cmd+s", "rectangle.topthird.inset.filled"),
  Command("client.host.add", "Add Remote Host…", "", "globe"),
  Command("client.host.switch", "Switch Host…", "", "desktopcomputer"),
  Command(
    "client.window.fullscreen.toggle", "Toggle Full Screen", "ctrl+cmd+f",
    "arrow.up.left.and.arrow.down.right"),
  Command("client.settings", "Settings…", "cmd+,", "gearshape"),
  Command("client.diagnostics", "Saurus Diagnostics", "shift+cmd+,", "stethoscope"),
  Command("config.edit", "Open Configuration File", "", "curlybraces"),
  Command("config.reload", "Reload Configuration", "ctrl+shift+cmd+r", "arrow.clockwise"),
  Command("canvas.toggle", "Toggle Terminal Canvas", "shift+cmd+o", "square.grid.3x3"),
]
let commands: [Command] =
  baseCommands + directions() + workspaceCommands + Updates.actions
  + programStates.map {
    Command(
      "client.setting.notifications.activity.status_" + $0, $0.capitalized + " Status Activity", "",
      "bell")
  }
private func directions() -> [Command] {
  var items = [Command]()
  for dir in ["left", "right", "up", "down"] {
    let icons = ["left", "right"].contains(dir) ? "rectangle.split.2x1" : "rectangle.split.1x2"
    items += [
      Command("pane.split." + dir, "Split Pane " + dir.capitalized, "shift+cmd+" + dir, icons),
      Command(
        "pane.focus." + dir, "Focus Pane " + dir.capitalized, "alt+cmd+" + dir, "arrow." + dir),
      Command(
        "pane.move." + dir, "Move Pane " + dir.capitalized, "alt+shift+cmd+" + dir, "arrow." + dir),
    ]
  }
  return items
}
func keyName(_ event: NSEvent) -> String {
  ForwardedKey.logical(event.keyCode, base: ForwardedKey.base(event), flags: event.modifierFlags)
}
func pretty(_ key: String) -> String {
  let symbols = [
    "cmd": "⌘", "alt": "⌥", "ctrl": "⌃", "shift": "⇧", "down": "↓", "up": "↑", "left": "←",
    "right": "→", "enter": "↩", "escape": "⎋", "esc": "⎋", "space": "Space", "tab": "⇥",
    "delete": "⌦", "backspace": "⌫", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
  ]
  if key.contains(">"), let path = ShortcutSequence.parse(key), path.keys.count > 1 {
    return path.keys.map(pretty).joined(separator: " › ")
  }
  if key == "+" { return key }
  if key.hasSuffix("++") { return pretty(String(key.dropLast(2))) + "+" }
  return key.components(separatedBy: "+").map { part in
    if let label = ScriptedKey.positionLabel(part) {
      return symbols[label] ?? (label.count == 1 ? label.uppercased() : label)
    }
    return symbols[part] ?? part.uppercased()
  }.joined()
}

extension Workspace {
  func handle(_ event: NSEvent) -> Bool {
    if pendingClose != nil {
      if !event.isARepeat {
        switch keyName(event) {
        case "escape": cancelClose()
        case "enter": confirmClose()
        default: break
        }
      }
      return true
    }
    if event.isFunctionChord { return false }
    if repeatForwardedKey(event) { return true }
    // A leader, a one-shot mode or a newly opened picker can change how a
    // held key resolves. Keep its repeats out of the new context.
    if event.isARepeat {
      if nonRepeatingPresses.contains(event.keyCode) { return true }
    } else {
      nonRepeatingPresses.remove(event.keyCode)
    }
    // A candidate list owns its navigation, Return and Escape until the
    // input method commits or cancels. A replacement character must also
    // reach the terminal before any binding for its physical key can run.
    let client = (event.window ?? window)?.firstResponder as? NSTextInputClient
    if client?.hasMarkedText() == true { return false }
    if (client != nil || host.terminalLaunch != nil), TerminalInputView.substitutedText(event) != nil {
      return holdForNewTerminal(event)
    }
    let key = keyName(event)
    if key == "escape", let cancel = cancelSidebarDrag {
      cancel()
      return true
    }
    let physical = ForwardedKey.physical(event.keyCode, flags: event.modifierFlags)
    if let listMode {
      let match = shortcuts.resolve(
        key, physical: physical, modes: [], sequence: sequence, list: listMode)
      switch match {
      case .pass: break
      default: return handleShortcut(match, key: key, event: event, inList: true)
      }
    }
    if activityPopup != nil && palette == nil { return handleActivityKey(key, physical: physical) }
    if let picker = palette?.pathPicker {
      switch key {
      case "escape": dismiss()
      case "cmd+up": picker.parent()
      case "tab", "cmd+down": picker.enter()
      case "cmd+enter": picker.current()
      case "shift+cmd+enter" where !picker.inserting: picker.current(newTab: true)
      case "ctrl+j", "ctrl+k":
        if !enabled("interface.keyboard_trackpad.vim_motions") { return false }
        picker.step(key == "ctrl+j" ? 1 : -1)
      default: return false
      }
      return true
    }
    if palette != nil {
      let action = shortcuts.overlayAction(key, physical: physical)
      if let model = palette, model.isCommandList, key == "escape" {
        if !model.text.isEmpty { palette?.text = "" }
        else if let parent = model.sessionPicker?.parent ?? model.hostPicker?.parent ?? model.settingPicker?.parent {
          openCommands(restoring: parent)
        } else { dismiss() }
        return true
      }
      if let model = palette, let picker = model.sessionPicker {
        if action == "session.new", picker.transfer == nil,
          !event.modifierFlags.intersection([.command, .control, .function]).isEmpty {
          if !event.isARepeat, let create = picker.rows(in: self, query: model.text).last, create.isNewSession {
            dismiss(cancel: false)
            create.open(in: self)
          }
          return true
        }
      }
      if key == "escape" || action == "client.palette.toggle" {
        dismiss()
        return true
      }
      if let action, ["client.list.next", "client.list.previous"].contains(action) {
        perform(action)
        return true
      }
      if ["ctrl+n", "ctrl+p", "ctrl+k", "ctrl+j"].contains(key) {
        paletteStep += key == "ctrl+j" || key == "ctrl+n" ? 1 : -1
        return true
      }
      if (palette?.multiple != nil || palette?.editsShortcuts == true) && key == "cmd+enter"
        || (palette?.optionReturn != nil && key == "alt+enter")
      {
        if !event.isARepeat { paletteConfirm += 1 }
        return true
      }
      return false
    }
    if canvas && sequence.isEmpty && modes.isEmpty
      && [
        "cmd+a", "cmd+0", "cmd+=", "shift+cmd+=", "cmd+-", "space", "enter", "tab", "shift+tab",
        "left", "right", "up", "down",
      ].contains(key)
    {
      canvasKeys.send(key)
      return true
    }
    if !canvas && !filtering && !search && modes.isEmpty && sequence.isEmpty
      && block?.onboarding == true,
      let direction = SetupPage.direction(key)
    {
      if !event.isARepeat { setupKeys.send(direction) }
      return true
    }
    if copyBuffer != nil && !search && sequence.isEmpty {
      if shortcuts.overlayAction(key, physical: physical) == "pane.copy_mode.enter" {
        copyCommand("exit")
        return true
      }
      if copyKey(key, characters: event.characters ?? "", physical: physical) { return true }
    }
    if key == "escape" {
      if !sequence.isEmpty {
        endSequence()
        return true
      }
      if isQuick && !search && !filtering && modes.isEmpty {
        window?.orderOut(nil)
        return true
      }
      if canvas {
        perform("canvas.toggle")
        return true
      }
      if search {
        endFind()
        return true
      }
      if filtering {
        endTabFilter()
        return true
      }
      if tabSelection != nil {
        tabSelection = nil
        return true
      }
    }
    if let findPanel, event.window === findPanel {
      // Let the field editor handle clipboard and undo commands locally.
      if ["cmd+a", "cmd+c", "cmd+v", "cmd+x", "cmd+z", "shift+cmd+z"].contains(key) {
        return false
      }
      if key == "enter" || key == "shift+enter" {
        if findPanel.snapshotID != nil {
          findPanel.acceptCopyMatch()
          return true
        }
        perform(key == "enter" ? "client.find.next" : "client.find.previous")
        return true
      }
    }
    if (filtering || search) && !event.modifierFlags.contains(.command) {
      // Keep text editing local to the field, including unmodified letters.
      if search, !event.modifierFlags.intersection([.control, .option]).isEmpty,
        let action = shortcuts.overlayAction(key, physical: physical),
        ["client.find.previous", "client.find.next"].contains(action)
      {
        perform(action)
        return true
      }
      return false
    }
    let resolved = shortcuts.resolve(
      key, physical: physical, modes: copyBuffer != nil && !search ? modes + [("copy", false)] : modes,
      sequence: sequence, searching: search)
    if handleShortcut(resolved, key: key, event: event, inList: false) { return true }
    return holdForNewTerminal(event)
  }

  // The old pane may still be first responder during the first round trip.
  // Replacement text must wait for the same destination as ordinary keys.
  private func holdForNewTerminal(_ event: NSEvent) -> Bool {
    guard let launch = host.terminalLaunch, !canvas, !filtering, !search, copyBuffer == nil,
      palette == nil, activityPopup == nil, !((event.window ?? window)?.firstResponder is NSTextView)
    else { return false }
    return launch.press(event)
  }

  private func handleShortcut(
    _ resolved: ShortcutBindings.Match, key: String, event: NSEvent, inList: Bool
  ) -> Bool {
    switch resolved {
    case .leave:
      modes.removeLast()
      return true
    case .cancel, .blocked:
      endSequence()
      return true
    case .unbound:
      // Normal typing can pass through AppKit and the input method. A Command
      // equivalent can be consumed by a menu or Ghostty before keyDown, so send
      // those directly to the same PTY as a forwarded Lua key.
      guard event.modifierFlags.contains(.command) else { return false }
      guard !search, !filtering, !canvas, copyBuffer == nil, let target = block,
        !target.onboarding, !host.closingBlocks.contains(target.id) else { return false }
      if let window, window.firstResponder !== surface?.attachedPlatformView { return false }
      forwardKey(event, prefix: [])
      return true
    case .pass:
      return defaultKey(key, event)
    case .prefix(let path):
      nonRepeatingPresses.insert(event.keyCode)
      // A prefix stays armed while the user reads the panel. Descending
      // into another prefix also keeps an explicit request for hints.
      sequence = path
      return true
    case .run(let binding, let path):
      let action = path.mode.isEmpty ? shortcutDestination(binding.action) : binding.action
      if action == "client.key_hints.show" {
        nonRepeatingPresses.insert(event.keyCode)
        if !sequence.isEmpty { explicitHints = true }
        return true
      }
      endSequence()
      let remoteName = action.hasPrefix("host:") ? remoteAction(action) : nil
      if action != binding.action && (remoteName == nil || host.bridge == nil) {
        show("\(binding.action) is unavailable on \(host.label)")
        return true
      }
      let metadata = (remoteName == nil ? local : host).config.object("actions")[remoteName ?? action]
        ?? host.config.object("block_actions")[action]
      let repeats = (metadata as? Object).map { $0["repeats"] as? Bool == true }
        ?? (ClientActions.repeatable.contains(action) || !Self.offeredNames.contains(action))
      if !repeats {
        nonRepeatingPresses.insert(event.keyCode)
        if event.isARepeat { return true }
      }
      if !inList && modes.last?.1 == true && action != "client.mode.exit"
        && action != "client.mode.exit_all"
      {
        modes.removeLast()
      }
      let prefix = Array(path.keys.dropLast())
      if action.hasPrefix("__key_") {
        forwardKey(event, prefix: prefix, callback: action)
      } else if remoteName != nil {
        performRemoteAction(action, origin: "key", args: binding.args)
      } else if action == "client.key.forward" {
        forwardKey(event, prefix: prefix)
      } else {
        perform(action, binding.args, origin: "key")
      }
      return true
    }
  }
  private func defaultKey(_ key: String, _ event: NSEvent) -> Bool {
    if key == ShortcutBindings.directoryKey, shortcuts.hidesDefault(key, searching: search) {
      return event.modifierFlags.contains(.command)
    }
    if key != ShortcutBindings.directoryKey,
      let original = commands.first(where: { $0.key == key }), shortcutOverrides[original.id] != nil
    {
      return event.modifierFlags.contains(.command)
    }
    // An embedded terminal can consume the standalone application's Quit
    // key equivalent. Give explicit Lua bindings priority, then quit the Mac
    // client through AppKit while its independent server keeps running.
    if key == "cmd+q" {
      if !event.isARepeat { DispatchQueue.main.async { NSApp.terminate(nil) } }
      return true
    }
    if key.hasPrefix("cmd+"), let n = Int(key.dropFirst(4)), n > 0 {
      if !event.isARepeat { perform("client.tab.goto", ["index": n == 9 ? -1 : n]) }
      return true
    }
    if let action = ShortcutBindings.defaultCommand(key, searching: search) {
      if !ClientActions.repeatable.contains(action) {
        nonRepeatingPresses.insert(event.keyCode)
        if event.isARepeat { return true }
      }
      perform(action)
      return true
    }
    if canvas { return !event.modifierFlags.contains(.command) }
    return false
  }
  func choices(forShortcuts: Bool = false) -> [Choice] {
    var bindings = shortcuts.preferredKeys
    if !forShortcuts {
      for (name, destination) in shortcutDestinations {
        let key = bindings.removeValue(forKey: name)
        if bindings[destination] == nil { bindings[destination] = key }
      }
    }
    var items = commands.map { c in
      Choice(
        id: c.id, title: ActionSearch.byName[c.id]?.title ?? c.title,
        detail: ClientActions.category(c.id), icon: c.icon,
        keywords: ActionSearch.terms(c.id, label: c.title), shortcut: pretty(bindings[c.id] ?? ""),
        run: { [weak self] in self?.perform(c.id) })
    }
    let target = host
    let generation = target.connectionGeneration
    let pane = block?.id
    let blockActions = target.config.object("block_actions")
    for name in blockActions.keys.sorted() {
      guard name.hasPrefix("com.superlogical."),
        forShortcuts || canPerformBlockAction(name) else { continue }
      let action = blockActions.object(name)
      items.append(
        Choice(
          id: name, title: action.text("title"), detail: action.text("category"),
          icon: name.hasSuffix(".reset") ? "arrow.counterclockwise" : "eraser",
          keywords: name + " " + action.text("keywords") + " " + action.text("description"),
          shortcut: pretty(bindings[name] ?? "")
        ) { [weak self, weak target] in
          guard let self, let target, self.host === target,
            target.connectionGeneration == generation, self.block?.id == pane,
            target.config.object("block_actions")[name] != nil else { return }
          self.perform(name)
        })
    }
    items.append(
      Choice(
        id: "plugin.open", title: "Open Block…", detail: "Pane", icon: "puzzlepiece.extension",
        keywords: "plugin creator flavor", shortcut: pretty(bindings["plugin.open"] ?? "")
      ) { [weak self] in self?.openPlugin() })
    items += preferences.map { p in
      Choice(
        id: p.action, title: p.id == SidebarGrid.key ? "Change Sidebar Text Size"
          : ActionSearch.byName[p.action]?.title ?? p.title,
        detail: p.group, icon: "slider.horizontal.3",
        keywords: ActionSearch.terms(p.action, label: p.title), shortcut: pretty(bindings[p.action] ?? ""),
        run: { [weak self] in self?.change(p, [:]) })
    }
    for (key, v) in local.config.object("actions") {
      guard let a = v as? Object else { continue }
      items.insert(
        Choice(
          id: key, title: a.text("title"), detail: a.text("category"), icon: "curlybraces",
          keywords: a.text("keywords") + " " + a.text("description"),
          shortcut: pretty(bindings[key] ?? ""),
          run: { [weak self] in self?.perform(key) }), at: 0)
    }
    if host !== local, host.connected {
      let remote = host
      for (key, v) in remote.config.object("actions") {
        guard let a = v as? Object else { continue }
        let id = "host:\(remote.id):\(key)"
        let generation = remote.connectionGeneration
        items.insert(
          Choice(
            id: id, title: a.text("title").nonempty ?? key,
            detail: remote.label, icon: "server.rack",
            keywords: key + " " + a.text("keywords") + " " + a.text("description"),
            shortcut: pretty(bindings[id] ?? ""),
            run: { [weak self, weak remote] in
              guard let self, let remote, self.host === remote,
                remote.connectionGeneration == generation else { return }
              self.performRemoteAction(id, origin: "palette")
            }), at: 0)
      }
    }
    return items
  }
  func navigation(_ kind: String) {
    let unified = enabled("developer.experimental.new_quick_switcher")
    if kind == "session" && !unified { openSessions(); return }
    var items = [Choice]()
    for h in hosts {
      for s in h.sessions {
        if unified {
          items.append(
            Choice(
              id: s.id, title: s.label, detail: h.label, icon: "rectangle.stack",
              run: {
                if let t = s.tab { self.select(h, t) } else { self.newTab(h, s) }
              }))
        }
        for t in s.tabs {
          for b in t.blocks {
            items.append(
              Choice(
                id: b.id, title: displayTitle(b).text, detail: s.label,
                keywords: h.label + " " + displayTitle(t).name + " " + b.program,
                run: { self.select(h, t, block: b.id) }))
          }
        }
      }
    }
    palette = Palette(
      title: unified ? "Go to Anything" : "Go to Pane",
      choices: items, listMode: unified ? .switcher : nil)
    if unified, let id = palette?.id { appendPrograms(to: id) }
  }
  static let offeredActions: [Object] = {
    let actions = commands.map { ClientActions.descriptor($0.id, $0.title) }
    let settings = preferences.map { ClientActions.descriptor($0.action, $0.title) }
    let contextual = ClientActions.contextual.sorted { $0.key < $1.key }.map {
      ClientActions.descriptor($0.key, $0.value)
    }
    return ActionSearch.ordered(actions + settings + contextual)
  }()

  private static let offeredTitles = Dictionary(
    uniqueKeysWithValues: offeredActions.map { ($0.text("name"), $0.text("title")) })
  private static let offeredNames = offeredTitles.keys

  // Only consume a response to a Lua action we sent to This Mac. A remote
  // host or arbitrary RPC result must never become a window command.
  func handleActionReply(_ reply: Object, from source: Host) {
    guard source === local, source.supportsActionReplies else { return }
    performQueuedActions(reply.rows("client_actions")[...])
  }

  // A command can still fail after validation, e.g. the PTY just exited.
  // In that case a later key must not go to the next available pane.
  private func performClientCommand(_ name: String, _ args: Object, requireKeyWindow: Bool) -> Bool? {
    if name == "pane.send_key" { return sendPaneKey(args) }
    if name == "pane.copy_mode.enter" { return beginCopyMode() }
    return performPaneLayout(name, args)
      ?? performFontZoom(name, requireKeyWindow: requireKeyWindow)
      ?? performSidebarToggle(name)
  }

  private func resumeQueuedActions(_ items: ArraySlice<Object>, generation: UInt64) {
    guard !items.isEmpty, local.connectionGeneration == generation else { return }
    let destination = host
    let connection = destination.connectionGeneration
    let selection = destination.selectionGeneration
    let pane = block?.id
    let session = destination.session?.id
    DispatchQueue.main.async { [weak self, weak destination] in
      guard let self, let destination, local.connectionGeneration == generation,
        host === destination, destination.connectionGeneration == connection,
        destination.selectionGeneration == selection,
        destination.session?.id == session, block?.id == pane
      else { return }
      performQueuedActions(items)
    }
  }

  func performQueuedActions(_ items: ArraySlice<Object>) {
    for (index, item) in items.enumerated() {
      let action = item.text("action")
      let args = item.object("args")
      // Send Key joins the pane's input buffer in order. A subsequent
      // switch would discard that buffer before the new view mounts.
      if action != "pane.send_key", window != nil, let launch = host.terminalLaunch {
        let generation = local.connectionGeneration
        let rest = items.dropFirst(index)
        launch.afterDelivery.append { [weak self] in
          self?.resumeQueuedActions(rest, generation: generation)
        }
        return
      }
      // Do not send unknown names back through the Lua action fallback.
      guard Self.offeredNames.contains(action),
        item["args"] == nil || item["args"] is Object || item["args"] is NSNull,
        ClientActions.accepts(action, args), commandAvailable(action, args: args)
      else {
        show("Cannot run queued action “\(action)”.")
        return
      }
      let generation = local.connectionGeneration
      if performClientSelection(action, args, completion: { [weak self] failure in
        guard let self, local.connectionGeneration == generation else { return }
        if let failure { show(failure.text("message")); return }
        resumeQueuedActions(items.dropFirst(index + 1), generation: generation)
      }) { return }
      if let setting = TerminalFontAction(rawValue: action), let value = args["value"] as? String {
        if let issue = setting.apply(value, to: self) { show(issue); return }
      } else if let applied = performClientCommand(action, args, requireKeyWindow: false)
        ?? performThemeAction(action, args)
      {
        guard applied else {
          show("Cannot run queued action “\(action)”.")
          return
        }
      } else {
        perform(action, args, origin: "api", fromAPI: true)
      }
    }
  }

  func performRequest(_ payload: Object, _ source: Host) {
    let id = payload.text("call_id")
    guard !id.isEmpty else { return }
    func decline(_ code: String, _ message: String) {
      source.call("client.reply", ["call_id": id, "error": ["code": code, "message": message]])
    }
    let action = payload.text("action")
    guard source === local || action == "client.url.open" else {
      return decline("refused", "This host cannot perform that action.")
    }
    // A server dispatches one client action at a time. A later call on
    // this connection supersedes a selection whose caller timed out.
    if source === local, let pending = sessionAction, !pending.id.isEmpty { sessionAction = nil }
    // A Lua shortcut invoked by this window can perform an action on its
    // own connection. An action's origin string alone is not proof of that.
    let requester = payload.object("requester")
    let caller = requester.text("client_id")
    let ownRequest = source === local && !caller.isEmpty && caller == source.controlID
    guard ownRequest || enabled("general.client.remote_control") else {
      return decline(
        "refused", "To allow actions from other clients, turn on Remote Control in Settings → General.")
    }
    guard let title = Self.offeredTitles[action] else {
      return decline("not_supported", "This version of Saurus does not offer that action.")
    }
    var args = payload.object("args")
    for field in ["block_id", "session_id"] {
      if let value = payload.text(field).nonempty { args[field] = value }
    }
    guard ClientActions.accepts(action, args) else {
      if action == TerminalSpacing.setting.action, args["value"] is String {
        return decline("invalid_value", TerminalSpacing.guidance)
      }
      return decline("bad_request", "Invalid or missing arguments for \(action).")
    }
    func unavailable() {
      return decline("not_supported", "\"\(title)\" isn't available here right now.")
    }
    guard commandAvailable(action, args: args) else { return unavailable() }
    let generation = source.connectionGeneration
    let performed: (Any) -> Void = { [weak self, weak source] result in
      guard let source, source.connectionGeneration == generation else { return }
      if !ownRequest { self?.showControlNotice(requester: requester, title: title) }
      source.call("client.reply", ["call_id": id, "result": result])
    }
    if performClientSelection(action, args, id: id, completion: { [weak source] failure in
      guard let source, source.connectionGeneration == generation else { return }
      if let failure {
        source.call("client.reply", ["call_id": id, "error": failure])
      } else {
        performed(NSNull())
      }
    }) { return }
    if action == "client.url.open" {
      let network = requester.object("principal").text("transport") == "https"
      receiveOpen(args.text("url"), from: source, fromNetwork: network) { [weak source] opened in
        guard let source, source.connectionGeneration == generation else { return }
        if opened {
          performed(NSNull())
        } else {
          source.call("client.reply", [
            "call_id": id, "error": ["code": "refused", "message": "The URL was not opened."],
          ])
        }
      }
      return
    }
    if action.hasPrefix("client.update.") {
      if action == "client.update.set_channel", !Updates.shared.phase.canChangeChannel {
        return decline("refused", "An update is in progress.")
      }
      updateAction(action, args) { status in performed(status) }
      return
    }
    if let setting = TerminalFontAction(rawValue: action), let value = args["value"] as? String {
      if let issue = setting.apply(value, to: self) { return decline("invalid_value", issue) }
    } else if let applied = performClientCommand(action, args, requireKeyWindow: true) {
      guard applied else { return unavailable() }
    } else if let applied = performThemeAction(action, args) {
      if !applied {
        if action == "client.theme.change" {
          return decline("not_supported", "\"Change Theme…\" isn't available here right now.")
        }
        let mode = action.contains(".dark.") ? "dark" : "light"
        let value = args.text("value")
        return decline(
          "invalid_value",
          "\"\(value)\" isn't a value \(action) accepts. It takes the name of a \(mode) theme.")
      }
    } else if let setting = preferences.first(where: { $0.action == action }) {
      change(setting, args)
    } else {
      perform(action, args, origin: payload.text("origin").nonempty ?? "api", fromAPI: true)
    }
    performed(NSNull())
  }
  private func canPerformBlockAction(_ name: String) -> Bool {
    guard let block, host.connected, !host.closingBlocks.contains(block.id),
      !block.session.isEmpty, !block.id.isEmpty else { return false }
    return name.hasPrefix(block.creator + ".")
  }

  func perform(_ name: String, _ a: Object = [:], origin: String = "palette", fromAPI: Bool = false)
  {
    // A block method belongs to the focused pane's server. Routing it through
    // the local Lua runtime breaks remote panes and no-argument commands.
    if name.hasPrefix("com.superlogical.") {
      guard let block, canPerformBlockAction(name) else { return }
      var params: Object = [
        "action": name, "origin": origin, "session_id": block.session, "block_id": block.id,
      ]
      if !a.isEmpty { params["args"] = a }
      host.call("client.action", params)
      return
    }
    if name.hasPrefix("client.update.") {
      updateAction(name, a)
      return
    }
    if name.hasPrefix("client.setting.notifications.activity.status_") {
      setActivity(String(name.split(separator: "_").last ?? ""), a)
      return
    }
    if !fromAPI, a.isEmpty, name.hasPrefix("client.tab."), performTabSelection(name) { return }
    if name.hasPrefix("client.scroll.") {
      if copyScroll(name, a) { return }
      host.surfaces[block?.id ?? ""]?.scroller?.reveal()
    }
    if performPaneLayout(name, a) != nil || performFontZoom(name) != nil || extraCommand(name, a) {
      return
    }
    if name.hasPrefix("pane.copy_mode.") {
      copyCommand(String(name.dropFirst("pane.copy_mode.".count)), a)
      return
    }
    let h = host
    let s = h.session
    let w = tab
    let b = block
    let key = a.text("block_id").nonempty ?? b?.id ?? ""
    let sid = a.text("session_id").nonempty ?? s?.id ?? ""
    let wid = a.text("window_id").nonempty ?? w?.id ?? ""
    let dir = a.text("direction").nonempty ?? String(name.split(separator: ".").last ?? "")
    let horizontalSplit = ["right", "left", "horizontal"].contains(dir)
    let sign = ["left", "up", "above"].contains(dir) ? -1.0 : 1.0
    let label = a.text("label").nonempty ?? a.text("name").nonempty
    func binding(_ action: String) { _ = surface?.performBindingAction(action) }
    let renameLabel = a["label"] as? String ?? a["name"] as? String
    if var request = PaneFocusRequest(name, a) {
      // Rex's relative client actions are scoped to the session. Local
      // shortcuts and explicitly addressed actions start at the selected pane.
      if !fromAPI, let w, key == w.focus, h.connected,
        let target = w.paneTarget(
          from: key, action: name, direction: dir, wrap: a["wrap"] as? Bool ?? true,
          pending: h.requestedRatios, pendingBounds: h.pendingLayerBounds.mapValues(\.bounds)),
        h.hasPane(target)
      {
        guard target != key else { return }
        let previous = surface?.attachedPlatformView
        select(h, w, block: target)
        // Leaving a zoom can reveal a split with no native view yet.
        if h.block?.id == target, h.surfaces[target]?.ready == false {
          h.holdTerminalInput(for: target)
        }
        // The next event can already be in AppKit's queue. Move the first
        // responder now if both terminals are mounted in this same window.
        if let window, let previous, window.firstResponder === previous,
          let view = surface?.attachedPlatformView, view.window === window
        {
          window.makeFirstResponder(view)
        }
        return
      }
      if fromAPI && a.text("block_id").isEmpty {
        request.params["session_id"] = sid
      } else {
        request.params["block_id"] = key
      }
      h.call(request.method, request.params)
      return
    }
    switch name {
    case "plugin.open": openPlugin()
    case "client.palette.toggle":
      if palette != nil {
        dismiss()
      } else {
        openCommands()
      }
    case "session.new": newSession(h, label ?? "")
    case "session.switch": navigation("session")
    case "session.select":
      selectSession(a, activate: fromAPI) { [weak self] failure in
        if let failure { self?.show(failure.text("message")) }
      }
    case "session.next", "session.previous":
      let sessions = sidebarSessions(on: h)
      if let s, let i = sessions.firstIndex(where: { $0.id == s.id }) {
        let next = sessions[
          (i + (name == "session.next" ? 1 : -1) + sessions.count) % sessions.count]
        if let t = next.tab { select(h, t) } else { selectEmptySession(h, next) }
      }
    case "session.rename":
      rename(.session(sid), on: h, to: renameLabel)
    case "session.close":
      closeItem(h, session: sid)
    case "session.collapse": collapsed.insert(sid)
    case "session.expand": collapsed.remove(sid)
    case "session.collapse_others":
      collapsed = Set(hosts.flatMap(\.sessions).map(\.id).filter { $0 != sid })
    case "session.undo_close": reopen()
    case "session.refresh":
      for connected in hosts where connected.connected {
        connected.call("saurus.state") { self.receive($0, connected) }
      }
    case "client.tab.new":
      if let s { newTab(h, s, cwd: a.text("cwd").nonempty) } else { newSession(h) }
    case "client.tab.close": closeItem(h, tab: wid)
    case "client.tab.rename":
      rename(.tab(wid), on: h, to: renameLabel)
    case "client.tab.next", "client.tab.previous":
      switchTab(step: name == "client.tab.next" ? 1 : -1)
    case "client.tab.goto":
      if let n = a["index"] as? Int { switchTab(index: n) }
    case "client.tab.move.backward", "client.tab.move.forward":
      stepTab(wid, on: h, forward: name.hasSuffix(".forward"))
    case "client.tab.move_to_next_session", "client.tab.move_to_previous_session":
      let sessions = sidebarSessions(on: h)
      if let source = tabSession(wid, on: h), sessions.count > 1,
        let i = sessions.firstIndex(where: { $0.id == source.id })
      {
        let j = (i + (name.contains("next") ? 1 : -1) + sessions.count) % sessions.count
        transferTab(wid, on: h, to: sessions[j].id)
      }
    case "pane.split.auto":
      let frame = surface?.attachedPlatformView?.bounds ?? .zero
      perform(frame.width > frame.height ? "pane.split.right" : "pane.split.down", a)
    case "pane.split", "pane.split.left", "pane.split.right", "pane.split.up", "pane.split.down":
      if dir == "auto" {
        perform("pane.split.auto", a.filter { $0.key != "direction" })
        return
      }
      let axis = horizontalSplit ? "horizontal" : "vertical"
      let side = sign < 0 ? "before" : "after"
      let ratio = (a["ratio"] as? NSNumber)?.doubleValue ?? 0.5
      guard let layout = terminalLayout(
        on: h, directory: directory(of: key, on: h),
        placement: .split(anchor: key, axis: axis, side: side, ratio: ratio))
      else { return }
      h.openTerminal(
        "session.new_split",
        [
          "anchor_id": key, "direction": axis, "side": side, "focus": true, "ratio": a["ratio"] ?? 0.5,
          "layout": layout,
        ]
      )
    case "pane.balance":
      for layer in w?.layers ?? [] {
        h.applySplitBalance(SplitBalance(layer.layout).changes(pending: h.requestedRatios).moves)
      }
    case "pane.zoom": h.call("session.zoom_block", ["block_id": key])
    case "pane.close", "client.close":
      if !key.isEmpty {
        closeItem(h, pane: key)
      } else if !wid.isEmpty {
        closeItem(h, tab: wid)
      } else {
        window?.performClose(nil)
      }
    case "pane.rename":
      rename(.pane(key), on: h, to: renameLabel)
    case "pane.copy_id":
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(key, forType: .string)
    case "pane.paste":
      if let launch = h.terminalLaunch, a.text("block_id").isEmpty {
        launch.paste()
        return
      }
      if !fromAPI, let view = surface?.attachedPlatformView as? AccessibleTerminal {
        view.paste(nil)
      } else {
        binding("paste_from_clipboard")
      }
    case "pane.copy":
      (surface?.attachedPlatformView as? AccessibleTerminal)?.shine()
      binding("copy_to_clipboard")
    case "pane.select_all":
      binding("select_all")
      if let view = surface?.attachedPlatformView as? AccessibleTerminal {
        view.selectionCorners.update(view)
      }
    case "pane.go_to": navigation("pane")
    case "pane.go_to_directory", "pane.insert_path":
      guard !key.isEmpty else { return }
      palette = Palette(
        title: "Paths",
        pathPicker: PathPicker(self, inserting: name == "pane.insert_path", block: key))
    case "client.mode.enter":
      let mode = a.text("name")
      guard shortcuts.containsMode(mode), modes.last?.0 != mode else { return }
      endSequence()
      modes.append((mode, a["once"] as? Bool ?? false))
    case "client.mode.exit":
      endSequence()
      if !modes.isEmpty { modes.removeLast() }
    case "client.mode.exit_all":
      endSequence()
      modes = []
    case "client.navigate.back": stepThroughPanes(forward: false)
    case "client.find.open": openFind()
    case "client.find.next", "client.find.previous": findPanel?.navigate(previous: dir == "previous")
    case "client.prompt.previous", "client.prompt.next":
      binding("jump_to_prompt:" + (dir == "next" ? "1" : "-1"))
    case "client.scroll.top", "client.scroll.bottom": binding("scroll_to_" + dir)
    case "client.scroll.page_up", "client.scroll.page_down": binding("scroll_" + dir)
    case "client.scroll.lines": binding("scroll_page_lines:" + String(a["count"] as? Int ?? 1))
    case "client.sidebar.toggle": _ = performSidebarToggle(name)
    case "client.list.next", "client.list.previous":
      let delta = name == "client.list.next" ? 1 : -1
      if let picker = palette?.pathPicker {
        picker.step(delta)
      } else if palette == nil && activityPopup != nil {
        stepActivity(delta)
      } else {
        paletteStep += delta
      }
    case "client.sidebar.activity.toggle": toggleActivity()
    case "client.sidebar.filter.focus": focusTabFilter()
    case "client.tab_style.toggle":
      setPreference(ToolbarLayout.setting, horizontal ? lastSidebarSide : "above")
    case "client.host.add":
      hostEditor = HostDraft()
    case "client.window.fullscreen.toggle": window?.toggleFullScreen(nil)
    case "client.settings":
      SettingsPanel.show(self, section: a.text("section").nonempty ?? "General")
    case "client.diagnostics": openDiagnostics?()
    case "config.edit":
      let url = configurationURL
      try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if !FileManager.default.fileExists(atPath: url.path) {
        try? "-- Saurus configuration\n".write(to: url, atomically: true, encoding: .utf8)
      }
      NSWorkspace.shared.open(
        [url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
        configuration: NSWorkspace.OpenConfiguration())
    case "config.reload":
      ConfigurationReload.start(self)
    case "canvas.toggle":
      canvas.toggle()
      if !canvas { focus() }
    default:
      var params: Object = ["action": name, "args": a, "origin": origin]
      actionContext(&params, session: sid, block: key)
      local.call("client.action", params) { [weak self] reply in
        guard let self else { return }
        handleActionReply(reply, from: local)
      }
    }
  }
}
