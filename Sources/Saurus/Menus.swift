import SwiftUI

// A value snapshot keeps the menus in sync with a window without observing
// every terminal repaint. The focused workspace still owns all the actions.
struct MenuSnapshot: Equatable {
  var prefs: [String: String] = [:]
  var keys: [String: String] = [:]
  var activity = false
  var searching = false
  var offersHosts = false
  var horizontal = false
  var fontZoom: PaneFontZoom?
  var canFloat = false
  var floatingWindow: FloatingToggle?
  var allFloatingWindows: FloatingToggle?
  init() {}
  @MainActor init(_ ws: Workspace) {
    prefs = ws.prefs
    activity = ws.showsActivity
    offersHosts = ws.hosts.count > 1
    horizontal = ws.horizontal
    fontZoom = ws.paneFontZoom
    if let tab = ws.tab, ws.host.connected {
      canFloat = tab.canToggleFloat
      floatingWindow = tab.floatingToggle(all: false)
      allFloatingWindows = tab.floatingToggle(all: true)
    }
    searching = ws.search
    keys = ws.shortcuts.preferredKeys
  }
  func shortcut(_ name: String) -> KeyboardShortcut? {
    let spec = keys[name] ?? commands.first(where: { $0.id == name })?.key ?? ""
    if spec == ShortcutBindings.directoryKey,
      (searching && name == "pane.go_to_directory")
        || (!searching && name == "client.find.previous")
    {
      return nil
    }
    return Self.parse(spec)
  }
  static func parse(_ spec: String) -> KeyboardShortcut? {
    guard let stroke = ShortcutStroke(spec) else { return nil }
    let key = stroke.base
    var modifiers: EventModifiers = []
    for part in stroke.modifiers {
      switch part {
      case "shift": modifiers.insert(.shift)
      case "alt": modifiers.insert(.option)
      case "cmd": modifiers.insert(.command)
      case "ctrl": modifiers.insert(.control)
      default: return nil
      }
    }
    let special: [String: KeyEquivalent] = [
      "left": .leftArrow, "right": .rightArrow, "up": .upArrow, "down": .downArrow, "tab": .tab,
      "enter": .return, "space": .space, "home": .home, "end": .end, "pageup": .pageUp,
      "pagedown": .pageDown, "esc": .escape, "backspace": .delete,
      "delete": KeyEquivalent(Character(Unicode.Scalar(NSDeleteFunctionKey)!)),
    ]
    if key.hasPrefix("f"), let number = Int(key.dropFirst()), (1...25).contains(number),
      let scalar = Unicode.Scalar(NSF1FunctionKey + number - 1)
    {
      return KeyboardShortcut(KeyEquivalent(Character(scalar)), modifiers: modifiers)
    }
    guard !modifiers.isEmpty,
      let equivalent = special[key] ?? (key.count == 1 ? KeyEquivalent(Character(key)) : nil)
    else { return nil }
    return KeyboardShortcut(equivalent, modifiers: modifiers)
  }
}

