import GhosttyTheme
import SwiftUI

let workspaceCommands: [Command] = [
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
      case "client.host.disconnect":
        h.bridge?.close()
        h.bridge = nil
        h.watching = []
        h.surfaces = [:]
        h.connected = false
        h.status = "Disconnected"
        refresh()
      case "client.host.connect":
        connect(h)
        host = h
        refresh()
      case "client.host.remove": local.call("hosts.remove", ["host_id": h.id])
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
    case "client.quick_look": quickLook()
    case "client.server.restart": restartLocal()
    case "client.permissions": showPermissions()
    case "client.host.forward_port": forwardPort(a)
    case "client.host.close_port_forward": closeForward()
    case "client.onboarding": welcome()
    case "client.pair_device": SettingsPanel.show(self, section: "Server")
    case "client.window.new": newWindow?()
    case "client.tab.move_to_new_window": moveToNewWindow(h, wid)
    case "client.window.close": window?.performClose(nil)
    case "client.visibility.toggle": if NSApp.isActive { NSApp.hide(nil) } else { NSApp.activate() }
    case "client.quick_terminal.toggle": QuickTerminal.toggle(self)
    case "client.version.copy", "client.debug.copy":
      h.call("server.version") { v in
        var value =
          "Saurus " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
          + "\nServer " + v.text("version")
        if name == "client.debug.copy" {
          value +=
            "\n" + ProcessInfo.processInfo.operatingSystemVersionString
            + "\nHosts \(self.hosts.count) • Sessions \(h.sessions.count) • API \(v["api_revision"] ?? "")"
        }
        copy(value)
        self.show("Copied to clipboard")
      }
    case "client.notice.dismiss": notice = ""
    case "client.shortcuts.edit": perform("config.edit")
    case "client.config.reload": perform("config.reload")
    case "client.config.copy_path":
      local.call("server.status") { data in copy(data.object("config").text("path")) }
    case "client.url.open":
      if let url = URL(string: a.text("url")), let scheme = url.scheme,
        ["https", "http"].contains(scheme)
      {
        NSWorkspace.shared.open(url)
      }
    case "session.new.on_host", "client.host.connect", "client.host.disconnect",
      "client.host.remove":
      chooseHost(name, a.text("host"))
    case "client.tab.close_others":
      for t in h.session?.tabs ?? [] where t.id != wid {
        h.call("session.close_window", ["window_id": t.id, "undoable": true])
      }
    case "client.tab.mute":
      if a["muted"] as? Bool ?? !muted.contains(wid) {
        muted.insert(wid)
      } else {
        muted.remove(wid)
      }
      updateBadge()
    case "client.tab.unread":
      let target =
        h.sessions.flatMap(\.tabs).first(where: { tab in
          !a.text("block_id").isEmpty && tab.blocks.contains { $0.id == key }
        })?.id ?? wid
      if a["unread"] as? Bool ?? !unread.contains(target) {
        unread.insert(target)
      } else {
        unread.remove(target)
      }
      updateBadge()
    case "client.tab.move":
      perform(
        a.text("direction") == "forward" ? "client.tab.move.forward" : "client.tab.move.backward", a
      )
    case "pane.move_to_new_tab": h.call("saurus.move_to_tab", ["block_id": key])
    case "pane.move_to_tab":
      let choices = (h.session?.tabs ?? []).filter { $0.id != wid }.map { t in
        Choice(
          id: t.id, title: t.name, detail: t.path,
          run: { h.call("saurus.move_to_tab", ["block_id": key, "destination": t.id]) })
      }
      palette = Palette(title: "Move Pane to Tab", choices: choices)
    case "pane.close_others":
      for b in tab?.blocks ?? [] where b.id != key {
        h.call("block.close", ["block_id": b.id, "undoable": true])
      }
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
    case "pane.insert_file", "pane.insert_photo": perform("pane.insert_path")
    case "pane.send_key", "client.key.forward":
      h.terminal("input", ["parts": [["key": a.text("key")]]], block: key)
    case "client.navigate.forward": h.call("saurus.forward")
    case "client.scroll.pages":
      let count = a["count"] as? Int ?? 1
      for _ in 0..<min(200, abs(max(-200, count))) {
        _ = surface?.performBindingAction(count > 0 ? "scroll_page_down" : "scroll_page_up")
      }
    case "client.key_hints.show":
      palette = Palette(
        title: "Keyboard Shortcuts", choices: choices().filter { !$0.shortcut.isEmpty })
    case "client.sidebar.activity.by_session", "client.sidebar.activity.by_priority":
      sidebar = true
      activity = true
      activityPriority = name.hasSuffix("priority")
    case "client.toolbar.reveal", "client.pane_header.reveal":
      if name.contains("toolbar") { revealToolbar = true } else { revealHeaders = true }
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
        self?.revealToolbar = false
        self?.revealHeaders = false
      }
    case "client.theme.import": importTheme(path: a.text("path"))
    case "client.theme.change":
      chooseTheme(dark: dark, requested: a.text("name").nonempty ?? a.text("value"))
    case "client.setting.themes.light.palette", "client.setting.themes.dark.palette":
      chooseTheme(dark: name.contains(".dark."), requested: a.text("value"))
    case "client.appearance.switch_mode":
      let mode = a.text("mode")
      perform(
        "client.setting.interface.appearance.scheme",
        ["value": mode == "light" || mode == "dark" ? mode : dark ? "light" : "dark"])
    case "client.setting.terminal.typography.font":
      if let font = a.text("value").nonempty {
        self.font = font
        updateAppearance()
      } else {
        SettingsPanel.show(self)
      }
    case "client.setting.terminal.typography.size":
      if let n = a["value"] as? Double {
        size = min(72, max(7, n))
        updateAppearance()
      } else {
        perform(
          a["reset"] as? Bool == true
            ? "client.font.reset"
            : a["decrease"] as? Bool == true ? "client.font.decrease" : "client.font.increase")
      }
    case "client.setting.terminal.cursor.style":
      if ["bar", "block", "underline"].contains(a.text("value")) {
        style = a.text("value")
        updateAppearance()
      }
    case "client.setting.terminal.cursor.blink":
      blinking = a.text("value") != "off"
      updateAppearance()
    default: return false
    }
    return true
  }
}

@MainActor enum QuickTerminal {
  static var panel: NSPanel?
  static var workspace: Workspace?
  static func toggle(_ owner: Workspace) {
    if let panel, panel.isVisible {
      panel.orderOut(nil)
      return
    }
    guard let frame = (owner.window?.screen ?? NSScreen.main)?.visibleFrame else { return }
    let size = NSSize(width: min(frame.width, 1320), height: frame.height * 0.45)
    let rect = NSRect(
      origin: NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height), size: size)
    if panel == nil {
      let w = NSPanel(
        contentRect: rect,
        styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
        backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      w.hidesOnDeactivate = true
      w.level = .floating
      w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      w.titleVisibility = .hidden
      w.titlebarAppearsTransparent = true
      let model = Workspace()
      model.sidebar = false
      model.horizontal = false
      model.isQuick = true
      w.contentView = NSHostingView(rootView: RootView(ws: model))
      workspace = model
      panel = w
    }
    panel?.setFrame(rect, display: true)
    panel?.makeKeyAndOrderFront(nil)
    workspace?.focus()
  }
}
