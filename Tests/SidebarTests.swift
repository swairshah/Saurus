import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func sidebarBackgroundContinuesAroundPaneCorners() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.horizontal = false
  ws.sidebar = true
  ws.width = 167
  ws.local.connected = true
  for theme in TerminalSchemes.all {
    for (right, wide) in [(false, false), (false, true), (true, false), (true, true)] {
      ws.prefs = [
        ToolbarLayout.key: right ? "right" : "left", "interface.appearance.style": "classic",
        "interface.appearance.tint": "true", "terminal.colors.display_p3": String(wide),
      ]
      ws.dark = theme.dark
      ws.theme = theme.name
      let layout = HStack(spacing: 0) {
        if !right { SlidingSidebar(ws: ws) }
        RoundedRectangle(cornerRadius: 10).fill(ws.background).padding(.vertical, 8)
        if right { SlidingSidebar(ws: ws) }
      }.frame(width: 440, height: 220)
        .background { ws.workspaceBackdrop }
        .overlay(alignment: .topLeading) {
          // Render the expected color through the same display profile as the workspace.
          Color(terminalHex: theme.sidebar, wide: true).frame(width: 8, height: 8)
        }.environment(\.colorScheme, theme.dark ? .dark : .light)
      let view = NSHostingView(rootView: layout)
      view.frame = CGRect(origin: .zero, size: view.fittingSize)
      view.layoutSubtreeIfNeeded()
      let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: image)
      func pixel(_ x: Int) throws -> NSColor {
        try #require(image.colorAt(x: x * image.pixelsWide / 440, y: 4 * image.pixelsHigh / 220))
      }
      let edge = right ? 440 - Int(ws.width) : Int(ws.width)
      let expected = try pixel(4)
      for x in [edge - 4, edge, edge + 4] {
        #expect(try pixel(x) == expected, "\(theme.name) at x=\(x), edge=\(edge)")
      }
    }
  }
}

@Test @MainActor func sidebarAppearanceAndOrder() throws {
  _ = NSApplication.shared
  func make(_ dark: Bool) -> Workspace {
    let ws = Workspace()
    ws.prefs = [SidebarGrid.key: "13"]
    ws.dayTheme = "Coastal Linen"
    ws.nightTheme = "Charcoal Atelier"
    ws.dark = dark
    ws.horizontal = false
    ws.hostFilter = .all
    ws.local.connected = true
    let studio = Host("studio", "Studio", "ssh://studio.example.test")
    studio.connected = true
    studio.record["icon"] = "desktopcomputer"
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
      .background { light.workspaceBackdrop }.environment(\.colorScheme, .light)
    Sidebar(ws: dark).frame(width: 167, height: 556)
      .background { dark.workspaceBackdrop }.environment(\.colorScheme, .dark)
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
  let butter = make(false)
  butter.dayTheme = "Buttercream Diner"
  butter.local.active = "work"
  let row = try #require(butter.tab)
  let preview = NSHostingView(
    rootView: VStack(spacing: 2) {
      TabRow(ws: butter, h: butter.local, tab: row)
      TabRow(ws: butter, h: butter.local, tab: butter.local.sessions[0].tabs[1])
    }.padding(10).frame(width: 167).background(butter.tabStrip).environment(\.colorScheme, .light))
  preview.frame = CGRect(origin: .zero, size: preview.fittingSize)
  preview.layoutSubtreeIfNeeded()
  let rep = try #require(preview.bitmapImageRepForCachingDisplay(in: preview.bounds))
  preview.cacheDisplay(in: preview.bounds, to: rep)
  if let path = ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] {
    try rep.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: path).appendingPathComponent("buttercream-tabs.png"))
  }
  func pixel(_ x: Int, _ y: Int) throws -> [Int] {
    let c = try #require(
      rep.colorAt(x: x * rep.pixelsWide / 167, y: y * rep.pixelsHigh / 82)?.usingColorSpace(
        .displayP3))
    return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
  }
  let strip = try pixel(3, 69)
  let fill = try pixel(86, 15)
  #expect(zip(strip, [243, 237, 218]).allSatisfy { abs($0 - $1) <= 2 }, "strip \(strip)")
  #expect(zip(fill, [252, 248, 234]).allSatisfy { abs($0 - $1) <= 2 }, "selected \(fill)")
  #expect(try pixel(86, 35) == fill)
  let selected = try #require(dark.tab)
  let charcoal = ImageRenderer(
    content: TabRow(ws: dark, h: dark.local, tab: selected).appearance
      .padding(10).frame(width: 167).background(dark.tabStrip).environment(\.colorScheme, .dark))
  charcoal.scale = 2
  let bitmap = NSBitmapImageRep(cgImage: try #require(charcoal.cgImage))
  func gray(_ y: Int) -> Int {
    var samples = Array(repeating: 0, count: bitmap.samplesPerPixel)
    bitmap.getPixel(&samples, atX: 170, y: y)
    return samples[0]
  }
  // The Charcoal selection has a dark edge and a one-level lift, with no white rim.
  #expect(gray(0) == 18)
  #expect(gray(28) == 19)
  let edge = (17...22).map(gray)
  #expect(edge.contains { $0 < 18 } && edge.allSatisfy { $0 <= 19 }, "dark tab edge \(edge)")
  light.hostFilter = .only(["local"])
  #expect(light.tabOrder.count == 6)
  light.isQuick = true
  light.local.active = "Quick Terminal"
  #expect(light.tabOrder.count == 1)
}

