import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func sidebarAppearanceAndOrder() throws {
  _ = NSApplication.shared
  func make(_ dark: Bool) -> Workspace {
    let ws = Workspace()
    ws.prefs = [:]
    ws.dayTheme = "Coastal Linen"
    ws.nightTheme = "Charcoal Atelier"
    ws.dark = dark
    ws.horizontal = false
    ws.local.connected = true
    let studio = Host("studio", "Studio", "ssh://studio.example.test")
    studio.connected = true
    studio.record["icon"] = "macmini"
    ws.hosts.append(studio)
    func session(_ label: String, _ entries: [(String, String, String)]) -> Session {
      var windows: [Object] = []
      for (index, row) in entries.enumerated() {
        let key = "\(label)-\(index)"
        let block: Object = [
          "session_id": label, "block_id": "b-\(key)", "window_id": key, "program": row.0,
          "label": row.1, "cwd": row.2, "creator_name": "com.superlogical.terminal",
        ]
        windows.append([
          "window_id": key, "focused_block_id": "b-\(key)",
          "layers": [["layer_id": "l-\(key)", "blocks": [block]]],
        ])
      }
      return Session(["session_id": label, "label": label, "windows": windows])
    }
    ws.local.sessions = [
      session(
        "work",
        [("zsh", "", "~/work/website"), ("npm", "npm run dev", ""), ("Pi", "Pi - tests", "")]),
      session(
        "server",
        [
          ("Codex", "Refactor layout", ""), ("zsh", "", "~/work/server/release"),
          ("Claude", "Build notes", ""),
        ]),
      session("Quick Terminal", [("zsh", "", "/tmp")]),
    ]
    ws.local.active = "server"
    studio.sessions = [
      session(
        "lab", [("ssh", "", "~/build"), ("python3", "python3", ""), ("git", "git status", "")])
    ]
    ws.unread.insert("server-2")
    return ws
  }
  let light = make(false)
  let dark = make(true)
  #expect(light.tabOrder.count == 9)
  #expect(light.sidebarSessions(on: light.local).map(\.id) == ["work", "server"])
  #expect(light.tabOrder.last?.1.id == "lab-2")
  #expect(light.tab?.id == "server-0")
  #expect(TabProgram("/usr/bin/python3 -m http.server") == .python)
  #expect(TabProgram("pine") == .shell)
  #expect(TabProgram("π") == .pi)
  #expect(MenuSnapshot(light).offersHosts)
  let layout = HStack(spacing: 0) {
    Sidebar(ws: light).frame(width: 167, height: 556)
      .background(light.chrome).environment(\.colorScheme, .light)
    Sidebar(ws: dark).frame(width: 167, height: 556)
      .background(dark.chrome).environment(\.colorScheme, .dark)
  }
  let view = NSHostingView(rootView: layout)
  view.frame = CGRect(x: 0, y: 0, width: 334, height: 556)
  view.layoutSubtreeIfNeeded()
  #expect(view.fittingSize == CGSize(width: 334, height: 556))
  let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
  view.cacheDisplay(in: view.bounds, to: image)
  if let path = ProcessInfo.processInfo.environment["SAURUS_SIDEBAR_RENDER"] {
    let data = try #require(image.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: path))
  }
  light.hiddenHosts.insert("studio")
  #expect(light.tabOrder.count == 6)
  light.isQuick = true
  light.local.active = "Quick Terminal"
  #expect(light.tabOrder.count == 1)
}
