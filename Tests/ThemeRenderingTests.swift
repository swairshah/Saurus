import AppKit
import GhosttyTerminal
import GhosttyTheme
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func rexColorCatalog() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = [:]
  #expect(TerminalSchemes.all.filter(\.dark).count == 27)
  #expect(TerminalSchemes.all.filter { !$0.dark }.count == 14)
  #expect(Set(ws.themeNames).count == ws.themeNames.count)
  for item in TerminalSchemes.all {
    for wide in [false, true] {
      let t = item.definition(wide)
      #expect(t.palette.count == 256)
      #expect(t.isDark == item.dark)
      #expect(t.palette.values.allSatisfy { ThemeFile.rgb($0) != nil })
      #expect(ThemeDraft(t, copy: false).item == t)
      ws.prefs["terminal.colors.display_p3"] = String(wide)
      ws.dark = item.dark
      ws.theme = t.name
      ws.updateAppearance()
      #expect(
        ws.controller.lastConfigurationIssue == nil,
        "\(t.name): \(ws.controller.lastConfigurationIssue ?? "")")
      let config = ws.controller.renderedConfig
      #expect(
        config.contains(t.background) && config.contains(t.foreground)
          && config.contains(t.palette[255]!), "\(t.name)")
    }
  }
  ws.dark = false
  ws.prefs = ["themes.light.extended_palette": "false"]
  ws.dayTheme = "Coastal Linen"
  ws.nightTheme = "Charcoal Atelier"
  #expect(
    ws.definition(dark: false).palette.count == 16 && ws.definition(dark: true).palette.count == 256
  )
  #expect(ws.definition(dark: false).background == "FAF6EE")
  #expect(ws.definition(dark: true).cursorColor == "E05D3A")
  ws.updateAppearance()
  #expect(!ws.controller.renderedConfig.contains("palette = 255="))
}

@Test @MainActor func terminalRenderControls() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  // This fixture requests an installed Bold face, which Monaco lacks.
  ws.font = "Menlo"
  ws.prefs = [
    "terminal.selection.foreground": "cell_background",
    "terminal.selection.background": "cell_foreground",
    "terminal.colors.palette": "true",
    "terminal.colors.contrast": "1",
    "terminal.colors.bold_bright": "dark_themes",
    "terminal.advanced_fonts.character_spacing": "2",
    "terminal.advanced_fonts.character_spacing_unit": "%",
    "terminal.advanced_fonts.ligatures": "false",
    "terminal.advanced_fonts.bold_face": "Bold",
    "terminal.typography.line_height": "10",
    "terminal.cursor.thickness": "3",
    "terminal.cursor.corners": "true",
  ]
  ws.dark = true
  ws.style = "underline"
  ws.size = 18
  ws.updateAppearance()
  let config = ws.controller.renderedConfig
  #expect(ws.controller.lastConfigurationIssue == nil)
  for line in [
    "bold-color = bright", "cursor-style = underline", "cursor-opacity = 0",
    "minimum-contrast = 3", "font-size = 18", "adjust-cell-height = 10%", "adjust-cell-width = 2%",
    "font-feature = -liga", "font-style-bold = Bold", "selection-background = cell-foreground",
    "selection-foreground = cell-background",
  ] {
    #expect(config.contains(line), "Missing \(line)")
  }
  #expect(config.components(separatedBy: "selection-background = ").count == 2)
  ws.dark = false
  ws.updateAppearance()
  #expect(!ws.controller.renderedConfig.contains("bold-color = bright"))
  let second = Workspace()
  second.copyAppearance(from: ws)
  #expect(second.size == 18 && second.style == "underline" && second.theme == ws.theme)
}

