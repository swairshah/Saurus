import SwiftUI
import Testing

@testable import Saurus

// Render the real view without connecting to a user's running terminal.
@Test @MainActor func canvasReferenceImage() throws {
  let workspace = Workspace()
  workspace.dayTheme = "Buttercream Diner"
  workspace.nightTheme = "Charcoal Atelier"
  workspace.prefs = ["interface.appearance.tint": "true", "terminal.colors.display_p3": "false"]
  let sampler = CanvasSampler()
  sampler.refresh(workspace.host, [], priority: [])
  var tabs = [Object]()
  let names = [
    "Build", "zsh", "Source changes", "Test server", "Notes", "Session activity", "Process list",
    "Client output", "zsh",
  ]
  let paths = [
    "~/code/saurus", "~/work", "~/code/saurus", "~/demo", "~/docs/overview", "~/work", "~/work",
    "~/code/saurus", "~/docs",
  ]
  for (i, name) in names.enumerated() {
    let id = "block:\(i)"
    let window = "window:\(i)"
    let block: Object = [
      "block_id": id, "cwd": paths[i], "session_id": "session:local", "window_id": window,
      "program": "zsh", "title": name,
    ]
    let layer: Object = [
      "layer_id": "layer:\(i)", "kind": "tiled", "blocks": [block], "layout": ["block_id": id],
    ]
    tabs.append(["window_id": window, "focused_block_id": id, "layers": [layer]])
    var screen = CanvasScreen(size: [
      "columns": i % 2 == 0 ? 104 : 112, "rows": i % 3 == 0 ? 50 : 48,
    ])
    var lines = ["\u{1b}[36m\(paths[i])\u{1b}[0m  \u{1b}[35m main\u{1b}[0m", "❯ \(name)"]
    if name != "zsh" {
      for j in 1...((i * 5 + 17) % 41 + 5) {
        let words = [
          "Saurus", "terminal", "split", "workspace", "pane", "client", "session", "version",
          "connection", "listen", "start", "action",
        ]
        let text = (0..<((j * 7 + i * 3) % 11 + 2)).map { words[($0 + j) % words.count] }.joined(
          separator: " ")
        if i == 2 || i == 0 {
          lines.append("\u{1b}[\(j%3==0 ? 31:32)m\(j) \(text)\u{1b}[0m")
        } else {
          lines.append(text)
        }
      }
    }
    screen.read(lines.joined(separator: "\r\n"))
    sampler.screens[id] = screen
  }
  workspace.host.sessions = [
    Session(["session_id": "session:local", "active_window_id": "window:1", "windows": tabs])
  ]
  workspace.host.active = "session:local"
  let canvas = TerminalCanvas(ws: workspace, sampler: sampler).frame(width: 1160, height: 765)
  let renderer = ImageRenderer(content: canvas.environment(\.colorScheme, .dark))
  for dark in [true, false] {
    workspace.dark = dark
    renderer.content = canvas.environment(\.colorScheme, dark ? .dark : .light)
    let image = try #require(renderer.cgImage)
    #expect(image.width == 1160 && image.height == 765)
    #expect(sampler.screens.count == names.count)
    let pixels = NSBitmapImageRep(cgImage: image)
    try checkPixel(pixels, 1, 1, workspace.chrome)
    try checkPixel(pixels, 180, 222, workspace.background)
    var green = 0
    var red = 0
    for y in 59..<210 {
      for x in 35..<232 {
        guard let pixel = pixels.colorAt(x: x, y: y) else { continue }
        if pixel.greenComponent - pixel.redComponent > (dark ? 0.04 : 0.12) { green += 1 }
        if pixel.redComponent - pixel.greenComponent > 0.12 { red += 1 }
      }
    }
    #expect(green > 100)
    #expect(red > 50)
    let key = dark ? "SAURUS_CANVAS_RENDER" : "SAURUS_CANVAS_LIGHT_RENDER"
    if let path = ProcessInfo.processInfo.environment[key] {
      let data = try #require(pixels.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: path))
    }
  }
}

@MainActor private func checkPixel(
  _ pixels: NSBitmapImageRep, _ x: Int, _ y: Int, _ expected: Color,
  sourceLocation: SourceLocation = #_sourceLocation
) throws {
  // The bitmap already contains sRGB samples. AppKit wraps them in a
  // calibrated NSColor, so converting a second time would change the values.
  let pixel = try #require(pixels.colorAt(x: x, y: y))
  let goal = try #require(NSColor(expected).usingColorSpace(.sRGB))
  let difference = max(
    abs(pixel.redComponent - goal.redComponent),
    abs(pixel.greenComponent - goal.greenComponent), abs(pixel.blueComponent - goal.blueComponent))
  #expect(
    difference < 0.02, "At (\(x), \(y)) got \(pixel), expected \(goal)",
    sourceLocation: sourceLocation)
}

@Test @MainActor func canvasRecolorsCachedGridAtBothZoomLevels() throws {
  let ws = Workspace()
  ws.dayTheme = "Buttercream Diner"
  ws.nightTheme = "Charcoal Atelier"
  ws.prefs = [
    "terminal.colors.display_p3": "false", "terminal.colors.bold_bright": "dark_themes",
    "themes.dark.extended_palette": "true", "themes.light.extended_palette": "false",
  ]
  // Each pair of spaces makes a solid sample. Reverse video puts text colors
  // on the paper so these checks are independent of glyph rasterization.
  var screen = CanvasScreen(size: ["columns": 14, "rows": 4])
  screen.read(
    "\u{1b}[1;7;31m  \u{1b}[0;44m  \u{1b}[0;48;2;38;5;16m  \u{1b}[0;48;5;20m  "
      + "\u{1b}[0;7;38;2;255;0;0m  \u{1b}[0;7;38;5;20m  \u{1b}[0m  \r\n\u{1b}[3;4;9mHello")
  for dark in [true, false] {
    ws.dark = dark
    let theme = ws.definition(dark: dark)
    let blue = dark ? try #require(theme.palette[20]) : "0000D7"
    for force in [false, true] {
      ws.prefs["terminal.colors.palette"] = String(force)
      let appearance = TerminalSnapshotStyle(ws)
      let expected = [
        try #require(theme.palette[dark ? 9 : 1]), try #require(theme.palette[4]), "260510", blue,
        force ? try #require(theme.palette[1]) : "FF0000",
        force ? try #require(theme.palette[0]) : blue, theme.background,
      ]
      for height in [4, 24] {
        let preview = CanvasPreview(screen: screen, appearance: appearance)
          .frame(width: 168, height: CGFloat(4 * height))
        let pixels = NSBitmapImageRep(
          cgImage: try #require(ImageRenderer(content: preview).cgImage))
        for (index, hex) in expected.enumerated() {
          try checkPixel(pixels, 12 + 24 * index, height / 2, Color(terminalHex: hex))
        }
      }
    }
  }
}
