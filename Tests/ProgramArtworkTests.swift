import SwiftUI
import Testing

@testable import Saurus

@Test func programIdentities() {
  #expect(ProgramArtwork.sharedColors.count == 156)
  #expect(ProgramArtwork.catalog.count == 169)
  for name in ProgramArtwork.catalog {
    #expect(ProgramArtwork.slug(program: name) == name)
  }
  for (name, slug) in [
    "/usr/local/bin/Claude": "claude-code", "Claude Code": "claude-code", "π": "pi",
    "codex-aarch64-apple-darwin": "codex", "agy": "antigravity",
    "nvim": "neovim", "python3.12": "python", "pine": "shell", "zsh": "shell",
    "kubectl": "kubernetes", "lazygit": "git-changes", "cargo": "rust",
    "curl": "shell-curl", "man": "shell-manual", "pscale": "planetscale",
  ] {
    #expect(ProgramArtwork.slug(program: name) == slug)
  }
  for (folder, name) in [
    "@earendil-works/pi-coding-agent": "pi", "@openai/codex": "codex",
    "@anthropic-ai/claude-code": "claude-code", "@google/gemini-cli": "gemini",
  ] {
    let fg: Object = ["name": "node", "script": "/tools/node_modules/\(folder)/dist/cli.js"]
    let pane = Block(["foreground": fg, "label": "Fix auth", "title": "nvim", "program": "zsh"])
    #expect(pane.iconName == name)
    #expect(pane.name == "Fix auth")
  }
  #expect(Block(["program": "zsh", "title": "Pi", "label": "Codex"]).iconName == "shell")
  #expect(Block(["app": "Claude Code", "program": "node"]).iconName == "claude-code")
  #expect(Block(["app": "project", "foreground": ["name": "pi"]]).iconName == "pi")
}

@Test func iconOrderTracksPaneFocus() {
  func tab(_ focus: String, _ panes: [String], _ prior: Saurus.Tab? = nil) -> Saurus.Tab {
    var result = Tab([
      "focused_block_id": focus, "layers": [["blocks": panes.map { ["block_id": $0] }]],
    ])
    result.inheritPaneOrder(from: prior)
    return result
  }
  let ids = ["a", "b", "c", "d"]
  let first = tab("c", ids)
  let second = tab("b", ids, first)
  let third = tab("d", ids, second)
  #expect(third.iconBlocks.map(\.id) == ["d", "b", "c", "a"])
  #expect(tab("a", ["a", "c", "d"], third).iconBlocks.map(\.id) == ["a", "d", "c"])
}