@Test @MainActor func sidebarHostSpacing() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.horizontal = false
  ws.hostFilter = .all
  ws.hosts.append(Host("second", "Studio", "ssh://studio.example.test"))
  for host in ws.hosts {
    host.connected = true
    host.sessions = [Session([
      "session_id": host.id + "-session", "label": host.label,
      "windows": [["window_id": host.id + "-tab", "label": "Test"]],
    ])]
  }
  func height(_ grid: SidebarGrid) -> CGFloat {
    let sidebar = Sidebar(ws: ws)
    let view = NSHostingView(rootView: VStack(spacing: grid.gap) {
      sidebar.hostList(SidebarHosts(ws))
    }.frame(width: 180))
    return view.fittingSize.height
  }
  for size in SidebarGrid.limits {
    ws.prefs = [SidebarGrid.key: String(size)]
    let grid = ws.sidebarGrid
    let section = grid.host + grid.gap + grid.heading + grid.pitch
    ws.hostFilter = .all
    #expect(abs(height(grid) - (2 * section + grid.gap + grid.hostSpacing)) <= 0.5)
    ws.hostFilter = .only(["second"])
    #expect(height(grid) == section)
    ws.hostFilter = .only([ws.local.id])
    #expect(height(grid) == section)
    ws.hostFilter = .all
    let remote = ws.hosts.removeLast()
    #expect(height(grid) == grid.heading + grid.pitch)
    // Removing the last remote must also reveal a previously collapsed Mac.
    ws.collapsed.insert(ws.local.id)
    #expect(height(grid) == grid.heading + grid.pitch)
    ws.collapsed.remove(ws.local.id)
    ws.hosts.append(remote)
    let tabToHost = grid.row / 2 + grid.gap + grid.hostSpacing + (grid.host + grid.hostLabelInset) / 2
    let hostToSession = (grid.host - grid.hostLabelInset) / 2 + grid.gap + grid.heading / 2
    #expect(tabToHost > grid.pitch && hostToSession < grid.pitch)
    if size == 13 {
      #expect(tabToHost == 46)
      #expect(hostToSession == 26)
    }
  }
}

