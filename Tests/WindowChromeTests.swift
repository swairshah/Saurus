import AppKit
import SwiftUI
import Testing

@testable import Saurus

@Test func freshWindowFitsAvailableScreen() {
  // WindowServer bounds from fresh Rex profiles on the same Retina display
  // as the Dock changed height. Round only after fitting both axes.
  for (available, width, height) in [(884, 1098, 707), (885, 1099, 708),
                                     (886, 1101, 709), (888, 1103, 710)] {
    let screen = CGSize(width: 1512, height: available)
    #expect(WorkspaceChrome.initialSize(in: screen) == CGSize(width: width, height: height))
  }
  let narrow = WorkspaceChrome.initialSize(in: CGSize(width: 1000, height: 1600))
  #expect(narrow.width == 800 && narrow.height == 515)
  #expect(WorkspaceChrome.initialSize(in: .zero) == CGSize(width: 1098, height: 707))
}

@Test @MainActor func horizontalTabsShareTheStripBeforeScrolling() {
  // In a 1098 pt window the tab strip runs from x=136 to x=980.
  let available: CGFloat = 844
  for fill in [false, true] {
    func width(_ count: Int) -> CGFloat {
      HorizontalTabs.width(available: available, count: count, fill: fill)
    }
    #expect(width(0) == 0)
    #expect(width(1) == (fill ? 844 : 240))
    #expect(width(3) == (fill ? CGFloat(842) / 3 : 240))
    #expect(width(4) == 210.25)
    #expect(width(13) == 64)
    #expect(width(14) == 64)
    for count in 4...13 {
      let total = width(count) * CGFloat(count) + HorizontalTabs.gap * CGFloat(count - 1)
      #expect(abs(total - available) < 0.01)
    }
    #expect(HorizontalTabs.width(available: 396, count: 6, fill: fill) == CGFloat(391) / 6)
    #expect(HorizontalTabs.width(available: 396, count: 7, fill: fill) == 64)
  }
}

