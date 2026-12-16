import AppKit
import class SwiftUI.NSHostingView
import Testing

@testable import Saurus

@Test func floatingMovesRespectEdges() throws {
  let layer = Layer(["kind": "floating", "bounds": [0.0, 0.75, 0.5, 0.25]])
  #expect(layer.shifted(toward: "left") == nil)
  #expect(layer.shifted(toward: "down") == nil)
  #expect(layer.shifted(toward: "right") == [0.1, 0.75, 0.5, 0.25])
  #expect(layer.shifted(toward: "up") == [0.0, 0.65, 0.5, 0.25])
  #expect(Layer(["kind": "tiled"]).shifted(toward: "up") == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_FLOAT_LAB"] == "1"))
@MainActor func desktopFloatingMoves() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  let h = Host("floating", "Lab", try #require(env["SAURUS_FLOAT_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  let id = try #require(env["SAURUS_FLOAT_BLOCK"])
  func floating() -> Layer? {
    h.tab?.layers.first { $0.floating && $0.blocks.contains { $0.id == id } }
  }
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain: "\(label) \(h.status) \(ws.notice) \(h.block?.id ?? "-") \(floating()?.bounds ?? [])",
      code: 1)
  }
  try await waitFor("ready") { h.connected && h.session?.tabs.count == 2 && h.block?.id == id }
  let source = try #require(h.tab)
  let dest = try #require(h.session?.tabs.first(where: { $0.id != source.id }))
  let start = try #require(floating())
  ws.perform("pane.move.right")
  ws.perform("pane.move.right")
  ws.perform("pane.move", ["direction": "up"])
  try await waitFor("keyboard moves") {
    guard let f = floating(), h.pendingLayerBounds.isEmpty else { return false }
    return abs(f.bounds[0] - start.bounds[0] - 0.2) < 0.001
      && abs(f.bounds[1] - start.bounds[1] + 0.1) < 0.001
  }
  let moved = try #require(floating())
  #expect(moved.id == start.id && moved.bounds.suffix(2) == start.bounds.suffix(2))
  ws.perform("pane.move_to_tab")
  let choice = try #require(ws.palette?.choices.first { $0.id == dest.id })
  ws.dismiss(cancel: false)
  choice.run()
  try await waitFor("existing tab") { h.tab?.id == dest.id && h.block?.id == id && floating() != nil }
  #expect(floating()?.bounds == moved.bounds && h.tab?.blocks.count == 2)
  ws.perform("pane.move_to_new_tab")
  try await waitFor("new tab") {
    h.session?.tabs.count == 3 && h.tab?.id != dest.id && h.block?.id == id && floating() != nil
  }
  #expect(floating()?.bounds == moved.bounds && h.tab?.blocks.count == 1)
  ws.perform("pane.move.down")
  try await waitFor("still movable") {
    guard let f = floating() else { return false }
    return abs(f.bounds[1] - start.bounds[1]) < 0.001
  }
}

@Test func floatingPlacementUsesSourceFrameAndClampsToWorkspace() throws {
  let layout = FloatingPlacement(size: CGSize(width: 1312, height: 866))
  let right = layout.float(CGRect(x: 660, y: 0, width: 652, height: 866))
  #expect(abs(right[0] - 0.50304878) < 1e-7)
  #expect(abs(right[2] - 0.49695122) < 1e-7)
  #expect(abs(right[1] - 0.2) < 1e-7 && right[3] == 0.6)
  let second = layout.newWindow(cascade: 1)
  #expect(abs(second[0] - 0.24634146) < 1e-7)
  #expect(abs(second[1] - 0.23233256) < 1e-7)
  let tiny = layout.float(CGRect(x: 1212, y: 766, width: 100, height: 100))
  #expect(abs(tiny[0] + tiny[2] - 1) < 1e-7)
  #expect(abs(tiny[1] + tiny[3] - 1) < 1e-7)
  let drag = layout.frame(tiny, move: CGSize(width: -5000, height: 5000))
  #expect(drag.minX == 0 && drag.maxY == 866)
  let resized = layout.frame(right, resize: CGSize(width: 400, height: -700))
  #expect(resized.maxX == 1312 && resized.height == 150)
  let wire = try #require(layout.normalized(resized))
  #expect(wire[0] + wire[2] <= 1 && wire[1] + wire[3] <= 1)
  let narrow = FloatingPlacement(size: CGSize(width: 150, height: 90))
  #expect(narrow.newWindow(cascade: 2) == [0, 0, 1, 1])
  #expect(FloatingPlacement(size: .zero).normalized(.zero) == nil)
}

@Test func dockingFollowsTheFloatingCenter() throws {
  let layout = FloatingPlacement(size: CGSize(width: 1312, height: 866))
  let parts = LayoutPart.collect([
    "split_id": "root", "direction": "horizontal", "ratio": 0.5,
    "before": ["block_id": "left"], "after": ["block_id": "right"],
  ], size: layout.size, gap: 8)
  let bottom = try #require(layout.dock([0.503049, 0.504619, 0.496951, 0.495381], onto: parts))
  #expect(bottom.anchor == "right" && bottom.axis == "vertical" && bottom.side == "after")
  let left = try #require(layout.dock([0.01, 0.2, 0.2, 0.6], onto: parts))
  #expect(left.anchor == "left" && left.axis == "horizontal" && left.side == "before")
  #expect(layout.dock(FloatingPlacement.initial, onto: []) == nil)
}