@Test @MainActor func sidebarSizingAndDragThresholds() throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = [:]
  #expect(ws.sidebarGrid == SidebarGrid(Int(NSFont.preferredFont(forTextStyle: .body).pointSize.rounded())))
  let setting = try #require(preferences.first { $0.id == SidebarGrid.key })
  #expect(setting.limits == 13...15)
  #expect(ws.choices().first { $0.id == setting.action }?.title == "Change Sidebar Text Size")
  ws.systemSidebarSize = 15
  #expect(ws.option(setting.id) == "15")
  ws.prefs[setting.id] = "9"
  #expect(ws.option(setting.id) == "13")
  ws.prefs[setting.id] = "20"
  #expect(ws.option(setting.id) == "15")

  let session = Session(["session_id": "s", "windows": [["window_id": "a"], ["window_id": "b"]]])
  let tab = try #require(session.tabs.first)
  for (points, firstY, height, icon) in [(13, 76, 30, 20), (14, 78, 32, 20), (15, 80, 35, 22)] {
    ws.prefs[setting.id] = String(points)
    let grid = ws.sidebarGrid
    #expect(grid.font == CGFloat(points))
    #expect(grid.row == CGFloat(height))
    #expect(grid.pitch == CGFloat(height + 2))
    #expect(grid.iconWidth == CGFloat(icon))
    #expect(grid.scale == CGFloat(points) / 13)
    let vertical = NSHostingView(rootView: TabRow(ws: ws, h: ws.local, tab: tab).frame(width: 167))
    let horizontal = NSHostingView(
      rootView: TabRow(ws: ws, h: ws.local, tab: tab, horizontalBar: true).frame(width: 175))
    #expect(vertical.fittingSize.height == CGFloat(height))
    #expect(horizontal.fittingSize.height == 30)
    let header = NSHostingView(
      rootView: GroupLine(
        grid: grid, ink: ws.ink, label: "work", icon: "", plusTitle: "New Tab", collapsed: true,
        toggle: {}, add: {}
      ).frame(width: 167))
    #expect(SidebarGrid.top + header.fittingSize.height + grid.gap == CGFloat(firstY))
    var drag = try #require(
      SidebarReorder(
        host: "local", generation: 1, sessions: [session], collapsed: [], id: tab.id, group: false,
        horizontal: false, grid: grid))
    drag.move(by: grid.pitch / 2 - 0.5)
    #expect(drag.result == nil)
    drag.move(by: grid.pitch / 2)
    #expect(drag.result?.method == "session.move_window")
    #expect(drag.displacement("b") == -grid.pitch)
    let sessionDrag = try #require(
      SidebarReorder(
        host: "local", generation: 1, sessions: [session], collapsed: [], id: session.id, group: true,
        horizontal: false, grid: grid))
    #expect(sessionDrag.origin.height == header.fittingSize.height + grid.gap + 2 * grid.pitch)
  }
  ws.prefs[setting.id] = nil
  ws.systemSidebarSize = 14
  #expect(ws.sidebarGrid == SidebarGrid(14))
}

@Test @MainActor func sidebarHostFiltersFollowConnectionsAndPersist() throws {
  let suite = "saurus.tests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  func make() -> Workspace {
    let ws = Workspace(hostPreferences: HostPreferences(defaults))
    let a = Host("alpha", "Same label", "unix:///tmp/a")
    let b = Host("beta", "Same label", "unix:///tmp/b")
    ws.hosts = [ws.local, a, b]
    for h in ws.hosts {
      h.connected = h !== b
      h.sessions = [
        Session(["session_id": h.id, "label": "work", "windows": [["window_id": h.id + "-tab"]]])
      ]
    }
    return ws
  }
  let ws = make()
  let a = ws.hosts[1]
  let b = ws.hosts[2]
  #expect(ws.hostFilter == .all)
  #expect(ws.sidebarHosts.map(\.id) == ["local", "alpha", "beta"])
  ws.chooseHosts(.online)
  #expect(ws.sidebarHosts.map(\.id) == ["local", "alpha"])
  b.connected = true
  a.connected = false
  #expect(ws.sidebarHosts.map(\.id) == ["local", "beta"])
  #expect(make().hostFilter == .online)
  ws.toggleHostVisibility(ws.local)
  #expect(ws.hostFilter == .only(["beta"]))
  #expect(ws.tabOrder.map { $0.1.id } == ["beta-tab"])
  ws.toggleHostVisibility(a)
  #expect(ws.sidebarHosts.map(\.id) == ["alpha", "beta"])
  let second = make()
  #expect(second.hostFilter == .only(["alpha", "beta"]))
  #expect(second.tabOrder.map { $0.1.id } == ["alpha-tab"])
  second.revealHost(second.local)
  #expect(second.sidebarHosts.count == 3)
  #expect(make().hostFilter == .only(["alpha", "beta"]))
  ws.chooseHosts(.only(["removed"]))
  #expect(ws.sidebarHosts.isEmpty)
  ws.chooseHosts(.only(["alpha"]))
  ws.toggleHostVisibility(a)
  #expect(make().hostFilter == .all)
  ws.chooseHosts(.only(["beta"]))
  ws.isQuick = true
  #expect(ws.sidebarHosts.map(\.id) == ["local"])
  defaults.set(Data("broken".utf8), forKey: "sidebarHostFilter")
  #expect(make().hostFilter == .all)
}