// Add the plain-text responder next to the system Paste command without
// replacing AppKit's validation, pasteboard services or text-editing actions.
@MainActor func installPlainTextPaste(in menu: NSMenu) {
  let plain = #selector(NSTextView.pasteAsPlainText(_:))
  guard let index = menu.items.firstIndex(where: { $0.action == #selector(NSText.paste(_:)) })
  else { return }
  if let existing = menu.items.first(where: { $0.action == plain }) {
    if existing.isHidden { existing.isHidden = false }
    return
  }
  let item = NSMenuItem(title: "Paste and Match Style", action: plain, keyEquivalent: "v")
  item.keyEquivalentModifierMask = [.command, .option, .shift]
  menu.insertItem(item, at: index + 1)
}

// An AppKit Settings window or recorder sheet has no SwiftUI scene values.
// Keep the last workspace's labels current without retaining a window or
// making it the target of commands while a different window is key.
@MainActor final class MenuContext: ObservableObject {
  static let shared = MenuContext()
  private weak var owner: Workspace?
  @Published private(set) var last = MenuSnapshot()

  func activate(_ ws: Workspace) {
    owner = ws
    update(MenuSnapshot(ws), from: ws)
  }
  func update(_ value: MenuSnapshot, from ws: Workspace) {
    guard owner === ws, value != last else { return }
    last = value
  }
  func resolve(_ focused: MenuSnapshot?) -> MenuSnapshot { focused ?? last }
}

private struct MenuSnapshotKey: FocusedValueKey { typealias Value = MenuSnapshot }
extension FocusedValues {
  var saurusMenus: MenuSnapshot? {
    get { self[MenuSnapshotKey.self] }
    set { self[MenuSnapshotKey.self] = newValue }
  }
}

extension OpenWindowAction {
  @MainActor func workspace(_ target: WindowTarget?) {
    if let target {
      self(id: "workspace", value: target)
    } else {
      self(id: "workspace")
    }
  }
}

struct DesktopCommands: Commands {
  @ObservedObject private var updates = Updates.shared
  @ObservedObject private var context = MenuContext.shared
  @FocusedValue(\.currentWorkspace) var ws
  @FocusedValue(\.saurusMenus) var snapshot
  @Environment(\.openWindow) private var openWindow
  var menu: MenuSnapshot { context.resolve(snapshot) }
  func action(_ title: String, _ name: String) -> some View {
    Button(title) {
      if name == "client.window.new" {
        openWindow.workspace((ws ?? AppPresence.shared.current)?.newWindowTarget)
      } else if name == "pane.close", NSApp.keyWindow !== ws?.window {
        NSApp.keyWindow?.performClose(nil)
      } else {
        ws?.perform(name)
      }
    }.keyboardShortcut(menu.shortcut(name)).disabled(
      ws == nil && name != "client.window.new" && name != "pane.close")
  }
  func select(_ label: String, _ id: String, _ value: String) -> some View {
    let item = preferences.first { $0.id == id }
    return Toggle(
      label,
      isOn: Binding(
        get: { (menu.prefs[id] ?? item?.initial) == value },
        set: { _ in
          if let item { ws?.setPreference(item, value) }
        })
    ).disabled(ws == nil)
  }
  @ViewBuilder func visibility(_ id: String) -> some View {
    select("Always Show", id, "always_show")
    select("Show on Hover", id, "on_hover")
    select("Hidden", id, "hidden")
  }
  @ViewBuilder var customize: some View {
    Menu("Customize View") {
      action("Change Theme…", "client.theme.change")
      Menu("Color Scheme") {
        ForEach(AppearanceMode.allCases, id: \.self) { mode in
          select(mode.title, AppearanceMode.key, mode.rawValue)
        }
      }
      Divider()
      Menu("Toolbar Layout") {
        select("Above", "interface.toolbar.layout", "above")
        select("Left", "interface.toolbar.layout", "left")
        select("Right", "interface.toolbar.layout", "right")
        select("Below", "interface.toolbar.layout", "below")
        Divider()
        visibility("interface.toolbar.auto_hide_toolbar")
      }
      Menu("Pane Style") {
        select("Comfortable", "interface.panes.density", "comfortable")
        select("Compact", "interface.panes.density", "compact")
        Divider()
        Menu("Pane Headers") { visibility("interface.panes.headers") }
      }
      Menu("Interface Style") {
        select("Classic", "interface.appearance.style", "classic")
        select("Glass", "interface.appearance.style", "glass")
        Divider()
        Toggle(
          "Tint with theme",
          isOn: Binding(
            get: { menu.prefs["interface.appearance.tint"] != "false" },
            set: { value in
              if let item = preferences.first(where: { $0.id == "interface.appearance.tint" }) {
                ws?.setPreference(item, String(value))
              }
            })
        ).disabled(ws == nil)
      }
    }
  }
  func directional(_ label: String, _ name: String) -> some View {
    ForEach(["left", "right", "up", "down"], id: \.self) { dir in
      action(label + " " + dir.capitalized, name + "." + dir)
    }
  }
  var pane: some View {
    Menu("Pane") {
      directional("Split", "pane.split")
      action("Split Best Fit", "pane.split.auto")
      Divider()
      action("Float Pane", "pane.float").disabled(!menu.canFloat)
      action("New Floating Pane", "pane.new_floating")
      action("Open Block…", "plugin.open")
      action(menu.floatingWindow?.restores == true ? "Restore Floating Window" : "Minimize Floating Window",
             "pane.minimize_floating").disabled(menu.floatingWindow == nil)
      action(menu.allFloatingWindows?.restores == true ? "Restore All Floating Windows" : "Minimize All Floating Windows",
             "pane.minimize_all_floating").disabled(menu.allFloatingWindows == nil)
      action("Zoom Pane", "pane.zoom")
      Divider()
      directional("Focus", "pane.focus")
      action("Focus Previous Pane", "pane.focus_previous")
      action("Focus Next Pane", "pane.focus_next")
      Divider()
      directional("Move Pane", "pane.move")
    }
  }
  var body: some Commands {
    CommandGroup(replacing: .appInfo) {
      Button("About Saurus") { AppPresence.shared.about() }
      Button("Check for Updates...") {
        if let ws { SettingsPanel.show(ws, section: "General") }
        updates.check()
      }.disabled(updates.phase.busy)
      if updates.phase == .available || updates.phase == .ready {
        action(updates.phase.button, "client.update.accept")
        action("Relaunch when Idle", "client.update.accept_when_idle")
      }
    }
    CommandGroup(replacing: .appSettings) { action("Settings…", "client.settings") }
    CommandGroup(replacing: .newItem) {
      action("New Session", "session.new")
      if menu.offersHosts { action("New Session on Host…", "session.new.on_host") }
      action("New Window", "client.window.new")
      action("Add Remote Host…", "client.host.add")
      Divider()
      action("New Tab", "client.tab.new")
      action("Go to Directory…", "pane.go_to_directory")
    }
    CommandGroup(replacing: .saveItem) {
      action("Close", "pane.close")
      action("Close Tab", "client.tab.close")
      action("Close Session", "session.close")
      action("Close Window", "client.window.close")
    }
    CommandGroup(after: .pasteboard) {
      action("Insert Path…", "pane.insert_path")
      Menu("Find") {
        action("Find…", "client.find.open")
        action("Find Next", "client.find.next")
        action("Find Previous", "client.find.previous")
      }
    }
    CommandGroup(after: .toolbar) {
      action("Command Palette…", "client.palette.toggle")
      action("Change Session…", "session.switch")
      action("Refresh Sessions", "session.refresh")
      Divider()
      pane
      customize
      Divider()
      action("Reset Font Size", "client.font.reset")
        .disabled(menu.fontZoom?.target(.reset) == nil)
      action("Increase Font Size", "client.font.increase")
        .disabled(menu.fontZoom?.target(.increase) == nil)
      action("Decrease Font Size", "client.font.decrease")
        .disabled(menu.fontZoom?.target(.decrease) == nil)
      Divider()
      action("Toggle Sidebar", "client.sidebar.toggle").disabled(menu.horizontal)
      action(menu.activity ? "Hide Activity" : "Show Activity", "client.sidebar.activity.toggle")
      action("Focus Tab Filter", "client.sidebar.filter.focus")
      action("Reveal Toolbar", "client.toolbar.reveal")
      action("Reveal Pane Header", "client.pane_header.reveal")
    }
    CommandGroup(after: .windowSize) {
      action("Saurus Diagnostics", "client.diagnostics")
      action("Copy Version Info", "client.version.copy")
      action("Copy Debug Info", "client.debug.copy")
      Divider()
      action("Show Previous Tab", "client.tab.previous")
      action("Show Next Tab", "client.tab.next")
      action(menu.horizontal ? "Move Tab Left" : "Move Tab Up", "client.tab.move.backward")
      action(menu.horizontal ? "Move Tab Right" : "Move Tab Down", "client.tab.move.forward")
      Divider()
      action("Previous Session", "session.previous")
      action("Next Session", "session.next")
    }
  }
}
