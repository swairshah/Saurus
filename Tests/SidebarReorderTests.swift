import AppKit
import SwiftUI
import Testing

@testable import Saurus

@Test func sidebarReorderBoundaries() throws {
  let list = [("a", 2), ("b", 5), ("c", 1), ("d", 2)].map { name, count in
    Session(["session_id": name, "windows": (0..<count).map { ["window_id": "\(name)\($0)"] }])
  }
  func start(_ id: String, group: Bool = false, collapsed: Set<String> = []) throws
    -> SidebarReorder
  {
    try #require(
      SidebarReorder(
        host: "remote", generation: 1, sessions: list, collapsed: collapsed, id: id, group: group,
        horizontal: false))
  }
  var group = try start("b", group: true)
  group.move(by: -47)
  #expect(group.result == nil)
  group.move(by: -48)
  #expect(group.result?.before == "a")
  #expect(group.displacement("a") == 192)
  group.move(by: 60)
  #expect(group.result?.before == "d")
  #expect(group.displacement("c") == -192)
  group.move(by: 200)
  #expect(group.result?.method == "session.move")
  #expect(group.result?.before == nil)
  group.move(by: 0)
  #expect(group.result == nil)
  var tab = try start("b4")
  tab.move(by: -16)
  #expect(tab.result?.before == "b3")
  #expect(tab.displacement("b3") == 32)
  tab.move(by: -1000)
  #expect(tab.result?.before == "a0")
  tab.move(by: 28)
  #expect(tab.result?.before == "c0")
  #expect(tab.result?.destination == "c")
  #expect(tab.result?.parameters(selected: "b4")["focus"] as? Bool == true)
  tab.move(by: 1000)
  #expect(tab.result?.destination == "d")
  #expect(tab.result?.before == nil)
  var closed = try start("a1", collapsed: ["b"])
  closed.move(by: 25)
  #expect(closed.result?.destination == "b" && closed.result?.before == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REORDER_LAB"] == "1"))