// AppKit uses a shared field editor and mouse tracking state in native event tests.
@Suite(.serialized) struct WorkspaceInteractionTests {
  @Test @MainActor func sidebarFilterPickerClicks() async throws {
    _ = NSApplication.shared
    let suite = "saurus.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let ws = Workspace(hostPreferences: HostPreferences(defaults))
    ws.hosts += [Host("a", "Alpha", "unix:///tmp/a"), Host("b", "Beta", "unix:///tmp/b")]
    ws.local.connected = true
    let view = NSHostingView(rootView: SidebarHostPicker(ws: ws, open: .constant(true)))
    let size = view.fittingSize
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentView = view
    window.isExcludedFromWindowsMenu = true
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(80))
    view.layoutSubtreeIfNeeded()
    func click(_ x: CGFloat, _ y: CGFloat) async throws {
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let event = try #require(
          NSEvent.mouseEvent(
            with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        window.sendEvent(event)
      }
      try await Task.sleep(for: .milliseconds(35))
      view.layoutSubtreeIfNeeded()
    }
    try await click(80, 52)
    #expect(ws.hostFilter == .only(["a"]))
    try await click(20, 26)
    #expect(ws.hostFilter == .only(["a", "b"]))
    try await click(80, 108)
    #expect(ws.hostFilter == .online)
    try await click(80, 135)
    #expect(ws.hostFilter == .all)
  }
}

@Test @MainActor func sidebarHostGroupsAndFiltering() throws {
  _ = NSApplication.shared
  let suite = "saurus.tests." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let settings = HostPreferences(defaults)
  let ws = Workspace(hostPreferences: settings)
  ws.horizontal = false
  ws.prefs = [SidebarGrid.key: "14"]
  let paused = Host("a", "Studio", "unix:///tmp/a")
  let failed = Host("b", "Build", "unix:///tmp/b")
  let lab = Host("c", "Lab", "unix:///tmp/c")
  ws.hosts = [ws.local, paused, failed, lab]
  ws.local.connected = true
  settings.pause(paused.id, true)
  failed.status = "Connection timed out"
  lab.connected = true
  let pane: Object = [
    "block_id": "pane", "state": "working", "program": "zsh", "cwd": "/tmp/Saurus",
  ]
  let session: Object = [
    "session_id": "lab", "label": "tools",
    "windows": [
      ["window_id": "one", "layers": [["blocks": [pane]]]], ["window_id": "two", "label": "Notes"],
    ] as [Object],
  ]
  lab.sessions = [Session(session)]
  let listing = SidebarHosts(ws)
  #expect(listing.disconnected.map(\.id) == ["a"])
  #expect(listing.sections.map(\.id) == ["local", "b", "c"])
  #expect(listing.sections.first?.sessions.isEmpty == true)
  #expect(listing.emptyMessage.isEmpty)
  if let path = ProcessInfo.processInfo.environment["SAURUS_HOST_PROOF"] {
    let view = NSHostingView(
      rootView: Sidebar(ws: ws).frame(width: 167, height: 472).background { ws.workspaceBackdrop })
    view.frame = CGRect(origin: .zero, size: view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
  ws.collapsed = ["c", "lab"]
  ws.filter = "sAURuS"
  #expect(SidebarHosts(ws).sections.map(\.id) == ["c"])
  #expect(SidebarHosts(ws).sections.first?.sessions.first?.tabs.map(\.id) == ["one"])
  ws.filter = "tools"
  #expect(SidebarHosts(ws).sections.first?.sessions.first?.tabs.count == 2)
  ws.activity = true
  #expect(ws.activityPriority)
  #expect(SidebarHosts(ws).programs.flatMap(\.items).map(\.pane.id) == ["pane"])
  ws.filter = "missing"
  #expect(SidebarHosts(ws).emptyMessage == "No matching tabs")
  ws.filter = ""
  ws.hostFilter = .only(["local"])
  #expect(SidebarHosts(ws).emptyMessage == "No activity")
  ws.hostFilter = .online
  ws.local.connected = false
  lab.connected = false
  #expect(SidebarHosts(ws).emptyMessage == "No online hosts")
  #expect(ws.collapsed == ["c", "lab"])
  #expect(lab.sessions.first?.tabs.count == 2)
}