@Test @MainActor func themeSettingsProof() async throws {
  guard let folder = ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] else { return }
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = [:]
  ws.dayTheme = "Coastal Linen"
  ws.nightTheme = "Charcoal Atelier"
  ws.size = 22
  ws.font = Workspace.preferredTerminalFont
  ws.local.connected = true
  ws.shortcutOverrides = [:]
  for mode in [false, true] {
    ws.dark = mode
    let variable = ProcessInfo.processInfo.environment["SAURUS_VARIABLE_FONT_PROOF"]
    let extra = variable == nil ? [] : ["Terminal-variable"]
    for page in ["General", "Themes", "Terminal", "Advanced Fonts", "Terminal-full", "Shortcuts"] + extra {
      ws.font = Workspace.preferredTerminalFont
      if page == "Terminal-variable", let variable {
        ws.font = variable
        let range = try #require(ws.typeface.range)
        ws.setFontWeight((range.lowerBound + range.upperBound) / 2)
      }
      let full = page == "Terminal-full"
      if full {
        ws.font = "Menlo"
        ws.size = 12
        ws.style = "bar"
      } else {
        ws.size = 22
      }
      ws.prefs = full ? [
        "terminal.cursor.thickness": "1.25",
        "terminal.cursor.shaders": "true", "terminal.cursor.shader": "comet",
        "terminal.cursor.corners": "true", "terminal.cursor.smooth": "true",
        "terminal.cursor.blink": "custom", "terminal.cursor.interval": "700",
      ] : [:]
      let height: CGFloat = full ? 2550 : page == "General" ? 675 : 520
      let view = NSHostingView(
        rootView: Preferences(ws: ws, section: page.hasPrefix("Terminal-") ? "Terminal" : page)
          .frame(width: 740, height: height))
      view.appearance = NSAppearance(named: mode ? .darkAqua : .aqua)
      view.frame = CGRect(x: 0, y: 0, width: 740, height: height)
      let window = NSWindow(
        contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
      window.appearance = view.appearance
      window.contentView = view
      window.alphaValue = 0
      window.isExcludedFromWindowsMenu = true
      window.orderBack(nil)
      defer { window.orderOut(nil) }
      view.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(160))
      let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let file = page + (mode ? "-dark" : "-light") + ".png"
      try rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: folder).appendingPathComponent(file))
    }
  }
}

@Test @MainActor func liveThemeAndTypography() async throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = ["terminal.cursor.blink": "off"]
  ws.dayTheme = "Coastal Linen"
  ws.nightTheme = "Charcoal Atelier"
  ws.dark = false
  ws.size = 14
  ws.updateAppearance()
  let surface = Surface("test", bridge: Bridge(""), controller: ws.controller)
  ws.local.connected = true
  ws.local.surfaces["test"] = surface
  surface.preferences(ws)
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 680, height: 280), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  let container = NSHostingView(
    rootView: TerminalSurfaceView(context: surface.state).frame(width: 680, height: 280))
  window.contentView = container
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer {
    window.orderOut(nil)
    window.close()
  }
  container.layoutSubtreeIfNeeded()
  func wait(_ name: String, _ ready: () -> Bool) async throws {
    for _ in 0..<140 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: name, code: 1)
  }
  try await wait("surface") {
    surface.state.surfaceSize != nil && surface.state.attachedPlatformView != nil
  }
  surface.session.receive("kept through changes")
  try await wait("text") {
    surface.session.readViewportText()?.contains("kept through changes") == true
  }
  let grid = try #require(surface.state.surfaceSize)
  let view = try #require(surface.state.attachedPlatformView)
  #expect(surface.state.configuration.resizeThrottleMilliseconds == 0)
  ws.prefs["terminal.resizing.smooth"] = "false"
  ws.updateAppearance()
  #expect(surface.state.configuration.resizeThrottleMilliseconds == 32)
  ws.prefs["terminal.resizing.smooth"] = nil
  ws.size = 24
  ws.dark = true
  ws.nightTheme = "Abyssal Trench"
  ws.prefs["terminal.cursor.smooth"] = "true"
  ws.prefs["terminal.cursor.corners"] = "true"
  ws.prefs["terminal.typography.line_height"] = "15"
  ws.updateAppearance()
  try await wait("larger glyphs") {
    (surface.state.surfaceSize?.cellHeightPixels ?? 0) > grid.cellHeightPixels
  }
  #expect(surface.state.configuration.resizeThrottleMilliseconds == 0)
  try await wait("dark background") {
    surface.state.backgroundColor == TerminalColor(red: 6, green: 16, blue: 26)
  }
  #expect(surface.state.attachedPlatformView === view)
  #expect(surface.session.readViewportText()?.contains("kept through changes") == true)
  ws.dark = false
  ws.prefs = ["terminal.cursor.blink": "off"]
  ws.size = 14
  ws.updateAppearance()
  try await wait("restored light mode") {
    surface.state.backgroundColor == TerminalColor(red: 250, green: 246, blue: 238)
  }
  try await wait("restored font") {
    surface.state.surfaceSize?.cellHeightPixels == grid.cellHeightPixels
  }
  #expect(surface.session.readViewportText()?.contains("kept through changes") == true)
  let next = Surface("next", bridge: Bridge(""), controller: ws.controller)
  #expect(next.state.backgroundColor == surface.state.backgroundColor)
}

