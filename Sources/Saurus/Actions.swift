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
  Command("session.switch", "Switch Session…", "cmd+k", "rectangle.stack"),
  Command("session.rename", "Rename Session…", "", "pencil"),
  Command("session.close", "Close Session", "", "xmark"),
  Command("session.next", "Next Session"), Command("session.previous", "Previous Session"),
  Command("session.collapse_others", "Collapse Other Sessions", "", "chevron.right.2"),
  Command("session.undo_close", "Reopen Closed Pane or Tab", "shift+cmd+t", "arrow.uturn.backward"),
  Command("session.refresh", "Refresh Session", "cmd+r", "arrow.clockwise"),
  Command("client.tab.new", "New Tab", "cmd+t", "plus"),
  Command("client.tab.close", "Close Tab", "alt+cmd+w", "xmark"),
  Command("client.tab.next", "Next Tab", "shift+cmd+]", "chevron.down"),
  Command("client.tab.previous", "Previous Tab", "shift+cmd+[", "chevron.up"),
  Command("client.tab.rename", "Rename Tab…", "", "pencil"),
  Command("client.tab.move.backward", "Move Tab Up", "ctrl+shift+up", "arrow.up"),
  Command("client.tab.move.forward", "Move Tab Down", "ctrl+shift+down", "arrow.down"),
  Command("client.tab.move_to_next_session", "Move Tab to Next Session"),
  Command("client.tab.move_to_previous_session", "Move Tab to Previous Session"),
  Command("pane.go_to", "Go to Pane…", "cmd+p", "square.grid.2x2"),
  Command("pane.split.auto", "Split Pane", "cmd+enter", "rectangle.split.2x1"),
  Command("pane.focus_next", "Focus Next Pane", "cmd+]", "arrow.right"),
  Command("pane.focus_previous", "Focus Previous Pane", "cmd+[", "arrow.left"),
  Command("pane.float", "Float Pane", "alt+cmd+enter", "rectangle.on.rectangle"),
  Command("pane.new_floating", "New Floating Pane", "", "plus.rectangle.on.rectangle"),
  Command("pane.minimize_floating", "Minimize Floating Pane", "alt+cmd+m", "minus"),
  Command(
    "pane.minimize_all_floating", "Minimize All Floating Panes", "alt+shift+cmd+enter",
    "minus.rectangle"),
  Command("pane.zoom", "Toggle Pane Zoom", "shift+cmd+enter", "arrow.up.left.and.arrow.down.right"),
  Command("pane.balance", "Balance Panes", "", "rectangle.split.2x1"),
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
    "client.sidebar.filter.focus", "Filter Tabs", "alt+cmd+f", "line.3.horizontal.decrease.circle"),
  Command(
    "client.tab_style.toggle", "Toggle Tab Style", "shift+cmd+s", "rectangle.topthird.inset.filled"),
  Command("client.host.add", "Add Remote Host…", "", "globe"),
  Command("client.host.switch", "Switch Host…", "", "desktopcomputer"),
  Command(
    "client.window.fullscreen.toggle", "Toggle Full Screen", "ctrl+cmd+f",
    "arrow.up.left.and.arrow.down.right"),
  Command("client.settings", "Settings…", "cmd+,", "gearshape"),
  Command("client.diagnostics", "Server Diagnostics", "shift+cmd+,", "stethoscope"),
  Command("config.edit", "Open Configuration File", "", "curlybraces"),
  Command("config.reload", "Reload Configuration", "ctrl+shift+cmd+r", "arrow.clockwise"),
  Command("canvas.toggle", "Toggle Terminal Canvas", "shift+cmd+o", "square.grid.3x3"),
]
let commands: [Command] =
  baseCommands + directions() + workspaceCommands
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
  let keys: [UInt16: String] = [
    21: "4", 22: "6", 41: ";", 36: "enter", 76: "enter", 53: "escape", 48: "tab", 49: "space",
    51: "backspace", 123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end",
    116: "pageup", 121: "pagedown", 24: "=", 27: "-", 44: "/", 30: "]", 33: "[", 43: ",", 47: ".",
  ]
  let k = keys[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased() ?? ""
  let mods: [(NSEvent.ModifierFlags, String)] = [
    (.control, "ctrl"), (.option, "alt"), (.shift, "shift"), (.command, "cmd"),
  ]
  return (mods.compactMap { event.modifierFlags.contains($0.0) ? $0.1 : nil } + [k]).joined(
    separator: "+")
}
func pretty(_ key: String) -> String {
  let symbols = [
    "cmd": "⌘", "alt": "⌥", "ctrl": "⌃", "shift": "⇧", "down": "↓", "up": "↑", "left": "←",
    "right": "→", "enter": "↩", "escape": "⎋",
  ]
  return key.components(separatedBy: "+").map { symbols[$0] ?? $0.uppercased() }.joined()
}