@MainActor func desktopReorder() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [SidebarGrid.key: "13"]
  ws.horizontal = false
  ws.dark = false
  ws.width = 167
  let h = Host("lab", "Lab", try #require(env["SAURUS_REORDER_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func waitFor(_ name: String, _ predicate: () -> Bool) async throws {
    for _ in 0..<180 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(
      domain:
        "\(name) \(ws.notice) \(h.status) \(h.sessions.map(\.label)) \(h.session?.tabs.map(\.label) ?? [])",
      code: 1)
  }
  try await waitFor("connect") { h.connected && h.sessions.count == 3 }
  let first = h.sessions[0]
  let initial = first.tabs
  #expect(initial.count == 3)
  ws.select(h, initial[2])
  try await waitFor("focus") { h.pendingTabFocus == nil && h.tab?.id == initial[2].id }
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 167, height: 556), styleMask: .borderless,
    backing: .buffered, defer: false)
  let view = NSHostingView(
    rootView: Sidebar(ws: ws).frame(width: 167, height: 556).background { ws.workspaceBackdrop }.environment(
      \.colorScheme, .light))
  window.contentView = view
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  try await Task.sleep(for: .milliseconds(180))
  view.layoutSubtreeIfNeeded()
  func event(_ type: NSEvent.EventType, y: CGFloat, flags: NSEvent.ModifierFlags = []) async throws
  {
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: NSPoint(x: 52, y: 556 - y), modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    window.sendEvent(event)
    try await Task.sleep(for: .milliseconds(70))
    view.layoutSubtreeIfNeeded()
  }
  func drag(_ label: String, from: CGFloat, to: CGFloat) async throws {
    try await event(.leftMouseDown, y: from)
    try await event(.leftMouseDragged, y: from + (to > from ? 6 : -6))
    try await event(.leftMouseDragged, y: to)
    if let dir = env["SAURUS_REORDER_RENDER"] {
      try await Task.sleep(for: .milliseconds(230))
      let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: image)
      try image.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: dir).appendingPathComponent(label + ".png"))
    }
    try await event(.leftMouseUp, y: to)
    try await Task.sleep(for: .milliseconds(200))
  }
  func shiftClick(_ y: CGFloat) async throws {
    try await event(.leftMouseDown, y: y, flags: .shift)
    try await event(.leftMouseUp, y: y, flags: .shift)
  }
  try await shiftClick(154)
  let selected = try #require(ws.tabSelection)
  #expect(selected.ids == [initial[1].id, initial[2].id])
  ws.perform("client.tab.mute")
  #expect(ws.muted == Set(selected.ids))
  ws.perform("client.tab.mute")
  #expect(ws.muted.isEmpty)
  ws.perform("client.tab.move.backward")
  try await waitFor("move selected tabs backward") {
    h.pendingTabOrders.isEmpty &&
      h.sessions[0].tabs.map(\.id) == [initial[1].id, initial[2].id, initial[0].id]
  }
  try #require(ws.tabSelection == selected)
  ws.perform("client.tab.move.forward")
  try await waitFor("move selected tabs forward") {
    h.pendingTabOrders.isEmpty && h.sessions[0].tabs.map(\.id) == initial.map(\.id)
  }
  #expect(h.tab?.id == initial[2].id)
  try #require(ws.tabSelection == selected)
  try await drag("range-up", from: 154, to: 122)
  try await waitFor("lift both from first member") {
    h.pendingTabOrders.isEmpty &&
      h.sessions[0].tabs.map(\.id) == [initial[1].id, initial[2].id, initial[0].id]
  }
  try #require(ws.tabSelection == selected)
  try await drag("range-down", from: 154, to: 186)
  try await waitFor("lift both from last member") {
    h.pendingTabOrders.isEmpty && h.sessions[0].tabs.map(\.id) == initial.map(\.id)
  }
  try #require(ws.tabSelection == selected)
  try await drag("range-transfer", from: 154, to: 218)
  try await waitFor("transfer selected tabs") {
    h.sessions[1].tabs.suffix(2).map(\.id) == selected.ids && h.tab?.id == initial[2].id
  }
  try await shiftClick(218)
  try await drag("range-return", from: 250, to: 186)
  try await waitFor("return both tabs") {
    h.sessions[0].tabs.map(\.id) == initial.map(\.id) && h.tab?.id == initial[2].id
  }
  ws.select(h, initial[2])
  try await drag("session-drag", from: 218, to: 282)
  try await waitFor("group") { h.sessions.map(\.label) == ["one", "three", "two"] }
  try await drag("tab-drag", from: 186, to: 154)
  try await waitFor("selected") { h.sessions[0].tabs[1].id == initial[2].id }
  try await drag("background-drag", from: 122, to: 186)
  try await waitFor("background") {
    h.sessions[0].tabs.map(\.id) == [initial[2].id, initial[1].id, initial[0].id]
  }
  #expect(h.tab?.id == initial[2].id)
  try await drag("first-drag", from: 282, to: 90)
  try await waitFor("first") { h.sessions.map(\.label) == ["two", "one", "three"] }
  #expect(h.tab?.id == initial[2].id)
  try await drag("transfer", from: 218, to: 314)
  try await waitFor("across groups") { h.sessions[2].tabs.last?.id == initial[1].id }
  #expect(h.tab?.id == initial[2].id)
  try await drag("return", from: 314, to: 218)
  try await waitFor("return") {
    h.sessions[1].tabs.map(\.id) == [initial[2].id, initial[1].id, initial[0].id]
  }
  #expect(h.tab?.id == initial[2].id)
  try await drag("cancel", from: 88, to: 98)
  #expect(h.sessions.map(\.label) == ["two", "one", "three"])
  #expect(ws.collapsed.isEmpty)
  try await event(.leftMouseDown, y: 186)
  try await event(.leftMouseDragged, y: 234)
  let escape = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
  #expect(ws.handle(escape))
  try await event(.leftMouseDragged, y: 277)
  try await event(.leftMouseUp, y: 277)
  try await Task.sleep(for: .milliseconds(200))
  #expect(h.sessions[1].tabs.map(\.id) == [initial[2].id, initial[1].id, initial[0].id])

  // The retained session's placeholder must be clickable even when an
  // unrelated tab is selected and the sidebar's drag gestures are enabled.
  ws.prefs["interface.tab_closing.last_tab"] = "keep_session"
  let retained = h.sessions[0]
  let old = try #require(retained.tab)
  h.call("session.close_window", ["session_id": retained.id, "window_id": old.id, "keep_session": true])
  try await waitFor("keep the empty group") { h.sessions.first?.id == retained.id && h.sessions[0].tabs.isEmpty }
  try await Task.sleep(for: .milliseconds(200))
  view.layoutSubtreeIfNeeded()
  try await event(.leftMouseDown, y: 122)
  try await event(.leftMouseUp, y: 122)
  try await waitFor("New Tab in retained group") {
    h.session?.id == retained.id && h.tab != nil && h.tab?.id != old.id
  }
  #expect(h.sessions.count == 3)
  ws.prefs.removeValue(forKey: "interface.tab_closing.last_tab")
  ws.select(h, initial[2])
  try await event(.leftMouseDown, y: 88)
  try await event(.leftMouseUp, y: 88)
  #expect(ws.collapsed == [h.sessions[0].id])

  // Select through a real horizontal tab row, close the range using the
  // keyboard and verify that both original terminals return in order.
  ws.horizontal = true
  ws.shortcutOverrides = [:]
  let ordered = h.sessions[1].tabs
  let bar = NSHostingView(
    rootView: HStack(spacing: 0) {
      ForEach(ordered) { tab in
        TabRow(ws: ws, h: h, tab: tab, horizontalBar: true).frame(width: 120)
      }
    })
  window.contentView = bar
  window.setContentSize(CGSize(width: 360, height: 30))
  try await Task.sleep(for: .milliseconds(100))
  bar.layoutSubtreeIfNeeded()
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    let event = try #require(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: 168, y: 15), modifierFlags: .shift,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    window.sendEvent(event)
    try await Task.sleep(for: .milliseconds(45))
  }
  let horizontal = try #require(ws.tabSelection)
  #expect(horizontal.ids == ordered.prefix(2).map(\.id))
  let close = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.option, .command], timestamp: 1,
      windowNumber: window.windowNumber, context: nil, characters: "w",
      charactersIgnoringModifiers: "w",
      isARepeat: false, keyCode: 13))
  #expect(ws.handle(close))
  try await waitFor("close two tabs") { h.sessions[1].tabs.map(\.id) == [ordered[2].id] }
  ws.reopen()
  try await waitFor("undo focused tab") {
    h.sessions[1].tabs.map(\.id) == [ordered[0].id, ordered[2].id]
  }
  ws.reopen()
  try await waitFor("undo remaining tab") { h.sessions[1].tabs.map(\.id) == ordered.map(\.id) }
  ws.select(h, ordered[0])
  try await waitFor("original focus") { h.pendingTabFocus == nil && h.tab?.id == ordered[0].id }
}