@Test func floatingShortcutsRestoreTheLastMinimizedWindow() {
  func snapshot(_ focus: String, _ hidden: Set<String>, after prior: Tab? = nil) -> Tab {
    let layers: [Object] = ["tile", "one", "two"].map { id in
      ["layer_id": id, "kind": id == "tile" ? "tiled" : "floating", "minimized": hidden.contains(id),
       "blocks": [["block_id": id]]]
    }
    var tab = Tab(["layers": layers, "focused_block_id": focus])
    tab.inheritPaneOrder(from: prior)
    return tab
  }

  let start = snapshot("one", [])
  #expect(start.canToggleFloat)
  #expect(start.obscuredFocus == "one")
  #expect(start.floatingToggle(all: false) == .minimize(["one"]))
  let fallback = snapshot("two", ["one"], after: start)
  let refresh = snapshot("two", ["one"], after: fallback)
  #expect(refresh.obscuredFocus == nil)
  #expect(refresh.floatingToggle(all: false) == .restore(["one"]))
  #expect(refresh.floatingToggle(all: false, target: "two") == .minimize(["two"]))
  #expect(refresh.floatingToggle(all: true) == .minimize(["two"]))
  let tile = snapshot("tile", ["one"], after: refresh)
  #expect(!tile.canToggleFloat)
  #expect(tile.floatingToggle(all: false) == .restore(["one"]))
  let changed = snapshot("two", ["one"], after: tile)
  #expect(changed.floatingToggle(all: false) == .minimize(["two"]))
  let hidden = snapshot("tile", ["two", "one"], after: changed)
  #expect(hidden.floatingToggle(all: true) == .restore(["one", "two"]))
  #expect(hidden.floatingToggle(all: false) == .restore(["two"]))
  let restored = snapshot("tile", [], after: hidden)
  #expect(restored.floatingToggle(all: false) == nil)
  #expect(restored.floatingToggle(all: true) == .minimize(["one", "two"]))
  let empty = Tab([:])
  #expect(empty.floatingToggle(all: false) == nil)
  #expect(empty.floatingToggle(all: true) == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_FLOAT_DRAG"] != nil))
@MainActor func remoteFloatingDrag() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  let h = Saurus.Host("floating", "Lab", try #require(env["SAURUS_FLOAT_DRAG"]))
  ws.hosts.append(h)
  ws.updateAppearance()
  defer { ws.stop() }
  func floating() -> Layer? { h.tab?.layers.first { $0.floating } }
  func waitFor(_ label: String, _ check: () -> Bool) async throws {
    for _ in 0..<400 {
      if check() { return }
      try await Task.sleep(for: .milliseconds(15))
    }
    throw NSError(domain: "\(label) \(ws.notice) \(h.status) \(floating()?.bounds ?? [])", code: 1)
  }
  ws.connect(h)
  try await waitFor("connect") { h.connected && floating() != nil }
  ws.select(h, try #require(h.tab))
  let id = try #require(floating()?.blocks.first?.id)
  let surface = try #require(h.surfaces[id])
  let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600),
                        styleMask: .borderless, backing: .buffered, defer: false)
  let content = NSHostingView(rootView: TestPaneWindow(ws: ws).frame(width: 1000, height: 600))
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.contentView = content
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  content.layoutSubtreeIfNeeded()
  try await waitFor("first frame") { surface.session.readViewportText()?.contains("floating>") == true }
  try await Task.sleep(for: .milliseconds(320))
  let view = try #require(surface.state.attachedPlatformView)
  func frame() -> CGRect { view.convert(view.bounds, to: nil) }
  func mouse(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) throws {
    let event = try #require(NSEvent.mouseEvent(
      with: type, location: NSPoint(x: x, y: 600 - y), modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    window.sendEvent(event)
  }
  func drag(_ x: CGFloat, _ y: CGFloat, dx: CGFloat, dy: CGFloat) async throws -> CGRect {
    try mouse(.leftMouseDown, x: x, y: y)
    for i in 1...4 {
      try mouse(.leftMouseDragged, x: x + dx * CGFloat(i) / 4, y: y + dy * CGFloat(i) / 4)
      try await Task.sleep(for: .milliseconds(20))
    }
    content.layoutSubtreeIfNeeded()
    let final = frame()
    try mouse(.leftMouseUp, x: x + dx, y: y + dy)
    try await Task.sleep(for: .milliseconds(55))
    content.layoutSubtreeIfNeeded()
    print("Floating drag, last frame \(final), after release \(frame())")
    #expect(frame() == final)
    return final
  }
  let original = frame()
  let moved = try await drag(340, 137, dx: 100, dy: 60)
  #expect(moved == original.offsetBy(dx: 100, dy: -60))
  try await waitFor("move") {
    guard let b = floating()?.bounds else { return false }
    return abs(b[0] - 0.30) < 0.001 && abs(b[1] - 0.30) < 0.001
  }
  #expect(frame() == moved)
  let resized = try await drag(787, 467, dx: 60, dy: 30)
  #expect(resized.width == moved.width + 60 && resized.height == moved.height + 30)
  try await waitFor("resize") {
    guard let b = floating()?.bounds else { return false }
    return abs(b[2] - 0.56) < 0.001 && abs(b[3] - 0.55) < 0.001
  }
  #expect(frame() == resized)
  // Rapid moves should start from the position already drawn on the Mac.
  ws.perform("pane.move.left")
  ws.perform("pane.move.up")
  try await Task.sleep(for: .milliseconds(55))
  content.layoutSubtreeIfNeeded()
  #expect(frame() == resized.offsetBy(dx: -100, dy: 60))
  try await waitFor("moved by keyboard") { h.pendingLayerBounds.isEmpty }
  #expect(frame() == resized.offsetBy(dx: -100, dy: 60))
  #expect(surface.state.attachedPlatformView === view)
  #expect(ws.notice.isEmpty)
}