// Load the real title bar and pane header in a private window. The position
// of each native control is measured in window coordinates, not local frames.
@Test @MainActor func windowControlAlignment() async throws {
  _ = NSApplication.shared
  let frame = CGRect(x: 0, y: 0, width: 840, height: 480)
  let window = NSWindow(
    contentRect: frame,
    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.appearance = NSAppearance(named: .aqua)
  defer {
    window.orderOut(nil)
    window.close()
  }

  let ws = Workspace()
  ws.prefs = [:]
  ws.width = 167
  ws.horizontal = false
  ws.headers = true
  ws.dayTheme = "Coastal Linen"
  ws.dark = false
  let block: Object = [
    "block_id": "shell", "window_id": "run", "session_id": "work",
    "creator_name": "com.superlogical.terminal", "program": "bash",
    "cwd": "~/Documents/ChatGPT/Saurus",
  ]
  let layer: Object = ["layer_id": "l", "blocks": [block]]
  let tab: Object = ["window_id": "run", "focused_block_id": "shell", "layers": [layer]]
  ws.local.sessions = [Session(["session_id": "work", "label": "work", "windows": [tab]])]
  ws.local.connected = true
  let pane = Pane(
    ws: ws, block: Block(block), surface: nil, focused: true, layer: Layer(layer), move: { _ in },
    finish: {})
  let host = NSHostingView(
    rootView: WindowChromeFixture(ws: ws, pane: pane).environment(\.colorScheme, .light))
  window.contentView = host
  window.orderBack(nil)
  // WindowProbe installs the toolbar on the next main queue turn. A busy
  // render pass can keep that turn queued after a fixed sleep has elapsed.
  for _ in 0..<150 {
    if ws.window === window && window.toolbar?.isVisible == true { break }
    try await Task.sleep(for: .milliseconds(20))
  }
  let root = try #require(host.superview)
  try #require(ws.window === window)
  let bar = try #require(window.toolbar)
  #expect(bar.isVisible)
  for (stage, open) in [("open", true), ("closed", false), ("compact", false), ("resized", true)] {
    ws.sidebar = open
    ws.prefs["interface.panes.density"] = stage == "compact" ? "compact" : "comfortable"
    if stage == "resized" { window.setContentSize(NSSize(width: 710, height: 400)) }
    try await Task.sleep(for: .milliseconds(100))
    root.layoutSubtreeIfNeeded()
    #expect(bar === window.toolbar)
    let center = window.frame.height - WorkspaceChrome.centerY
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      let button = try #require(window.standardWindowButton(kind))
      let rect = button.convert(button.bounds, to: nil)
      #expect(!button.isHiddenOrHasHiddenAncestor)
      #expect(abs(rect.midY - center) <= 1)
      #expect(rect.maxX < WorkspaceChrome.toggleX - 12)
      let point = CGPoint(x: rect.midX, y: center)
      #expect(root.hitTest(point) === button)
    }
    let toggle = NSPoint(x: WorkspaceChrome.toggleX, y: center)
    let hit = try #require(root.hitTest(toggle))
    #expect(hit === host || hit.isDescendant(of: host))
    if stage == "open" {
      let more = NSPoint(x: ws.width - 24, y: center)
      #expect(root.hitTest(more) is SidebarMoreButton)
      func click(_ x: CGFloat, _ y: CGFloat) throws -> Bool {
        let mouse = try #require(
          NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: x, y: window.frame.height - y),
            modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1,
            clickCount: 2, pressure: 1))
        return ws.handleTitlebarClick(mouse)
      }
      let original = window.frame
      #expect(try !click(WorkspaceChrome.toggleX, 26))
      #expect(try !click(147, 26))
      #expect(try !click(26, 26))
      #expect(try !click(42, 75))
      #expect(try click(45, 5))
      try await Task.sleep(for: .milliseconds(350))
      #expect(window.frame.width > original.width && window.frame.height > original.height)
      #expect(try click(85, 26))
      try await Task.sleep(for: .milliseconds(350))
      #expect(abs(window.frame.width - original.width) < 2)
      #expect(abs(window.frame.height - original.height) < 2)
    }
    if let path = ProcessInfo.processInfo.environment["SAURUS_WINDOW_RENDER"] {
      let bounds = NSRect(
        x: 0, y: root.bounds.height - 90, width: min(654, root.bounds.width), height: 90)
      let pixels = try #require(root.bitmapImageRepForCachingDisplay(in: bounds))
      root.cacheDisplay(in: bounds, to: pixels)
      let data = try #require(pixels.representation(using: .png, properties: [:]))
      try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("bar-" + stage + ".png"))
    }
  }
  WorkspaceChrome.configure(window, quick: false, compactCenter: WorkspaceChrome.tabCenter)
  // A late AppKit layout can move the buttons without posting a resize.
  // Reproduce the cold-launch offset before any user interaction.
  for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
    let button = try #require(window.standardWindowButton(kind))
    button.setFrameOrigin(button.frame.offsetBy(dx: -4, dy: 3).origin)
  }
  try await Task.sleep(for: .milliseconds(60))
  let first = try #require(window.standardWindowButton(.closeButton))
  let aligned = first.convert(first.bounds, to: nil)
  #expect(abs(aligned.midX - WorkspaceChrome.tabCenter) <= 0.5)
  #expect(abs(aligned.midY - (window.frame.height - WorkspaceChrome.tabCenter)) <= 0.5)
  for width in [710, 945, 820] {
    window.setContentSize(NSSize(width: width, height: 420))
    try await Task.sleep(for: .milliseconds(60))
    root.layoutSubtreeIfNeeded()
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      let button = try #require(window.standardWindowButton(kind))
      let rect = button.convert(button.bounds, to: nil)
      let y = window.frame.height - WorkspaceChrome.tabCenter
      #expect(abs(rect.midY - y) <= 0.5)
      if kind == .closeButton { #expect(abs(rect.midX - WorkspaceChrome.tabCenter) <= 0.5) }
      #expect(root.hitTest(NSPoint(x: rect.midX, y: y)) === button)
    }
  }
  WorkspaceChrome.configure(window, quick: false, compactCenter: nil)
  let close = try #require(window.standardWindowButton(.closeButton))
  let restored = close.convert(close.bounds, to: nil)
  #expect(abs(restored.midY - (window.frame.height - WorkspaceChrome.centerY)) <= 1)
}
private struct WindowChromeFixture: View {
  @ObservedObject var ws: Workspace
  let pane: Pane
  var body: some View {
    HStack(spacing: 0) {
      if ws.sidebar { Sidebar(ws: ws).frame(width: ws.width) }
      VStack(spacing: 0) {
        pane.header
        Spacer()
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ws.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10).strokeBorder(ws.ink.opacity(0.19), lineWidth: 0.85)
        )
        .padding(.leading, ws.sidebar ? 0 : 8).padding([.top, .bottom, .trailing], 8)
    }.background { ws.workspaceBackdrop }.background(WindowRef(ws: ws)).ignoresSafeArea(.container, edges: .top)
  }
}