@Test func sidebarScrollEdgeSpeed() {
  var view = SidebarViewport(visible: CGRect(x: 0, y: 0, width: 200, height: 300), height: 820)
  #expect(view.speed(at: .zero) == 0)
  #expect(view.speed(at: CGPoint(x: 20, y: 300)) == 540)
  #expect(view.speed(at: CGPoint(x: 20, y: 280)) < 300)
  #expect(view.speed(at: CGPoint(x: 220, y: 300)) == 0)
  view.visible.origin.y = view.maximum
  #expect(view.speed(at: .zero) == -540)
  #expect(view.speed(at: CGPoint(x: 20, y: 300)) == 0)
}

@Test func singleTabMoveBoundaries() throws {
  let s = Session(["session_id": "s", "windows": ["a", "b", "c"].map { ["window_id": $0] }])
  let wrap = try #require(s.adjacentMove("a", forward: false))
  #expect(wrap.before == nil && wrap.destination == s.id)
  #expect(s.adjacentMove("c", forward: true)?.before == "a")
  let range = try #require(s.adjacentMove("a", forward: false, count: 2))
  #expect(range.before == nil)
  #expect(s.adjacentMove("b", forward: true, count: 2)?.before == "a")
  #expect(s.adjacentMove("c", forward: true, count: 2) == nil)
  #expect(s.adjacentMove("a", forward: true, count: 3) == nil)
  let single = Session(["session_id": "s", "windows": [["window_id": "a"]]])
  #expect(single.adjacentMove("a", forward: true) == nil)
  #expect(single.adjacentMove("a", forward: false) == nil)
  #expect(s.adjacentMove("stale", forward: true) == nil)
  #expect(s.adjacentMove("a", forward: true)?.before == "c")
  #expect(s.adjacentMove("c", forward: false)?.before == "b")
  let last = try #require(s.adjacentMove("b", forward: true))
  #expect(last.before == nil && last.method == "session.move_window")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_MOVE_LAB"] == "1"))
@MainActor func desktopTabMoves() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  ws.prefs = [:]
  let h = Host("moves", "Lab", try #require(env["SAURUS_REORDER_ADDRESS"]))
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func waitFor(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<200 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw NSError(
      domain: "\(label) \(ws.notice) \(h.status) \(h.sessions.map { $0.tabs.map(\.label) })",
      code: 1)
  }
  try await waitFor("ready") { h.connected && h.sessions.count == 2 && h.sessions[0].tabs.count == 3 }
  let source = h.sessions[0], target = h.sessions[1]
  let tabs = source.tabs, moved = tabs[0], selected = tabs[2]
  func order(_ s: Session) -> [String] {
    h.sessions.first { $0.id == s.id }?.tabs.map(\.id) ?? []
  }
  ws.select(h, selected)
  try await waitFor("focus") { h.pendingTabFocus == nil && h.tab?.id == selected.id }
  #expect(!ws.transferTab(moved.id, on: h, to: source.id))
  #expect(!ws.transferTab(moved.id, on: h, to: "unavailable"))
  ws.stepTab(moved.id, on: h, forward: true)
  try await waitFor("move down") {
    h.routes.isEmpty && order(source) == [tabs[1].id, moved.id, selected.id]
  }
  #expect(h.tab?.id == selected.id)
  ws.horizontal = true
  ws.perform("client.tab.move.backward", ["window_id": moved.id])
  try await waitFor("move left") { h.routes.isEmpty && order(source) == tabs.map(\.id) }
  ws.perform("client.tab.move.backward", ["window_id": moved.id])
  try await waitFor("wrap left") {
    h.routes.isEmpty && order(source) == [tabs[1].id, selected.id, moved.id]
  }
  ws.perform("client.tab.move", ["window_id": moved.id, "direction": "forward"])
  try await waitFor("wrap right") { h.routes.isEmpty && order(source) == tabs.map(\.id) }
  #expect(h.tab?.id == selected.id)
  #expect(ws.transferTab(moved.id, on: h, to: target.id))
  try await waitFor("background transfer") {
    order(target).last == moved.id && order(source) == [tabs[1].id, selected.id]
  }
  #expect(h.tab?.id == selected.id && h.sessions[1].active == target.active)
  ws.perform("client.tab.move.backward", ["window_id": moved.id])
  try await waitFor("other session") { h.routes.isEmpty && order(target).first == moved.id }
  #expect(h.tab?.id == selected.id)
  ws.collapsed.insert(target.id)
  ws.perform("client.tab.move_to_next_session")
  try await waitFor("foreground transfer") {
    h.session?.id == target.id && h.tab?.id == selected.id && order(source) == [tabs[1].id]
  }
  #expect(!ws.collapsed.contains(target.id))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_RANGE_MOVE_LAB"] == "1"))
@MainActor func desktopRangeMoves() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  let h = Host("ranges", "Lab", try #require(env["SAURUS_REORDER_ADDRESS"]))
  ws.prefs = [:]
  ws.horizontal = false
  ws.hosts = [h]
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }

  func waitFor(_ description: String, _ ready: () -> Bool) async throws {
    for _ in 0..<600 {
      if ready() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw NSError(
      domain: "\(description) \(ws.notice) \(h.status) \(h.sessions.map { $0.tabs.map(\.label) })",
      code: 1)
  }
  let count = Int(env["SAURUS_RANGE_COUNT"] ?? "") ?? 7
  try #require(count >= 2)
  try await waitFor("initial order") {
    h.connected && h.sessions.map { $0.tabs.count } == [count + 2, 2]
  }
  let first = h.sessions[0], other = h.sessions[1]
  let group = Array(first.tabs.dropFirst().dropLast())
  let ids = group.map(\.id)
  let anchor = try #require(group.last)
  let left = first.tabs[0].id, right = first.tabs[count + 1].id
  let target = other.tabs.map(\.id)
  func order(_ index: Int) -> [String] { h.sessions[index].tabs.map(\.id) }
  ws.select(h, anchor)
  try await waitFor("selection") { h.tab?.id == anchor.id && h.pendingTabFocus == nil }
  try await Task.sleep(for: .milliseconds(400))

  func selectRange() throws {
    ws.extendSelection(h, through: group[0])
    try #require(ws.tabSelection?.ids == ids)
  }
  func move(
    _ name: String, to source: [String], _ destination: [String], transfer: Bool = false,
    action: () -> Void
  ) async throws {
    let start = ProcessInfo.processInfo.systemUptime
    action()
    try await waitFor(name) {
      h.pendingTabOrders.isEmpty && h.sessions.count == 2
        && order(0) == source && order(1) == destination
        && h.tab?.id == anchor.id && h.block?.id == anchor.focused?.id
    }
    let elapsed = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    print("Tab group \(name) \(elapsed) ms")
    if !transfer { #expect(ws.tabSelection?.ids == ids) }
    #expect(h.pendingTabFocus == nil && ws.notice.isEmpty)
  }
  try selectRange()
  try await move("backward", to: ids + [left, right], target) {
    ws.perform("client.tab.move.backward")
  }
  try await move("forward", to: [left] + ids + [right], target) {
    ws.perform("client.tab.move.forward")
  }
  let range = try #require(ws.tabSelection)
  try await move("transfer", to: [left, right], [target[0]] + ids + [target[1]], transfer: true) {
    ws.moveRange(range, to: other.id, before: target[1])
  }
  try selectRange()
  let back = try #require(ws.tabSelection)
  try await move("return", to: [left] + ids + [right], target, transfer: true) {
    ws.moveRange(back, to: first.id, before: right)
  }
  try selectRange()
  try await move("back-to-back", to: [left] + ids + [right], target) {
    ws.perform("client.tab.move.backward")
    #expect(order(0) == ids + [left, right])
    ws.perform("client.tab.move.forward")
    #expect(order(0) == [left] + ids + [right])
    #expect(h.pendingTabOrders[first.id]?.remaining == 2 * ids.count)
  }
}
