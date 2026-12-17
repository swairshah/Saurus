import AppKit
import Foundation
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

@Test func viewportLinks() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  try Data().write(to: dir.appendingPathComponent("space name.md"))
  try Data().write(to: dir.appendingPathComponent("test.swift"))
  let screen = """
    $ cat space\\ name.md 'space name.md'
    test.swift:19:1: test.swift:5 nonexisting.swift
    (https://example.net/hello) https://example.net/hello
    file://elsewhere/etc/hosts javascript:void(0) /dev/zero
    """
  let local = VisibleLinks.candidates(screen, directory: dir.path)
  #expect(local.map(\.lastPathComponent) == ["space name.md", "test.swift", "hello"])
  #expect(
    VisibleLinks.candidates(screen, directory: nil).map(\.absoluteString) == [
      "https://example.net/hello"
    ])
}

@Test func independentWindowFocus() {
  let old = Session([
    "session_id": "a", "active_window_id": "one",
    "windows": [["window_id": "one"], ["window_id": "two"]],
  ])
  var next = Session([
    "session_id": "a", "active_window_id": "two",
    "windows": [["window_id": "one"], ["window_id": "two"]],
  ])
  next.keepSelection(old)
  #expect(next.tab?.id == "one")
  var closed = Session([
    "session_id": "a", "active_window_id": "two", "windows": [["window_id": "two"]],
  ])
  closed.keepSelection(old)
  #expect(closed.tab?.id == "two")
}

@Test func previewFilenamesAndCells() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let names = ["two words.md", "words.md", "File's notes [1].txt", "Report.pdf"]
  for name in names { try Data([10]).write(to: root.appendingPathComponent(name)) }
  let text =
    "two words.md and \"File's notes [1].txt\"\n\(root.appendingPathComponent(names[3]).absoluteString) words.md:1:3"
  let links = VisibleLinks.local(
    VisibleLinks.scan(text), directory: root.path,
    pointer: (text as NSString).range(of: "notes").location)
  #expect(links.links.map(\.title) == [names[0], names[2], names[3], names[1]])
  #expect(links.start == 1)
  #expect(links.underPointer?.title == names[2])
  #expect(VisibleLinks.location(in: "你abcde\nxy", row: 0, column: 1, columns: 5) == 0)
  #expect(VisibleLinks.location(in: "你abcde\nxy", row: 1, column: 0, columns: 5) == 4)
  #expect(VisibleLinks.location(in: "你abcde\nxy", row: 2, column: 0, columns: 5) == 7)
  #expect(VisibleLinks.location(in: "one\nx", row: 0, column: 4, columns: 6) == nil)
}

