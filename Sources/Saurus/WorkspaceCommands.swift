import GhosttyTheme
import SwiftUI

let workspaceCommands: [Command] = [
  Command("client.agents.setup", "Set Up Coding Agents…", "", "puzzlepiece.extension"),
  Command("client.quick_look", "Quick Look", "cmd+y", "eye"),
  Command("client.permissions", "Grant System Permissions…", "", "lock.shield"),
  Command("client.server.restart", "Restart Server…", "", "arrow.clockwise"),
  Command("client.host.forward_port", "Forward Port…", "", "network"),
  Command("client.host.close_port_forward", "Close Port Forward…", "", "network.slash"),
  Command("client.theme.import", "Import Theme File…", "", "square.and.arrow.down"),
  Command("client.setting.themes.light.palette", "Light Theme…", "", "sun.max"),
  Command("client.setting.themes.dark.palette", "Dark Theme…", "", "moon"),
  Command("client.onboarding", "Open Onboarding Session…", "", "hand.wave"),
  Command("client.tab.move_to_new_window", "Move Tab to New Window", "", "macwindow.on.rectangle"),
  Command("client.window.new", "New Window", "shift+cmd+n", "macwindow.badge.plus"),
  Command("client.window.close", "Close Window", "shift+cmd+w", "xmark"),
  Command("client.visibility.toggle", "Toggle Visibility", "", "eye"),
  Command("client.quick_terminal.toggle", "Toggle Quick Terminal", "", "terminal"),
  Command("client.version.copy", "Copy Version Info", "", "doc.on.doc"),
  Command("client.debug.copy", "Copy Debug Info", "", "doc.on.doc"),
  Command("client.notice.dismiss", "Dismiss Notification", "shift+cmd+.", "xmark"),
  Command("client.shortcuts.edit", "Edit Keyboard Shortcuts…", "", "keyboard"),
  Command("session.new.on_host", "New Session on Host…", "alt+cmd+n", "plus"),
  Command("session.collapse", "Collapse Session", "", "chevron.right"),
  Command("session.expand", "Expand Session", "", "chevron.down"),
  Command("client.pair_device", "Pair Device with QR Code…", "", "qrcode"),
  Command("client.host.remove", "Remove Host…", "", "minus.circle"),
  Command("client.host.connect", "Connect Host…", "", "network"),
  Command("client.host.disconnect", "Disconnect Host…", "", "network.slash"),
  Command("client.tab.close_others", "Close Other Tabs", "", "xmark"),
  Command("client.tab.mute", "Mute Tab", "", "bell.slash"),
  Command("client.tab.unread", "Mark as Unread", "alt+cmd+u", "envelope.badge"),
  Command("pane.move_to_new_tab", "Move Pane to New Tab", "", "plus.rectangle.on.rectangle"),
  Command("pane.move_to_tab", "Move Pane to Tab…", "", "rectangle.on.rectangle"),
  Command("pane.close_others", "Close Other Panes", "", "xmark"),
  Command("pane.view_activity", "View Pane Activity…", "", "waveform.path.ecg"),
  Command("pane.insert_photo", "Insert Photo…", "", "photo"),
  Command("pane.insert_file", "Insert File…", "", "doc"),
  Command("pane.copy", "Copy", "", "doc.on.doc"),
  Command("pane.paste", "Paste", "", "doc.on.clipboard"),
  Command("pane.select_all", "Select All", "", "selection.pin.in.out"),
  Command("client.navigate.forward", "Go Forward", "alt+cmd+]", "arrowshape.forward"),
  Command("client.key_hints.show", "Show Key Hints", "", "keyboard"),
  Command("client.sidebar.activity.by_session", "Group Activity by Session", "", "rectangle.stack"),
  Command("client.sidebar.activity.by_priority", "Group Activity by Priority", "", "list.number"),
  Command(
    "client.toolbar.reveal", "Reveal Toolbar", "alt+cmd+t", "rectangle.topthird.inset.filled"),
  Command(
    "client.pane_header.reveal", "Reveal Pane Header", "alt+shift+cmd+t",
    "rectangle.topthird.inset.filled"),
  Command("client.theme.change", "Change Theme…", "", "swatchpalette"),
  Command("client.appearance.switch_mode", "Switch Appearance", "", "circle.lefthalf.filled"),
  Command("client.config.copy_path", "Copy Configuration Path", "", "doc.on.doc"),
  Command("client.config.reload", "Reload Server Configuration", "", "arrow.clockwise"),
]
extension Workspace {
  func chooseHost(_ name: String, _ target: String) {
    let list = hosts.filter { name == "session.new.on_host" || $0 !== local }
    func apply(_ h: Host) {
      switch name {
      case "client.host.disconnect": disconnectHost(h)
      case "client.host.connect":
        reconnectHost(h)
        host = h
        refresh()
      case "client.host.remove": confirmRemoveHost(h)
      default: newSession(h)
      }
    }
    if let h = list.first(where: { $0.label == target || $0.id == target }) {
      apply(h)
      return
    }
    if list.isEmpty {
      show("No saved remote hosts.")
      return
    }
    palette = Palette(
      title: "Choose Host",
      choices: list.map { h in
        Choice(
          id: h.id, title: h.label, detail: h.status, icon: "desktopcomputer", run: { apply(h) })
      })
  }
  func extraCommand(_ name: String, _ a: Object) -> Bool {
    let h = host
    let key = a.text("block_id").nonempty ?? block?.id ?? ""
    let wid = a.text("window_id").nonempty ?? tab?.id ?? ""
    if let item = preferences.first(where: { $0.action == name }) {
      change(item, a)
      return true
    }
    func copy(_ text: String) {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
    switch name {
    case "client.setting.terminal.advanced_fonts.thicken":
      perform("client.setting.terminal.advanced_fonts.smoothing", a)
    case "client.agents.setup": SettingsPanel.show(self, section: "Integrations")
    case "client.quick_look": quickLook()
    case "client.server.restart": restartLocal()
    case "client.permissions": showPermissions()
    case "client.host.forward_port": forwardPort(a, manager: .shared)
    case "client.host.close_port_forward": closeForward(manager: .shared)
    case "client.onboarding": welcome()
    case "client.pair_device": showingPairDevice = true
    case "client.window.new": openWorkspaceWindow?(newWindowTarget)
    case "client.tab.move_to_new_window": moveToNewWindow(h, wid)
    case "client.window.close": window?.performClose(nil)
    case "client.visibility.toggle": if NSApp.isActive { NSApp.hide(nil) } else { NSApp.activate() }
    case "client.quick_terminal.toggle": QuickTerminal.toggle(self)
    case "client.version.copy", "client.debug.copy":
      func copyReport(_ remote: ServerBuild?) {
        var value = serverVersion.report
        if let remote { value += "\nRemote server \(remote.details)" }
        if name == "client.debug.copy" {
          value +=
            "\n" + ProcessInfo.processInfo.operatingSystemVersionString
            + "\nHosts \(hosts.count) • Sessions \(h.sessions.count)"
        }
        copy(value)
        show("Copied to clipboard")
      }
      if h !== local && h.connected {
        h.call("server.version") { copyReport(ServerBuild($0)) }
      } else {
        copyReport(nil)
      }
    case "client.notice.dismiss": notice = ""
    case "client.shortcuts.edit": SettingsPanel.show(self, section: "Shortcuts")
    case "client.config.reload": perform("config.reload")
    case "client.config.copy_path":
      local.call(local.statusMethod) { data in copy(data.object("config").text("path")) }
    case "client.url.open": activateLink(a.text("url"))
    case "session.new.on_host", "client.host.connect", "client.host.disconnect",
      "client.host.remove":
      chooseHost(name, a.text("host"))
    case "client.tab.close_others":
      requestClose(h, (h.session?.tabs ?? []).filter { $0.id != wid }.map { .tab($0.id) })
    case "client.tab.mute":
      muteTabs([wid], on: h, muted: a["muted"] as? Bool ?? !isMuted(wid, on: h))
    case "client.tab.unread":
      if let id = a.text("block_id").nonempty {
        markPane(h, id, unread: a["unread"] as? Bool)
      } else if let target = h.sessions.flatMap(\.tabs).first(where: { $0.id == wid }) {
        markTab(h, target, unread: a["unread"] as? Bool)
      }
    case "client.tab.move":
      perform(
        a.text("direction") == "forward" ? "client.tab.move.forward" : "client.tab.move.backward", a
      )
    case "pane.move_to_new_tab": h.openTab("saurus.move_to_tab", ["block_id": key])
    case "pane.move_to_tab":
      let choices = (h.session?.tabs ?? []).filter { $0.id != wid }.map { t in
        let title = displayTitle(t)
        return Choice(
          id: t.id, title: title.name, detail: title.path,
          run: { h.openTab("saurus.move_to_tab", ["block_id": key, "destination": t.id]) })
      }
      palette = Palette(title: "Move Pane to Tab", choices: choices)
    case "pane.close_others":
      requestClose(h, (tab?.blocks ?? []).filter { $0.id != key }.map { .pane($0.id) })
    case "pane.view_activity":
      h.terminal("program_status", block: key) { data in
        let entries = data.rows("records").enumerated().map { index, item in
          Choice(
            id: String(index),
            title: item.text("title").nonempty ?? item.text("msg").nonempty ?? item.text("app")
              .nonempty ?? "Terminal", detail: item.text("state").capitalized,
            icon: "waveform.path.ecg", run: { self.openBlock(key) })
        }
        self.palette = Palette(title: "Pane Activity", choices: entries)
      }
    case "pane.insert_file", "pane.insert_photo":
      chooseFiles(key, photos: name == "pane.insert_photo")
    case "pane.send_key":
      if let launch = h.terminalLaunch, a.text("block_id").isEmpty {
        launch.send(a.text("key"))
        return true
      }
      h.terminal("input", ["parts": [["key": a.text("key")]]], block: key)
    case "client.navigate.forward": stepThroughPanes(forward: true)
    case "client.scroll.pages":
      if let count = ClientActions.number(a, "count"), let rows = surface?.surfaceSize?.rows {
        let lines = ClientActions.pageLines(count, rows: Int(rows))
        if lines != 0 { _ = surface?.performBindingAction("scroll_page_lines:\(lines)") }
      }
    case "client.key_hints.show":
      palette = Palette(
        title: "Keyboard Shortcuts", choices: choices().filter { !$0.shortcut.isEmpty })
    case "client.sidebar.activity.by_session", "client.sidebar.activity.by_priority":
      showActivity(priority: name.hasSuffix("priority"))
    case "client.toolbar.reveal", "client.pane_header.reveal":
      if name.contains("toolbar") { revealToolbar = true } else { revealHeaders = true }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
        self?.revealToolbar = false
        self?.revealHeaders = false
      }
    case "client.theme.import": importTheme(path: a.text("path"))
    case "client.theme.change":
      chooseTheme(dark: dark, requested: a.text("name").nonempty ?? a.text("value"), fuzzy: true)
    case "client.setting.themes.light.palette", "client.setting.themes.dark.palette":
      chooseTheme(dark: name.contains(".dark."), requested: a.text("value"))
    case "client.appearance.switch_mode":
      let mode = a.text("mode")
      perform(
        "client.setting.interface.appearance.scheme",
        ["value": mode == "light" || mode == "dark" ? mode : dark ? "light" : "dark"])
    case "client.setting.terminal.typography.font":
      if let font = a.text("value").nonempty {
        guard self.font != font else { return true }
        self.font = font
        // A family-specific face like Book may not exist in the new family.
        // The picker and Lua action must choose the same default in every window.
        prefs["terminal.typography.style"] = nil
        UserDefaults.standard.set(prefs, forKey: "preferences")
        commitAppearance()
      } else {
        SettingsPanel.show(self, section: "Terminal")
      }
    case "client.setting.terminal.typography.size":
      if let n = ClientActions.fontSize(size, a) {
        size = n
        commitAppearance()
      } else {
        SettingsPanel.show(self, section: "Terminal")
      }
    case "client.setting.terminal.cursor.style":
      let choices = ["block", "bar", "underline"]
      if choices.contains(a.text("value")) {
        style = a.text("value")
      } else {
        style = choices[((choices.firstIndex(of: style) ?? 0) + 1) % choices.count]
      }
      commitAppearance()
    default: return false
    }
    return true
  }
}