@Test @MainActor func backgroundWindowDimsOnlyNavigation() throws {
  let ws = activityFixture()
  ws.width = 240
  ws.headers = true
  ws.local.sessions = [activitySession(["", "", "", ""])]
  let pane = Pane(ws: ws, block: try #require(ws.block), surface: nil, focused: true,
                  layer: try #require(ws.tab?.layers.first), move: { _ in }, finish: {})
  for dark in [true, false] {
    ws.dark = dark
    ws.theme = dark ? TerminalSchemes.defaultDark : TerminalSchemes.defaultLight
    for horizontal in [false, true] {
      ws.horizontal = horizontal
      ws.sidebar = !horizontal
      ws.prefs = [ToolbarLayout.key: horizontal ? "above" : "left",
                  "interface.appearance.style": "classic", "interface.appearance.tint": "true",
                  SidebarGrid.key: "13", "interface.tabs.count": "1"]
      let content = VStack(spacing: 0) {
        if horizontal { TopBar(ws: ws) }
        WindowChromeFixture(ws: ws, pane: pane)
      }.frame(width: 780, height: 236).background { ws.workspaceBackdrop }
        .environment(\.colorScheme, dark ? .dark : .light)
      let view = NSHostingView(rootView: content.environment(\.appearsActive, true))
      view.frame = CGRect(origin: .zero, size: view.fittingSize)
      func render(_ active: Bool) throws -> NSBitmapImageRep {
        view.rootView = content.environment(\.appearsActive, active)
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        if let dir = ProcessInfo.processInfo.environment["SAURUS_SETTINGS_PROOFS"] {
          let name = "navigation-\(ws.theme)-\(horizontal ? "above" : "left")-\(active).png"
          try image.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        return image
      }
      let front = try render(true)
      let back = try render(false)
      let restored = try render(true)
      func pixel(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> [Int] {
        let c = try #require(image.colorAt(x: x * image.pixelsWide / 780, y: y * image.pixelsHigh / 236)?
          .usingColorSpace(.displayP3))
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
      }
      let strip = try pixel(back, 125, 4)
      let expected = dark ? [10, 13, 18] : [249, 249, 249]
      #expect(zip(strip, expected).allSatisfy { abs($0 - $1) <= 2 }, "\(ws.theme) \(strip)")
      // Compare opacity in the bitmap's native blending space. Converting
      // Generic RGB to Display P3 after blending changes the midpoint.
      func contrast(_ image: NSBitmapImageRep, _ xs: Range<Int>, _ ys: Range<Int>) throws -> Int {
        func green(_ x: Int, _ y: Int) throws -> Int {
          let c = try #require(image.colorAt(x: x * image.pixelsWide / 780, y: y * image.pixelsHigh / 236))
          return Int((c.greenComponent * 255).rounded())
        }
        let base = try green(125, 4)
        var peak = 0
        for y in ys {
          for x in xs { peak = max(peak, abs(try green(x, y) - base)) }
        }
        return peak
      }
      let title = horizontal ? (182..<222, 13..<33) : (47..<85, 80..<101)
      let button = horizontal ? (750..<779, 10..<36) : (200..<236, 12..<40)
      for (x, y) in [title, button] {
        let full = try contrast(front, x, y)
        let dim = try contrast(back, x, y)
        #expect(full > 85 && abs(dim * 2 - full) < 10, "\(ws.theme) \(x) \(full) → \(dim)")
        #expect(try contrast(restored, x, y) == full)
      }
      let paneX = horizontal ? 42 : 274
      let paneY = horizontal ? 61 : 15
      let paneTitle = try contrast(front, paneX..<(paneX + 38), paneY..<(paneY + 20))
      #expect(paneTitle > 100)
      #expect(try contrast(back, paneX..<(paneX + 38), paneY..<(paneY + 20)) == paneTitle)
      #expect(try pixel(front, 500, 160) == pixel(back, 500, 160))
    }
  }
}

@Test @MainActor func compactWindowControlPlacement() {
  let ws = Workspace()
  ws.prefs = ["interface.panes.density": "compact"]
  ws.horizontal = true
  #expect(ws.compactButtonCenter == 20)
  #expect(ws.toolbarHeight == 40 && ws.tabHeight == 28)
  ws.horizontal = false
  #expect(ws.compactButtonCenter == 19 && ws.sidebarHeaderHeight == 33)
  ws.prefs["interface.panes.density"] = "comfortable"
  #expect(ws.compactButtonCenter == nil && ws.sidebarHeaderHeight == 44)
  ws.horizontal = true
  #expect(ws.compactButtonCenter == 23)
  #expect(ws.toolbarHeight == 46 && ws.tabHeight == 30)
}

@Test func toolbarLayoutRestoresSavedAndLegacyChoices() throws {
  let suite = "local.saurus.layout." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  #expect(ToolbarLayout.restore(nil, defaults: defaults) == "above")
  #expect(SidebarWidth.initial(in: defaults) == 240)
  defaults.set(true, forKey: "didOpenWorkspace")
  defaults.set(12, forKey: "fontSize")
  #expect(ToolbarLayout.restore(nil, defaults: defaults) == "above")
  defaults.removeObject(forKey: "horizontal")
  #expect(ToolbarLayout.restore(nil, defaults: defaults) == "left")
  defaults.set(179, forKey: "sidebarWidth")
  #expect(SidebarWidth.initial(in: defaults) == 179)
  for layout in ToolbarLayout.setting.options {
    #expect(ToolbarLayout.restore(layout, defaults: defaults) == layout)
  }
}

@Test @MainActor func switchingTabStylesRemembersTheSidebarEdge() {
  let defaults = UserDefaults.standard
  let saved = defaults.object(forKey: "hideHeaders")
  defer { defaults.set(saved, forKey: "hideHeaders") }
  let ws = activityFixture()
  ws.headers = true
  ws.perform("client.setting.interface.toolbar.layout", ["value": "above"])
  #expect(ws.horizontal && !ws.sidebar && !ws.bottomToolbar)
  for expected in ["left", "right", "above"] {
    ws.perform("client.setting.interface.toolbar.layout")
    #expect(ws.option(ToolbarLayout.key) == expected)
    #expect(ws.sidebar == (expected != "above"))
  }
  ws.perform("client.tab_style.toggle")
  #expect(ws.sidebar && ws.sidebarOnRight && !ws.horizontal)
  #expect(ws.usesPaneTitleBar)
  ws.perform("client.sidebar.toggle")
  #expect(!ws.sidebar && ws.usesPaneTitleBar)
  ws.headers = false
  #expect(!ws.usesPaneTitleBar)
  ws.headers = true
  ws.perform("client.tab_style.toggle")
  #expect(ws.horizontal && !ws.sidebar)
  ws.perform("client.tab_style.toggle")
  #expect(ws.sidebar && ws.sidebarOnRight)
  ws.perform("client.setting.interface.toolbar.layout", ["value": "below"])
  #expect(ws.bottomToolbar && !ws.sidebar)
  ws.perform("client.setting.interface.toolbar.layout", ["value": "above"])
}