@Test @MainActor func previewStorage() throws {
  #expect(PreviewSource.needsConfirmation("/tmp/a.command"))
  #expect(PreviewSource.needsConfirmation("/tmp/a.png.sh"))
  #expect(!PreviewSource.needsConfirmation("/tmp/a.PNG"))
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  func read(size: UInt64, _ data: Data) throws -> PreviewFile {
    let input = root.appendingPathComponent("source")
    try (withUnsafeBytes(of: size.bigEndian) { Data($0) } + data).write(to: input)
    let handle = try FileHandle(forReadingFrom: input)
    defer { try? handle.close() }
    let file = try PreviewFile(name: "a.png")
    try file.receive(handle) { _, _ in }
    return file
  }
  #expect(throws: PreviewFailure.incomplete) { try read(size: 2, Data([1])) }
  #expect(throws: PreviewFailure.incomplete) { try read(size: 1, Data([1, 2])) }
  #expect(throws: PreviewFailure.invalidName) { try PreviewFile(name: "../escape.txt") }
  let file = try read(size: 3, Data([1, 2, 3]))
  let first = try file.save(in: root, host: "../../host")
  let second = try read(size: 0, Data()).save(in: root, host: "../../host")
  #expect(first.path.hasPrefix(root.path + "/Saurus/"))
  #expect(try Data(contentsOf: first) == Data([1, 2, 3]))
  #expect(second.lastPathComponent == "a 2.png")
  #expect(try Data(contentsOf: second).isEmpty)
  #expect(try first.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil)
  let unsafe = root.appendingPathComponent("Saurus/symlink")
  try FileManager.default.createSymbolicLink(at: unsafe, withDestinationURL: root)
  #expect(throws: (any Error).self) { try file.save(in: root, host: "symlink") }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PREVIEW_LAB"] == "1"))
@MainActor func desktopPreview() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Host("preview", "Lab", try #require(env["SAURUS_PREVIEW_ADDRESS"]))
  if let agent = env["SAURUS_SSH_AGENT_SOCKET"] {
    ws.prefs["remote_hosts.ssh.agent"] = "custom"
    ws.prefs["remote_hosts.ssh.custom_path"] = agent
  }
  ws.hosts.append(h)
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<450 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(
      domain: "\(step) \(ws.notice) \(h.status) \(h.configError) \(ws.preview.panel?.title ?? "")",
      code: 1)
  }
  try await waitFor("connection") {
    h.connected && h.sessions.contains { $0.label == "preview-lab" }
  }
  let tab = try #require(h.sessions.first(where: { $0.label == "preview-lab" })?.tab)
  ws.select(h, tab)
  let source = PreviewSource(ws, h, try #require(ws.block))
  if let files = env["SAURUS_PREVIEW_FILES"] {
    let names = try JSONDecoder().decode([String].self, from: Data(files.utf8))
    try #require(names.count == 3)
    let web = "https://example.org/notes"
    let screen = """
      Many/\(names[0])
      Many/Alias.md
      \(web)
      Many/\(names[1]):19:1
      Many/Directory.md
      Many/\(names[2])
      Many/\(names[0])
      Many/missing.md
      """
    var result: LinkSelection?
    let pointer = (screen as NSString).range(of: names[1]).location
    source.resolve(VisibleLinks.scan(screen), pointer: pointer, hovered: nil) { result = $0 }
    try await waitFor("truncated directory lookup") { result != nil }
    let links = try #require(result)
    #expect(links.links.map(\.title) == [names[0], web, names[1], names[2]])
    #expect(links.underPointer?.title == names[1])
    #expect(links.start == 2)
  }
  let surface = try #require(h.surfaces[source.block])
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 680, height: 280),
    styleMask: .borderless, backing: .buffered, defer: false)
  let host = NSHostingView(
    rootView: TerminalSurfaceView(context: surface.state).frame(width: 680, height: 280))
  window.contentView = host
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  host.layoutSubtreeIfNeeded()
  try await waitFor("terminal") {
    surface.state.surfaceSize != nil && surface.state.attachedPlatformView != nil
  }
  let terminal = try #require(surface.state.attachedPlatformView as? AccessibleTerminal)
  surface.session.receive(
    "See folder/First.txt\r\ncat Weekly Notes [12].md\r\n\"Zoe's letter.txt\"\r\nmissing.png folder/First.txt"
  )
  try await waitFor("visible text") {
    surface.session.readViewportText()?.contains("missing.png") == true
  }
  let text = try #require(surface.session.readViewportText())
  let grid = try #require(surface.state.surfaceSize)
  let origin = grid.centeredFrame(scale: window.backingScaleFactor).origin
  let point = terminal.convert(
    NSPoint(
      x: origin.x + CGFloat(grid.cellWidthPixels) * 4.5 / window.backingScaleFactor,
      y: terminal.bounds.height - origin.y - CGFloat(grid.cellHeightPixels) * 1.5 / window.backingScaleFactor),
    to: nil)
  let event = try #require(
    NSEvent.mouseEvent(
      with: .leftMouseDown, location: point, modifierFlags: [.command, .shift],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil,
      eventNumber: 1, clickCount: 1, pressure: 1))
  let pointer = try #require(terminal.linkOffset(in: text, event: event))
  #expect(pointer == (text as NSString).range(of: "Weekly").location)
  #expect(terminal.linkSurface?.linkSource?()?.block == source.block)
  // Exercise the actual modifier interception without bringing a preview to
  // the front. Invalidate this pending request before the host replies.
  terminal.mouseDown(with: event)
  #expect(terminal.linkPress)
  ws.preview.close()
  terminal.mouseUp(
    with: try #require(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: point,
        modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)
    ))
  #expect(!terminal.linkPress)
  var result: LinkSelection?
  source.resolve(
    VisibleLinks.scan(text), pointer: pointer, hovered: nil
  ) {
    result = $0
  }
  try await waitFor("directory lookup") { result != nil }
  let selection = try #require(result)
  try #require(
    selection.links.map(\.title) == ["First.txt", "Weekly Notes [12].md", "Zoe's letter.txt"])
  try #require(selection.start == 1)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let actions = LinkMenu(selection.links[1], source: source, clipboard: board)
  let menu = actions.build()
  #expect(menu.items.map(\.title) == ["Open Link", "Quick Look", "Copy Link"])
  menu.performActionForItem(at: 2)
  #expect(board.string(forType: .string) == selection.links[1].value)
  let gallery = ws.preview
  gallery.show(selection, source: source, parent: nil, orderFront: false)
  try await waitFor("download") { gallery.currentURL != nil }
  #expect(gallery.panel?.title == "Weekly Notes [12].md")
  #expect(gallery.panel?.titlebarAccessoryViewControllers.count == 1)
  let first = try #require(gallery.currentURL)
  #expect(try Data(contentsOf: first) == Data(repeating: 0x41, count: 256002))
  let panel = try #require(gallery.panel)
  func key(_ code: UInt16) throws {
    panel.sendEvent(
      try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
          windowNumber: panel.windowNumber, context: nil, characters: "",
          charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
  }
  try key(124)
  try await waitFor("next") { gallery.currentURL?.lastPathComponent == "Zoe's letter.txt" }
  let next = try #require(gallery.currentURL)
  #expect(try Data(contentsOf: next).isEmpty)
  #expect(!FileManager.default.fileExists(atPath: first.path))
  try key(123)
  try key(123)
  try await waitFor("back") { gallery.currentURL?.lastPathComponent == "First.txt" }
  let previous = try #require(gallery.currentURL)
  #expect(try String(contentsOf: previous, encoding: .utf8) == "First\n")
  #expect(!FileManager.default.fileExists(atPath: next.path))
  try key(53)
  try await waitFor("close") { gallery.panel == nil }
  #expect(!FileManager.default.fileExists(atPath: previous.path))
  gallery.show(
    LinkSelection(links: [selection.links[0]]), source: source, parent: nil, orderFront: false)
  #expect(gallery.panel?.titlebarAccessoryViewControllers.isEmpty == true)
  let single = try #require(gallery.panel)
  single.sendEvent(
    try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 1, windowNumber: single.windowNumber, context: nil, characters: " ",
        charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
  #expect(gallery.panel == nil)
  // Use the same mouse position, now on the second row of a soft-wrapped
  // pane link. No external URL handler or real clipboard is involved.
  let target = try #require(h.sessions.first(where: { $0.label == "link-target" })?.tab?.focused)
  let url = try #require(SessionLink(
    session: target.session, window: target.window, block: target.id)?.url(.rex))
  try #require(url.absoluteString.count > Int(grid.columns) + 4)
  surface.session.receive("\u{1b}[2J\u{1b}[H" + url.absoluteString)
  try await waitFor("wrapped pane link") {
    surface.session.readViewportText()?.contains("rex://session/") == true
  }
  #expect(surface.session.readViewportText()?.contains(url.absoluteString) == false)
  ws.installEventMonitor()
  AppPresence.shared.register(ws)
  func click(_ policy: String) throws {
    ws.prefs["terminal.links.custom_schemes"] = policy
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let mouse = try #require(NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 3, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
      if type == .leftMouseDown {
        terminal.mouseDown(with: mouse)
        #expect(terminal.linkPress)
      } else {
        terminal.mouseUp(with: mouse)
        #expect(!terminal.linkPress)
      }
    }
  }
  try click("never")
  #expect(ws.notice == "Link blocked" && ws.block?.id == source.block)
  try click("always")
  try await waitFor("session selected by link") { ws.block?.id == target.id }
  h.connectionGeneration += 1
  #expect(throws: PreviewFailure.disconnected) {
    try source.command(path: selection.links[0].value)
  }
}