@Test @MainActor func cursorPreviewUsesTheTerminalGrid() throws {
  #expect(CursorSample.column(at: -4, width: 154, cell: 10) == 0)
  #expect(CursorSample.column(at: 110, width: 154, cell: 10) == 11)
  #expect(CursorSample.column(at: 154, width: 154, cell: 10) == 14)
  #expect(CursorSample.column(at: 33, width: 0, cell: 10) == 0)
  #expect(CursorSample.row(at: 13.99, height: 14) == 0)
  #expect(CursorSample.row(at: 14, height: 14) == 1)
  #expect(CursorSample.row(at: 50, height: 14) == 1)
  _ = NSApplication.shared
  let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 180, height: 42),
                        styleMask: .borderless, backing: .buffered, defer: false)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView?.wantsLayer = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  let layer = try #require(window.contentView?.layer)
  let caret = CALayer()
  TerminalDisplay.place(caret, on: layer, frame: CGRect(x: 0, y: 2, width: 8, height: 16),
                        rounded: true, glide: false, opacity: 0.65, visible: true)
  CATransaction.flush()
  let frame = CGRect(x: 20, y: 2, width: 8, height: 16)
  TerminalDisplay.place(caret, on: layer, frame: frame, rounded: true, glide: true,
                        opacity: 0.65, visible: true)
  #expect(caret.superlayer === layer && caret.frame == frame)
  #expect(caret.cornerRadius == 3 && caret.opacity == 0.65)
  #expect(caret.animation(forKey: "cursorGlide") != nil)
  TerminalDisplay.place(caret, on: layer, frame: frame, rounded: false, glide: false,
                        opacity: 1, visible: false)
  #expect(caret.isHidden && caret.cornerRadius == 0)
}

@Test @MainActor func cursorOverlayGeometry() {
  let cell = CGRect(x: 12, y: 30, width: 11, height: 24)
  #expect(TerminalDisplay.cursorFrame(cell, shape: 2, width: 2, flipped: false) == cell)
  #expect(
    TerminalDisplay.cursorFrame(cell, shape: 6, width: 2, flipped: false)
      == CGRect(x: 12, y: 30, width: 2, height: 24))
  #expect(TerminalDisplay.cursorFrame(cell, shape: 4, width: 2, flipped: true).maxY == cell.maxY)
  #expect(TerminalDisplay.cursorFrame(cell, shape: 4, width: 2, flipped: false).minY == cell.minY)
}

@Test @MainActor func terminalSettingsRefreshScope() {
  for key in ["terminal.shell.command", "terminal.new_sessions.default_folder",
              "terminal.titles.prefer_generated", "terminal.path_browser.recent_paths"] {
    #expect(!Workspace.affectsSurface(key))
  }
  for key in [ClipboardReadAccess.preference.id, "terminal.keyboard.option",
              "terminal.cursor.thickness", "terminal.colors.display_p3",
              "terminal.selection.foreground", "themes.dark.extended_palette"] {
    #expect(Workspace.affectsSurface(key))
  }
}

