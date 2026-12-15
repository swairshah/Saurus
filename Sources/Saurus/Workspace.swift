import AppKit
import GhosttyTerminal
import GhosttyTheme
import SwiftUI

struct Choice: Identifiable {
  var id: String
  var title: String
  var detail = ""
  var icon = "terminal"
  var keywords = ""
  var shortcut = ""
  var run: () -> Void
}
struct Palette: Identifiable {
  let id = UUID()
  var title: String
  var text = ""
  var choices = [Choice]()
  var confirm = "Continue"
  var accept: ((String) -> Void)?
  var cancel: (() -> Void)?
  var placeholder = ""
  var checked = Set<String>()
  var multiple: (([String]) -> Void)?
}

struct WindowTarget: Hashable, Codable {
  let id: UUID
  let host, tab: String
}

@MainActor
final class Workspace: ObservableObject {
  let controller = TerminalController()
  let preview = TerminalPreview()
  let local = Host("local", "This Mac", "")
  var hosts: [Host] = []
  var host: Host
  var tab: Tab? { host.tab }
  var block: Block? { tab?.focused }
  var surface: TerminalViewState? { host.surfaces[block?.id ?? ""]?.state }
  weak var window: NSWindow?
  @Published var prefs =
    UserDefaults.standard.dictionary(forKey: "preferences") as? [String: String] ?? [:]
  @Published var muted = Set<String>()
  @Published var unread = Set<String>()
  @Published var activityPriority = false
  @Published var paletteStep = 0
  @Published var revealHeaders = false
  @Published var revealToolbar = false
  var isQuick = false
  var newWindow: (() -> Void)?
  var openTabWindow: ((WindowTarget) -> Void)?
  private var pendingTarget: WindowTarget?
  @Published var collapsed = Set<String>()
  @Published var hiddenHosts = Set<String>()
  @Published var sidebar = true
  @Published var activity = false
  @Published var horizontal = UserDefaults.standard.bool(forKey: "horizontal")
  @Published var filter = ""
  @Published var filtering = false
  @Published var copyBuffer: CopyBuffer?
  @Published var palette: Palette?
  @Published var search = false
  @Published var notice = ""
  @Published var modes: [(String, Bool)] = []
  @Published var sequence = ""
  @Published var canvas = false
  @Published var size: Double = UserDefaults.standard.double(forKey: "fontSize")
  @Published var font = UserDefaults.standard.string(forKey: "font") ?? "Iosevka Slab"
  @Published var customThemes = ThemeFile.load()
  @Published var nightTheme =
    UserDefaults.standard.string(forKey: "nightTheme") ?? UserDefaults.standard.string(
      forKey: "theme") ?? "Charcoal Atelier"
  @Published var dayTheme = UserDefaults.standard.string(forKey: "dayTheme") ?? "Coastal Linen"
  @Published var headers = !UserDefaults.standard.bool(forKey: "hideHeaders")
  @Published var blinking = UserDefaults.standard.bool(forKey: "blink")
  @Published var style = UserDefaults.standard.string(forKey: "cursor") ?? "block"
  @Published var width = UserDefaults.standard.double(forKey: "sidebarWidth")
  @Published var dark = true
  private var initial = true
  private var monitor: Any?
  private var pendingSequence: DispatchWorkItem?
  private var retries = [String: Int]()
  private var selectedBefore = ""
  init(target: WindowTarget? = nil) {
    pendingTarget = target
    host = local
    hosts = [local]
    if size == 0 { size = 22 }
    if width < 140 { width = 167 }
    if horizontal { sidebar = false }
    updateAppearance()
  }
  func updateAppearance() {
    let selected = TerminalTheme(
      light: definition(dark: false).toTerminalConfiguration(),
      dark: definition(dark: true).toTerminalConfiguration())
    _ = controller.setTheme(selected)
    var config = TerminalConfiguration().fontFamily(font).fontSize(Float(size))
      .cursorStyle(TerminalCursorStyle(rawValue: style) ?? .block).cursorStyleBlink(blinking)
      .windowPaddingX(0).windowPaddingY(0).custom("window-padding-balance", "false")
    config = config.minimumContrast(metric("terminal.colors.contrast"))
      .custom("adjust-cell-height", option("terminal.typography.line_height"))
      .custom("adjust-cell-width", option("terminal.advanced_fonts.character_spacing"))
      .custom(
        "copy-on-select", enabled("terminal.selection.copy_on_select") ? "clipboard" : "false"
      )
      .custom(
        "font-synthetic-style", enabled("terminal.advanced_fonts.synthesize") ? "true" : "false")
    if !enabled("terminal.advanced_fonts.ligatures") {
      config = config.custom("font-feature", "-liga").custom("font-feature", "-calt")
    }
    if let alt = [
      "composes_characters": "false", "sends_alt": "true", "left_sends_alt": "left",
      "right_sends_alt": "right",
    ][option("terminal.keyboard.option")] {
      config = config.custom("macos-option-as-alt", alt)
    }
    if let chosen = option("terminal.typography.style").nonempty {
      config = config.custom("font-style", chosen)
    } else if font == "Iosevka Slab" {
      config = config.custom("font-style", "Medium")
    }
    for face in option("terminal.advanced_fonts.fallback_fonts").split(separator: ",") {
      let family = face.trimmingCharacters(in: .whitespacesAndNewlines)
      if !family.isEmpty { config = config.fontFamily(family) }
    }
    config = config.fontThicken(enabled("terminal.advanced_fonts.thicken"))
    let render = option("terminal.advanced_fonts.bold_italic")
    if render != "both" {
      let bold = render == "bold_only"
      let italic = render == "italic_only"
      if !bold { config = config.custom("font-style-bold", "false") }
      if !italic { config = config.custom("font-style-italic", "false") }
      config = config.custom("font-style-bold-italic", bold ? "Bold" : italic ? "Italic" : "false")
    }
    let bright = option("terminal.colors.bold_bright")
    config = config.custom(
      "bold-color",
      bright == "always" || bright == (dark ? "dark_themes" : "light_themes") ? "bright" : "")
    config = config.custom(
      "window-colorspace", enabled("terminal.colors.display_p3") ? "display-p3" : "srgb")
    for part in ["foreground", "background"] {
      let role = option("terminal.selection." + part)
      if role != "theme" {
        config = config.custom("selection-" + part, role.replacingOccurrences(of: "_", with: "-"))
      }
    }
    _ = controller.setTerminalConfiguration(config)
    for h in hosts where h.connected { sendTheme(h, to: h.watching) }
    let defaults = UserDefaults.standard
    for (key, val) in [
      "fontSize": size, "font": font, "nightTheme": nightTheme, "dayTheme": dayTheme,
      "blink": blinking, "cursor": style,
      "hideHeaders": !headers,
    ] as Object {
      defaults.set(val, forKey: key)
    }
  }
  var background: Color {
    if theme == "Charcoal Atelier" && dark || theme == "Coastal Linen" && !dark {
      return dark
        ? Color(white: 22 / 255) : Color(red: 249 / 255, green: 246 / 255, blue: 240 / 255)
    }
    return Color(controller.backgroundColor)
  }
  var chrome: Color {
    enabled("interface.appearance.tint")
      ? background : (dark ? Color(white: 0.071) : Color(white: 0.935))
  }
  var ink: Color { dark ? Color(red: 0.835, green: 0.824, blue: 0.8) : Color(white: 0.15) }
  func start() {
    guard monitor == nil else { return }
    signal(SIGPIPE, SIG_IGN)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .swipe]) { [weak self] event in
      guard let self, event.window == self.window else { return event }
      if event.type == .swipe {
        let gesture = self.option("interface.window.sidebar_swipe")
        guard
          gesture == "swipe" || gesture == "option_swipe" && event.modifierFlags.contains(.option),
          abs(event.deltaX) > abs(event.deltaY)
        else { return event }
        self.showSidebar((event.deltaX < 0) != self.sidebarOnRight)
        return nil
      }
      guard self.handle(event) else { return event }
      return nil
    }
    connect(local)
  }
  func stop() {
    preview.close()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    for h in hosts {
      h.bridge?.close()
      h.bridge = nil
      h.watching = []
      h.surfaces = [:]
    }
  }
  func connect(_ h: Host) {
    h.bridge?.close()
    let pipe = Bridge(h.address)
    h.bridge = pipe
    h.status = "Connecting…"
    do {
      try pipe.start(
        receive: { [weak self, weak h, weak pipe] msg in
          if let self, let h, let pipe, h.bridge === pipe { self.receive(msg, h) }
        },
        ended: { [weak self, weak h, weak pipe] problem in
          if let self, let h, let pipe, h.bridge === pipe { self.disconnected(h, problem) }
        })
      h.call("saurus.subscribe", ["label": Host.currentName])
    } catch { disconnected(h, error.localizedDescription) }
  }
  func disconnected(_ h: Host, _ issue: String) {
    h.connected = false
    h.status = issue.nonempty ?? "Disconnected"
    h.watching = []
    h.surfaces = [:]
    h.replies = [:]
    h.bridge = nil
    objectWillChange.send()
    let n = (retries[h.id] ?? 0) + 1
    retries[h.id] = n
    if h === local || n <= 4 {
      DispatchQueue.main.asyncAfter(deadline: .now() + Double(min(10, n))) { [weak self, weak h] in
        guard let self, let h, self.monitor != nil, h.bridge == nil,
          self.hosts.contains(where: { $0 === h })
        else { return }
        self.connect(h)
      }
    }
  }
  func receive(_ msg: Object, _ h: Host) {
    switch msg.text("type") {
    case "output", "replay":
      guard let s = h.surfaces[msg.text("block_id")]?.session,
        let bytes = Data(base64Encoded: msg.text("data"))
      else { return }
      if msg.text("type") == "replay" { s.receiveReplay(bytes) } else { s.receive(bytes) }
    case "response":
      let handler = h.replies.removeValue(forKey: msg.text("id"))
      if let error = msg.object("error").text("message").nonempty {
        show(error)
      } else {
        handler?(msg.object("payload"))
      }
    case "perform":
      if h === local { perform(msg.text("action"), msg.object("args")) }
    case "prompt": prompt(msg, h)
    case "state":
      let s = msg.object("state")
      let previous = h.sessions
      h.sessions = s.rows("sessions").map(Session.init)
      let selected = s.text("active_session_id")
      if window?.isKeyWindow == false && h.connected {
        for i in h.sessions.indices {
          let prev = previous.first(where: { $0.id == h.sessions[i].id })
          h.sessions[i].keepSelection(prev)
        }
      }
      if !isQuick
        && (!h.connected || window?.isKeyWindow != false
          || !h.sessions.contains(where: { $0.id == h.active }))
      {
        let selectedSession = h.sessions.first(where: { $0.id == selected })
        if selectedSession?.label == "Quick Terminal",
          let main = h.sessions.first(where: { $0.label != "Quick Terminal" }), h.active != selected
        {
          h.active = main.id
        } else {
          h.active = selected
        }
      }
      if let target = pendingTarget, target.host == h.id {
        pendingTarget = nil
        if let i = h.sessions.firstIndex(where: { $0.tabs.contains(where: { $0.id == target.tab }) }
        ) {
          host = h
          h.active = h.sessions[i].id
          h.sessions[i].active = target.tab
          if let focus = h.sessions[i].tab?.focus {
            h.call("session.focus_block", ["block_id": focus])
          }
        } else {
          show("The tab is no longer available.")
        }
      }
      activityChanges(previous, h)
      h.config = msg.object("config")
      h.configError = msg.text("config_error")
      h.connected = true
      h.status = ""
      retries[h.id] = 0
      if h === local {
        if !isQuick {
          reconcileHosts(
            s.rows("hosts") + h.config.object("hosts").values.compactMap { $0 as? Object })
        }
        if initial {
          initial = false
          if isQuick {
            if let quick = h.sessions.first(where: { $0.label == "Quick Terminal" }) {
              h.active = quick.id
            } else {
              newSession(h, "Quick Terminal")
            }
          } else if h.sessions.isEmpty {
            newSession(h, "home")
          }
        }
      }
      refresh()
    default: break
    }
  }
  func reconcileHosts(_ saved: [Object]) {
    var next = [local]
    for spec in saved {
      let id = spec.text("host_id")
      let address = spec.text("address")
      guard !id.isEmpty, !address.isEmpty, !next.contains(where: { $0.id == id }) else { continue }
      if let existing = hosts.first(where: { $0.id == id && $0.address == address }) {
        next.append(existing)
      } else {
        let h = Host(id, spec.text("label"), address)
        next.append(h)
        connect(h)
      }
    }
    for old in hosts where !next.contains(where: { $0 === old }) {
      old.bridge?.close()
      old.bridge = nil
      if old === host { host = local }
    }
    hosts = next
  }
  func refresh() {
    let active = tab
    var ids = Set(
      active?.layers.filter { !$0.minimized }.flatMap(\.blocks).filter { !$0.onboarding }.map(\.id)
        ?? [])
    if let zoom = active?.zoom.nonempty { ids.formIntersection([zoom]) }
    for h in hosts where h.connected {
      let next: Set<String> = h === host ? ids : []
      let added = next.subtracting(h.watching)
      h.watch(next, controller: controller)
      sendTheme(h, to: added)
    }
    objectWillChange.send()
    let key = block?.id ?? ""
    if selectedBefore != key {
      selectedBefore = key
      if let id = active?.id {
        unread.remove(id)
        updateBadge()
      }
      copyBuffer = nil
      search = false
      focus()
    }
    updateTitle()
  }
  func updateTitle() {
    let title = [tab?.name, host.session?.label].compactMap { $0 }.joined(separator: " - ")
    window?.title = title.nonempty ?? "Saurus"
  }
  func focus() {
    guard palette == nil && !filtering && !search && !canvas else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.palette == nil, !self.search, !self.filtering, !self.canvas else {
        return
      }
      self.surface?.requestFocus()
    }
  }
  func moveToNewWindow(_ h: Host, _ id: String) {
    guard let openTabWindow,
      let session = h.sessions.first(where: { $0.tabs.contains(where: { $0.id == id }) })
    else { return }
    if h === host && tab?.id == id {
      if let next = session.tabs.first(where: { $0.id != id })
        ?? h.sessions.first(where: { $0.id != session.id && $0.label != "Quick Terminal" })?.tab
      {
        select(h, next)
      } else {
        // Keep the original window useful without changing the running terminal.
        newTab(h, session) {
          openTabWindow(WindowTarget(id: UUID(), host: h.id, tab: id))
        }
        return
      }
    }
    openTabWindow(WindowTarget(id: UUID(), host: h.id, tab: id))
  }
  func select(_ h: Host, _ tab: Tab, block: String? = nil) {
    host = h
    canvas = false
    h.active = tab.focused?.session ?? h.active
    if let i = h.sessions.firstIndex(where: { $0.id == h.active }) {
      h.sessions[i].active = tab.id
    }
    unread.remove(tab.id)
    updateBadge()
    h.call("session.focus_block", ["block_id": block ?? tab.focus])
    refresh()
    focus()
  }
  func show(_ text: String) {
    notice = text
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      if self?.notice == text { self?.notice = "" }
    }
  }
  func newSession(_ h: Host, _ label: String = "") {
    host = h
    hiddenHosts.remove(h.id)
    collapsed.remove(h.id)
    let opts = [
      "cwd": option("terminal.new_sessions.default_folder"),
      "shell": option("terminal.shell.command"),
    ]
    h.call(
      "session.create",
      [
        "label": label,
        "initial_windows": [
          ["layout": ["block": ["flavor": "com.superlogical.terminal.shell", "options": opts]]]
        ],
      ]
    ) { [weak self] data in
      h.active = data.text("session_id")
      self?.refresh()
    }
  }
  func newTab(_ h: Host, _ s: Session, cwd: String? = nil, completion: (() -> Void)? = nil) {
    host = h
    collapsed.remove(s.id)
    var p: Object = ["session_id": s.id, "focus": true]
    p["layout"] = [
      "block": ["options": ["cwd": cwd ?? "", "shell": option("terminal.shell.command")]]
    ]
    h.call("session.new_window", p) { _ in completion?() }
  }
  func input(
    _ title: String, value: String = "", confirm: String = "Continue",
    accept: @escaping (String) -> Void
  ) {
    palette = Palette(title: title, text: value, confirm: confirm, accept: accept)
  }
  func dismiss(cancel: Bool = true) {
    let p = palette
    palette = nil
    if cancel { p?.cancel?() }
    focus()
  }
  func prompt(_ msg: Object, _ h: Host) {
    let opts = msg.object("options")
    let id = msg.text("request_id")
    let answer: (Any?) -> Void = { value in
      h.call("client.reply", ["request_id": id, "value": value ?? NSNull()])
    }
    guard palette == nil else {
      h.call("client.reply", ["request_id": id, "error": "busy"])
      return
    }
    var p = Palette(
      title: opts.text("title"), text: opts.text("value"),
      confirm: opts.text("confirm").nonempty ?? "Continue", cancel: { answer(nil) })
    p.placeholder = opts.text("placeholder")
    if msg.text("kind") == "input" {
      p.accept = { answer($0) }
    } else {
      p.choices = (opts["items"] as? [Any] ?? []).map { item in
        let o = item as? Object ?? [:]
        let key = item as? String ?? o.text("id")
        let symbol = o.text("icon").nonempty ?? "circle"
        return Choice(
          id: key, title: o.text("title").nonempty ?? key, detail: o.text("subtitle"),
          icon: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil
            ? "circle" : symbol, shortcut: o.text("detail"), run: { answer(key) })
      }
      if opts["multiple"] as? Bool == true {
        p.multiple = { answer($0) }
        p.checked = Set(
          (opts["items"] as? [Any] ?? []).compactMap { item in
            guard let o = item as? Object, o["selected"] as? Bool == true else { return nil }
            return o.text("id")
          })
      }
      if opts["allow_other"] as? Bool == true { p.accept = { answer(["text": $0]) } }
    }
    palette = p
    let token = p.id
    DispatchQueue.main.asyncAfter(
      deadline: .now() + min(3600, max(1, opts["timeout"] as? Double ?? 300))
    ) { [weak self] in
      if self?.palette?.id == token { self?.dismiss(cancel: false) }
    }
  }
  func performSequence(_ keys: String) {
    pendingSequence?.cancel()
    sequence = keys
    let end = DispatchWorkItem { [weak self] in self?.sequence = "" }
    pendingSequence = end
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: end)
  }
}
extension Host {
  static var currentName: String { ProcessInfo.processInfo.hostName }
}