@Test @MainActor func tabIconBorderFollowsAppearance() throws {
  _ = NSApplication.shared
  for dark in [true, false] {
    // Exercise the fallback even on a Mac without the optional artwork pack.
    let renderer = ImageRenderer(
      content: AppTile(program: "zsh", dark: dark, customShell: true)
        .padding(2).background(Color.black))
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width == 48 && image.height == 40)
    let bitmap = NSBitmapImageRep(cgImage: image)
    let edge = try #require(bitmap.colorAt(x: 5, y: 20)?.usingColorSpace(.sRGB))
    #expect(dark ? edge.redComponent < 0.5 : edge.redComponent > 0.6)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REX_ICONS"] == "1"))
@MainActor func installedRexGlyphs() throws {
  _ = NSApplication.shared
  let names = ProgramArtwork.catalog.sorted()
  for name in names {
    let native = try #require(ProgramArtwork.nativeGlyph(name), "Missing Rex glyph for \(name)")
    #expect(native.isValid)
    #expect(ProgramArtwork.image(name, glyph: true) === native)
    if ProgramTilePaint.silhouettes[name] != nil {
      #expect(ProgramArtwork.nativeGlyph(name, silhouette: true)?.isValid == true)
    }
    for dark in [false, true] {
      try checkMark(name, dark: dark)
    }
  }
  guard let path = ProcessInfo.processInfo.environment["SAURUS_ICON_PROOF"] else { return }
  let grid = ImageRenderer(
    content: VStack(spacing: 1) {
      ForEach(Array(stride(from: 0, to: names.count, by: 13)), id: \.self) { start in
        HStack(spacing: 1) {
          ForEach(Array(names[start...].prefix(13)), id: \.self) { name in
            VStack(spacing: 2) {
              HStack(spacing: 0) {
                AppTile(program: name, dark: false, slug: name).padding(4).background(.white)
                AppTile(program: name, dark: true, slug: name).padding(4).background(.black)
              }
              Text(name).font(.system(size: 7)).foregroundStyle(.black).lineLimit(1)
                .minimumScaleFactor(0.7)
            }.frame(width: 64).background(Color(white: 0.94))
          }
        }
      }
    })
  grid.scale = 2
  let image = try #require(grid.cgImage)
  let url = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("grid.png")
  let data = try #require(
    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
  try data.write(to: url)
}

// Inspect only the central mark. A visible rim can hide a blank or
// low-contrast glyph if the test measures the whole tile.
@MainActor private func checkMark(_ name: String, dark: Bool) throws {
  let render = ImageRenderer(content: AppTile(program: name, dark: dark, slug: name))
  render.scale = 2
  let image = try #require(render.cgImage)
  #expect(image.width == 40 && image.height == 32)
  let bitmap = NSBitmapImageRep(cgImage: image)
  var low = [CGFloat](repeating: 1, count: 3)
  var high = [CGFloat](repeating: 0, count: 3)
  var black = 0
  for y in 6..<26 {
    for x in 10..<30 {
      guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
      let rgb = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
      for i in rgb.indices {
        low[i] = min(low[i], rgb[i])
        high[i] = max(high[i], rgb[i])
      }
      if pixel.redComponent < 0.1 { black += 1 }
    }
  }
  let contrast = (0..<3).map { high[$0] - low[$0] }.max() ?? 0
  let minimum = ["bun", "opencode", "redis"].contains(name) ? 0.5 : 0.1
  #expect(contrast > minimum, "Faint or missing \(name) glyph, dark = \(dark)")
  if name == "pi" {
    // At 2x the original symbol occupies 160 pixels in both appearances.
    #expect((140...165).contains(black), "Pi strokes blurred or scaled, dark = \(dark)")
  }
}

@Test @MainActor func programIconPreview() throws {
  _ = NSApplication.shared
  #expect(ProgramArtwork.image("../../app") == nil)
  #expect(ProgramArtwork.nativeGlyph("../terminal") == nil)
  guard let path = ProcessInfo.processInfo.environment["SAURUS_ICON_PROOF"] else { return }
  for name in ProgramArtwork.sharedColors.keys {
    for glyph in [true, false] {
      let image = ProgramArtwork.image(name, glyph: glyph)
      if !glyph, image == nil, ProgramArtwork.nativeGlyph(name) != nil { continue }
      let art = try #require(image)
      #expect(art.size.width > 0 && art.size.height > 0)
      if !glyph { #expect(art.size.width == art.size.height) }
    }
  }
  let ws = Workspace()
  ws.prefs = [SidebarGrid.key: "13"]
  ws.dayTheme = "Buttercream Diner"
  ws.dark = false
  ws.horizontal = false
  ws.local.connected = true
  let examples = [
    ("pi", "Pi - planning"), ("codex", "Fix agent tests"), ("zsh", "zsh ~/projects"),
    ("zsh", "Repair layout"), ("claude", "Build dashboard"), ("agy", "Antigravity"),
    ("nvim", "nvim main.swift"), ("git", "git log"), ("python3", "python3 ~/work"),
  ]
  let rows: [Object] = examples.enumerated().map { i, example in
    let blocks: [Object] = (0..<(i == 3 ? 3 : 1)).map { j in
      [
        "block_id": "b\(i)-\(j)", "program": "zsh", "foreground": ["name": example.0],
        "session_id": "work", "window_id": "\(i)", "creator_name": "com.superlogical.terminal",
      ]
    }
    return [
      "window_id": "\(i)", "focused_block_id": "b\(i)-0", "label": example.1,
      "layers": [["layer_id": "l\(i)", "blocks": blocks]],
    ]
  }
  ws.local.sessions = [Session(["session_id": "work", "windows": rows, "active_window_id": "1"])]
  ws.local.active = "work"
  for dark in [false, true] {
    ws.dark = dark
    ws.nightTheme = "Charcoal Atelier"
    let view = ImageRenderer(
      content: VStack(spacing: 2) {
        ForEach(ws.local.sessions[0].tabs) { tab in TabRow(ws: ws, h: ws.local, tab: tab).appearance
        }
      }.padding(10).frame(width: 167).background(ws.tabStrip)
        .environment(\.colorScheme, dark ? .dark : .light))
    view.scale = 2
    let image = try #require(view.cgImage)
    let rep = NSBitmapImageRep(cgImage: image)
    let data = try #require(rep.representation(using: .png, properties: [:]))
    let url = URL(fileURLWithPath: path)
    try data.write(to: dark ? url.deletingPathExtension().appendingPathExtension("dark.png") : url)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PROGRAM_LAB"] != nil))
@MainActor func desktopProgramTransitions() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let root = try #require(env["SAURUS_PROGRAM_LAB"])
  let ws = Workspace(helperURL: helper)
  ws.prefs = [:]
  var sounds = [String]()
  ws.playActivitySound = { name, _ in sounds.append(name) }
  ws.start()
  defer { ws.stop() }
  let h = ws.local
  func wait(_ expected: String) async throws {
    for _ in 0..<240 {
      if h.connected, let block = h.block, h.icon(for: block) == expected { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain:
        "Expected \(expected), got \(h.block.map { h.icon(for: $0) } ?? "-") \(ws.notice) \(h.status)",
      code: 1)
  }
  try await wait("shell")
  let id = try #require(h.block?.id)
  #expect((h.legacyProbe != nil) == (env["SAURUS_LEGACY_LAB"] == "1"))
  for (exe, slug) in [
    ("pi", "pi"), ("codex", "codex"), ("claude", "claude-code"),
    ("agy", "antigravity"), ("nvim", "neovim"),
  ] {
    sounds.removeAll()
    h.terminal("write", ["data": "\(root)/\(exe)\r"])
    try await wait(slug)
    #expect(sounds.isEmpty)
    if exe == "codex" {
      for _ in 0..<60 {
        if h.block?.app == "codex" { break }
        try await Task.sleep(for: .milliseconds(25))
      }
      #expect(h.block?.app == "codex")
    }
    if exe == "nvim" && env["SAURUS_LEGACY_LAB"] != "1" {
      for _ in 0..<80 {
        if h.block?.app == "codex" && h.block?.title == "Editing notes" { break }
        try await Task.sleep(for: .milliseconds(25))
      }
      #expect(h.block?.app == "codex")
      #expect(h.block?.state == "working")
      #expect(h.block?.name == "Editing notes")
      #expect(h.block?.iconName == "neovim")
    }
    #expect(h.block?.id == id)
    h.terminal("write", ["data": "\r"])
    try await wait("shell")
    if env["SAURUS_LEGACY_LAB"] != "1" {
      let tab = try #require(h.tab)
      let agent = exe != "nvim"
      #expect(sounds == (agent ? ["success"] : []), "Exited \(exe)")
      #expect(ws.tabIndicator(h, tab) == (agent ? .program("done") : nil), "Exited \(exe)")
      #expect(ws.trailingActivity(h, tab) == nil)
      ws.select(h, tab)
      #expect(!ws.tabUnread(h, tab))
    }
  }
  if env["SAURUS_LEGACY_LAB"] != "1" {
    let python = try #require(env["SAURUS_PYTHON"])
    h.terminal("write", ["data": "'\(python)' -u '\(root)/workbench.py'\r"])
    try await wait("python")
    #expect(h.block?.program == "workbench.py")
    h.terminal("write", ["data": "\r"])
    try await wait("shell")
    #expect(sounds.isEmpty)
  }
  #expect(h.block?.id == id)
}

@Test func nestedReportsAndScriptNames() {
  for (name, icon) in [("nvim", "neovim"), ("tmux: client", "shell"), ("emacs", "emacs")] {
    let pane = Block([
      "program": name, "app": "claude", "title": "Editing notes", "status_title": "Review",
      "message": "Approve", "state": "blocked",
    ])
    #expect(pane.program == name && pane.iconName == icon)
    #expect(pane.name == "Editing notes" && pane.message == "Approve" && pane.state == "blocked")
  }
  for runtime in ["python3.10", "node", "bun", "ruby3.1", "php8.2"] {
    let fg = ["name": runtime, "script": "/tmp/work/runner"]
    #expect(Block(["foreground": fg]).name == "runner")
    let agent = Block(["foreground": fg, "app": "codex", "status_title": "Review"])
    #expect(agent.program == "codex" && agent.iconName == "codex" && agent.name == "Review")
  }
}