@Test(arguments: [LocalServer.saurus, .rex])
@MainActor func serverSettingsFollowTheWindowTheme(current: LocalServer) async throws {
  _ = NSApplication.shared
  // Render the same saved choice before and after relaunch in a private profile.
  let suite = "local.saurus.settings." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set("rex", forKey: LocalServerChoice.key)
  let ws = Workspace(hostPreferences: HostPreferences(defaults, localServer: current))
  ws.local.connected = true
  ws.prefs = ["interface.appearance.tint": "true"]
  ws.dayTheme = "Buttercream Diner"
  ws.nightTheme = "Charcoal Atelier"
  ws.dark = false
  let view = NSHostingView(
    rootView: Preferences(ws: ws, section: "Server")
      .defaultAppStorage(defaults).frame(width: 740, height: 520))
  let frame = CGRect(x: -8000, y: -8000, width: 740, height: 520)
  let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = view
  window.orderBack(nil)
  defer {
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
    window.close()
  }

  for dark in [false, true] {
    ws.dark = dark
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    try await Task.sleep(for: .milliseconds(140))
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    func pixel(_ x: Int, _ y: Int) throws -> NSColor {
      try #require(image.colorAt(x: x * image.pixelsWide / 740, y: y * image.pixelsHigh / 520))
    }
    // The native grouped form must let the window color show through its
    // margins, from the title bar all the way to the bottom of the page.
    let header = try pixel(670, 26)
    for y in [65, 160, 320, 500] {
      #expect(try pixel(224, y) == header, "\(ws.theme) margin at y=\(y)")
    }
    if let folder = ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] {
      let prefix = current == .rex ? "Server-rex" : "Server"
      let file = prefix + (dark ? "-dark.png" : "-light.png")
      try image.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: folder).appendingPathComponent(file))
    }
  }

  guard current == .saurus, ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] != nil
  else { return }
  // Click the pending switch, then cancel the sheet. The saved choice should
  // still take effect on a later launch without changing this connection.
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    let event = try #require(NSEvent.mouseEvent(
      with: type, location: CGPoint(x: 302, y: frame.height - 186), modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    window.sendEvent(event)
  }
  for _ in 0..<60 where window.attachedSheet == nil {
    try await Task.sleep(for: .milliseconds(20))
  }
  let alert = try #require(window.attachedSheet)
  try await Task.sleep(for: .milliseconds(350))
  let escape = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: alert.windowNumber,
    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
    isARepeat: false, keyCode: 53))
  if alert.contentView?.performKeyEquivalent(with: escape) != true {
    alert.firstResponder?.keyDown(with: escape)
  }
  for _ in 0..<60 where window.attachedSheet != nil {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(window.attachedSheet == nil)
  #expect(ws.local.connected && !ws.usesRex)
  #expect(defaults.string(forKey: LocalServerChoice.key) == "rex")
}

@Test @MainActor func developmentServerPickerNamesTheApp() throws {
  _ = NSApplication.shared
  let suite = "local.saurus.settings." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set("rex", forKey: LocalServerChoice.key)
  func render(_ name: String) throws -> NSBitmapImageRep {
    let form = Form {
      Section("This Mac") { LocalServerPicker(current: .saurus, appName: name) }
    }.formStyle(.grouped).defaultAppStorage(defaults)
      .environment(\.colorScheme, .dark).frame(width: 525, height: 240)
    let view = NSHostingView(rootView: form)
    view.frame = CGRect(origin: .zero, size: view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    return image
  }
  let regular = try render("Saurus")
  let dev = try render("Saurus Dev")
  let check = try render("Saurus Launch Check")
  #expect(regular.tiffRepresentation != dev.tiffRepresentation)
  #expect(dev.tiffRepresentation != check.tiffRepresentation)
  if let folder = ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] {
    for (name, image) in [("Dev", dev), ("Launch-check", check)] {
      try image.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: folder).appendingPathComponent("Server-\(name).png"))
    }
  }
}
