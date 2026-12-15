import SwiftUI
import Testing

@testable import Saurus

// Render the real view without connecting to a user's running terminal.
@Test @MainActor func canvasReferenceImage() throws {
  let workspace = Workspace()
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
  let renderer = ImageRenderer(content: canvas)
  let image = try #require(renderer.cgImage)
  #expect(image.width == 1160 && image.height == 765)
  let data = try #require(
    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
  #expect(sampler.screens.count == names.count)
  let pixels = NSBitmapImageRep(cgImage: image)
  var green = 0
  var red = 0
  for y in 59..<210 {
    for x in 35..<232 {
      guard let pixel = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
      if pixel.greenComponent - pixel.redComponent > 0.12 { green += 1 }
      if pixel.redComponent - pixel.greenComponent > 0.12 { red += 1 }
    }
  }
  #expect(green > 100 && red > 50)
  if let path = ProcessInfo.processInfo.environment["SAURUS_CANVAS_RENDER"] {
    try data.write(to: URL(fileURLWithPath: path))
  }
}