extension Workspace {
  func handle(_ event: NSEvent) -> Bool {
    let key = keyName(event)
    if palette != nil {
      let action = local.config.object("bindings").object(key).text("action")
      if ["client.list.next", "client.list.previous"].contains(action) {
        perform(action)
        return true
      }
      if key == "escape" || key == "shift+cmd+p" {
        dismiss()
        return true
      }
      return false
    }
    if copyBuffer != nil && copyKey(key, characters: event.characters ?? "") { return true }
    if key == "escape" {
      if isQuick && !search && !filtering && modes.isEmpty {
        window?.orderOut(nil)
        return true
      }
      if canvas {
        perform("canvas.toggle")
        return true
      }
      if search {
        search = false
        _ = surface?.performBindingAction("end_search")
        focus()
        return true
      }
      if filtering {
        filtering = false
        filter = ""
        focus()
        return true
      }
      if !sequence.isEmpty {
        sequence = ""
        return true
      }
      if !modes.isEmpty {
        modes.removeLast()
        return true
      }
    }
    if (filtering || search) && !event.modifierFlags.contains(.command) { return false }
    let table = local.config.object("bindings")
    let chord = sequence.isEmpty ? key : sequence + ">" + key
    let mode = modes.last?.0
    let inMode = mode.map { $0 + "/" + chord } ?? chord
    for name in Set([inMode, chord]).sorted(by: { $0.count > $1.count }) {
      if table.keys.contains(where: { $0.hasPrefix(name + ">") }) {
        performSequence(chord)
        return true
      }
      if let binding = table[name] as? Object {
        sequence = ""
        let action = binding.text("action")
        if action.isEmpty {
          if let target = binding.text("target").nonempty,
            commands.first(where: { $0.key == key })?.id != target
          {
            continue
          }
          if name == inMode && mode != nil { return true }
          return event.modifierFlags.contains(.command)
        }
        if modes.last?.1 == true { modes.removeLast() }
        if action.hasPrefix("__key_") {
          let prefix = chord.components(separatedBy: ">").dropLast()
          var params: Object = [
            "origin": "key", "action": action,
            "args": ["keybinding": key, "prefix": Array(prefix)] as Object,
          ]
          if host === local {
            params["session_id"] = host.session?.id
            params["block_id"] = block?.id
          }
          let view = surface?.attachedPlatformView
          local.call("client.action", params) { [weak self, weak view] response in
            guard let self, response["result"] as? Bool != true, self.window?.isKeyWindow == true,
              let view, self.surface?.attachedPlatformView === view
            else { return }
            if self.defaultKey(key, event) { return }
            if event.modifierFlags.contains(.command) {
              _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
            } else {
              view.keyDown(with: event)
            }
          }
        } else {
          if event.isARepeat && local.config.object("actions")[action] != nil
            && local.config.object("actions").object(action)["repeats"] as? Bool != true
          {
            return true
          }
          perform(action, binding.object("args"))
        }
        return true
      }
      if let mode, local.config.object("modes").object(mode)["exclusive"] as? Bool == true {
        return true
      }
    }
    sequence = ""
    return defaultKey(key, event)
  }
  private func defaultKey(_ key: String, _ event: NSEvent) -> Bool {
    if key.hasPrefix("cmd+"), let n = Int(key.dropFirst(4)), n > 0 {
      perform("client.tab.goto", ["index": n])
      return true
    }
    if let command = commands.first(where: { $0.key == key }) {
      perform(command.id)
      return true
    }
    if let alias = [
      "cmd+d": "pane.split.right", "shift+cmd+d": "pane.split.down", "ctrl+tab": "client.tab.next",
      "ctrl+shift+tab": "client.tab.previous", "shift+cmd+=": "client.font.increase",
    ][key] {
      perform(alias)
      return true
    }
    if canvas { return !event.modifierFlags.contains(.command) }
    return false
  }
  func choices() -> [Choice] {
    var items = commands.map { c in
      Choice(
        id: c.id, title: c.title,
        detail: c.id.components(separatedBy: ".").first?.capitalized ?? "", icon: c.icon,
        keywords: c.id, shortcut: pretty(c.key), run: { [weak self] in self?.perform(c.id) })
    }
    items += preferences.map { p in
      Choice(
        id: p.action, title: p.title, detail: p.group, icon: "slider.horizontal.3",
        keywords: p.action, run: { [weak self] in self?.change(p, [:]) })
    }
    let bindings = local.config.object("bindings").values.compactMap { $0 as? Object }
    for (key, v) in local.config.object("actions") {
      guard let a = v as? Object else { continue }
      let shortcut = bindings.first { $0.text("action") == key }?.text("key") ?? ""
      items.insert(
        Choice(
          id: key, title: a.text("title"), detail: a.text("category"), icon: "curlybraces",
          keywords: a.text("keywords") + " " + a.text("description"), shortcut: pretty(shortcut),
          run: { [weak self] in self?.perform(key) }), at: 0)
    }
    return items
  }
  func navigation(_ kind: String) {
    var items = [Choice]()
    for h in hosts {
      if kind == "hosts" {
        items.append(
          Choice(
            id: h.id, title: h.label, detail: h.status, icon: "desktopcomputer",
            run: {
              self.host = h
              self.refresh()
            }))
        continue
      }
      for s in h.sessions {
        if kind == "session" {
          items.append(
            Choice(
              id: s.id, title: s.label, detail: h.label, icon: "rectangle.stack",
              run: {
                if let t = s.tab { self.select(h, t) } else { self.newTab(h, s) }
              }))
        } else {
          for t in s.tabs {
            for b in t.blocks {
              items.append(
                Choice(
                  id: b.id, title: b.name + " " + b.path, detail: s.label,
                  keywords: h.label + " " + t.name, run: { self.select(h, t, block: b.id) }))
            }
          }
        }
      }
    }
    palette = Palette(
      title: kind == "session" ? "Switch Session" : kind == "hosts" ? "Switch Host" : "Go to Pane",
      choices: items)
  }
  func perform(_ name: String, _ a: Object = [:]) {
    if name.hasPrefix("client.setting.notifications.activity.status_") {
      setActivity(String(name.split(separator: "_").last ?? ""), a)
      return
    }
    if extraCommand(name, a) { return }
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
    func rename(_ title: String, _ value: String, _ method: String, _ target: Object) {
      let save: (String) -> Void = { text in
        h.call(method, target.merging(["label": text]) { _, v in v })
      }
      if let label {
        save(label)
      } else {
        input(title, value: value, confirm: "Rename", accept: save)
      }
    }
    switch name {
    case "client.palette.toggle":
      if palette != nil {
        dismiss()
      } else {
        palette = Palette(title: "Search commands…", choices: choices())
      }
    case "session.new", "session.new.on_host": newSession(h, label ?? "")
    case "session.switch": navigation("session")
    case "session.select":
      for remote in hosts {
        if let session = remote.sessions.first(where: { $0.id == sid }),
          let tab = session.tabs.first(where: { $0.id == a.text("window_id") }) ?? session.tab
        {
          select(remote, tab, block: a.text("block_id").nonempty)
          return
        }
      }
      show("Session is unavailable on connected hosts.")
    case "session.next", "session.previous":
      if let s, let i = h.sessions.firstIndex(where: { $0.id == s.id }) {
        let next = h.sessions[
          (i + (name == "session.next" ? 1 : -1) + h.sessions.count) % h.sessions.count]
        if let t = next.tab { select(h, t) }
      }
    case "session.rename":
      rename("Rename Session", s?.label ?? "", "session.set_label", ["session_id": sid])
    case "session.close": h.call("session.destroy", ["session_id": sid, "undo": true])
    case "session.collapse": collapsed.insert(sid)
    case "session.expand": collapsed.remove(sid)
    case "session.collapse_others":
      collapsed = Set(hosts.flatMap(\.sessions).map(\.id).filter { $0 != sid })
    case "session.undo_close": h.call("client.undo_close")
    case "session.refresh": h.call("saurus.state") { self.receive($0, h) }
    case "client.tab.new":
      if let s { newTab(h, s, cwd: a.text("cwd").nonempty) } else { newSession(h) }
    case "client.tab.close":
      h.call(
        "session.close_window", ["window_id": wid, "undo": true, "keep_session": keepsEmptySession])
    case "client.tab.rename":
      rename("Rename Tab", w?.label ?? "", "session.set_window_label", ["window_id": wid])
    case "client.tab.next", "client.tab.previous":
      h.call(
        "session.focus_" + dir + "_window", ["session_id": sid, "window_id": wid, "wrap": true])
    case "client.tab.goto":
      if let n = a["index"] as? Int, let tabs = s?.tabs, !tabs.isEmpty, n >= 1,
        n <= tabs.count || n == 9
      {
        select(h, tabs[n == 9 ? tabs.count - 1 : n - 1])
      }
    case "client.tab.move.backward", "client.tab.move.forward":
      if let i = s?.tabs.firstIndex(where: { $0.id == wid }) {
        h.call("session.move_window", ["window_id": wid, "index": i + (dir == "forward" ? 1 : -1)])
      }
    case "client.tab.move_to_next_session", "client.tab.move_to_previous_session":
      if let i = h.sessions.firstIndex(where: { $0.id == sid }), h.sessions.count > 1 {
        let dest = h.sessions[
          (i + (name.contains("next") ? 1 : -1) + h.sessions.count) % h.sessions.count]
        h.call(
          "session.transfer_window", ["window_id": wid, "to_session_id": dest.id, "focus": true])
      }
    case "pane.split.auto":
      let frame = surface?.attachedPlatformView?.bounds ?? .zero
      perform(frame.width > frame.height ? "pane.split.right" : "pane.split.down")
    case "pane.split", "pane.split.left", "pane.split.right", "pane.split.up", "pane.split.down":
      if dir == "auto" {
        perform("pane.split.auto")
        return
      }
      h.call(
        "session.new_split",
        [
          "anchor_id": key, "direction": horizontalSplit ? "horizontal" : "vertical",
          "side": sign < 0 ? "before" : "after", "focus": true, "ratio": a["ratio"] ?? 0.5,
          "layout": ["block": ["options": ["shell": option("terminal.shell.command")]]],
        ]
      ) { [weak self] _ in
        if self?.enabled("interface.splits_focus.autobalance") == true {
          self?.perform("pane.balance")
        }
      }
    case "pane.focus", "pane.focus.left", "pane.focus.right", "pane.focus.up", "pane.focus.down":
      h.call(
        "session.focus_direction", ["block_id": key, "direction": dir, "wrap": a["wrap"] ?? false])
    case "pane.focus_next", "pane.focus_previous":
      h.call(
        name.contains("next") ? "session.focus_next_pane" : "session.focus_previous_pane",
        ["wrap": true])
    case "pane.move", "pane.move.left", "pane.move.right", "pane.move.up", "pane.move.down":
      h.call("session.swap_blocks", ["block_id": key, "toward": dir])
    case "pane.resize":
      h.call(
        "session.resize_pane",
        [
          "block_id": key, "direction": horizontalSplit ? "horizontal" : "vertical",
          "delta": sign * ((a["amount"] as? Double) ?? 5) / 100,
        ])
    case "pane.balance":
      for layer in w?.layers ?? [] { balance(h, layer.layout, layer.blocks.first?.id ?? key) }
    case "pane.float", "pane.new_floating":
      let create = name == "pane.new_floating" || w?.blocks.count == 1
      h.call(
        create ? "session.new_layer" : "session.float_block", ["block_id": key, "focus": true])
    case "pane.minimize_floating", "pane.minimize_all_floating":
      for layer in w?.layers ?? []
      where layer.floating
        && (name.contains("all") || layer.blocks.contains(where: { $0.id == key }))
      {
        h.call("session.set_layer_state", ["layer_id": layer.id, "minimized": true])
      }
    case "pane.zoom": h.call("session.zoom_block", ["block_id": key])
    case "pane.close", "client.close":
      if !key.isEmpty {
        h.call("block.close", ["block_id": key, "undo": true, "keep_session": keepsEmptySession])
      } else {
        window?.performClose(nil)
      }
    case "pane.rename":
      rename("Rename Pane", b?.label ?? "", "session.set_block_label", ["block_id": key])
    case "pane.copy_id":
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(key, forType: .string)
    case "pane.paste": binding("paste_from_clipboard")
    case "pane.copy": binding("copy_to_clipboard")
    case "pane.select_all": binding("select_all")
    case "pane.go_to": navigation("pane")
    case "pane.go_to_directory", "pane.insert_path":
      let chooser = NSOpenPanel()
      chooser.canChooseDirectories = true
      chooser.canChooseFiles = name == "pane.insert_path"
      if chooser.runModal() == .OK, let path = chooser.url?.path {
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        h.terminal(
          "write", ["data": name == "pane.insert_path" ? quoted : "cd -- " + quoted + "\r"])
      }
    case "client.mode.enter": modes.append((a.text("name"), a["once"] as? Bool ?? false))
    case "client.mode.exit": if !modes.isEmpty { modes.removeLast() }
    case "client.mode.exit_all": modes = []
    case "client.navigate.back": h.call("focus_history.reverse")
    case "client.find.open": search = true
    case "client.find.next", "client.find.previous": binding("navigate_search:" + dir)
    case "client.prompt.previous", "client.prompt.next":
      binding("jump_to_prompt:" + (dir == "next" ? "1" : "-1"))
    case "client.scroll.top", "client.scroll.bottom": binding("scroll_to_" + dir)
    case "client.scroll.page_up", "client.scroll.page_down": binding("scroll_" + dir)
    case "client.scroll.lines": binding("scroll_page_lines:" + String(a["count"] as? Int ?? 1))
    case "client.font.increase", "client.font.decrease", "client.font.reset":
      size = dir == "reset" ? 22 : min(72, max(7, size + (dir == "increase" ? 1 : -1)))
      updateAppearance()
    case "client.sidebar.toggle": showSidebar(!sidebar)
    case "client.list.next": paletteStep += 1
    case "client.list.previous": paletteStep -= 1
    case "client.sidebar.activity.toggle":
      sidebar = true
      activity.toggle()
    case "client.sidebar.filter.focus":
      sidebar = true
      filtering = true
    case "client.tab_style.toggle":
      horizontal.toggle()
      UserDefaults.standard.set(horizontal, forKey: "horizontal")
    case "client.host.add":
      input("SSH host, user@host, or https://host", confirm: "Connect") { address in
        self.local.call("hosts.put", ["label": address, "address": address])
      }
    case "client.host.switch": navigation("hosts")
    case "client.window.fullscreen.toggle": window?.toggleFullScreen(nil)
    case "client.settings": SettingsPanel.show(self)
    case "client.diagnostics":
      h.call("server.status") { data in
        let alert = NSAlert()
        alert.messageText = "Saurus Server • " + h.label
        alert.informativeText = data.keys.sorted().map { "\($0)    \(data[$0]!)" }.joined(
          separator: "\n")
        alert.runModal()
      }
    case "config.edit":
      let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
        ".config/saurus/init.lua")
      try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if !FileManager.default.fileExists(atPath: url.path) {
        try? "-- Saurus configuration\n".write(to: url, atomically: true, encoding: .utf8)
      }
      NSWorkspace.shared.open(
        [url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
        configuration: NSWorkspace.OpenConfiguration())
    case "config.reload":
      local.call("server.config_reload") { _ in self.show("Configuration reloaded") }
    case "canvas.toggle":
      canvas.toggle()
      if !canvas { focus() }
    default:
      var params: Object = ["action": name, "args": a]
      if host === local {
        params["session_id"] = sid
        params["block_id"] = key
      }
      local.call("client.action", params)
    }
  }
  func balance(_ h: Host, _ node: Object, _ key: String) {
    guard let split = node.text("split_id").nonempty else { return }
    h.call("session.resize_pane", ["block_id": key, "split_id": split, "ratio": 0.5])
    balance(h, node.object("before"), key)
    balance(h, node.object("after"), key)
  }
}
