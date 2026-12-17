import AppKit
import Testing

@testable import Saurus

@MainActor private func testImage(_ type: NSBitmapImageRep.FileType) throws -> Data {
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
  for x in 0..<3 {
    for y in 0..<2 {
      bitmap.setColor(
        NSColor(calibratedRed: y == 0 ? 1 : 0, green: 0, blue: y == 0 ? 0 : 1, alpha: 1), atX: x,
        y: y)
    }
  }
  return try #require(bitmap.representation(using: type, properties: [:]))
}

@Test @MainActor func clipboardImageFormats() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  board.setString("plain text", forType: .string)
  #expect(try ClipboardImage.read(board) == nil)
  let fm = FileManager.default
  for format: NSBitmapImageRep.FileType in [.png, .jpeg, .tiff] {
    let data = try testImage(format)
    board.clearContents()
    board.setData(data, forType: format == .tiff ? .tiff : .png)
    let snapshot = try #require(try ClipboardImage.read(board))
    board.clearContents()
    let file = try snapshot.export(to: fm.temporaryDirectory)
    defer { try? fm.removeItem(at: file.deletingLastPathComponent()) }
    #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    #expect(
      try fm.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions]
        as? Int == 0o700)
    let bytes = try Data(contentsOf: file)
    if format != .tiff { #expect(bytes == data) }
    #expect(
      format == .jpeg ? ["jpg", "jpeg"].contains(file.pathExtension) : file.pathExtension == "png")
    #expect(NSBitmapImageRep(data: bytes)?.pixelsWide == 3)
  }
  #expect(throws: ClipboardImage.Failure.self) {
    try ClipboardImage(data: Data("bad".utf8)).export(to: fm.temporaryDirectory)
  }
}

@Test @MainActor func paneInputKeepsCallbackAndPasteOrderAcrossCancellation() {
  let host = Host("remote", "Lab", "")
  let bridge = Bridge("")
  host.bridge = bridge
  var deliveries = [String]()
  let callback = bridge.holdInput("pane")
  let paste = bridge.holdInput("pane")
  let release = bridge.holdInput("pane")
  // The release and the image export both finish before Lua returns.
  release.runInOrder { step in
    deliveries.append("release")
    step.finish(deliver: true)
  }
  paste.runInOrder { _ in deliveries.append("upload") }
  bridge.holdInput("other").runInOrder { step in
    deliveries.append("other")
    step.finish(deliver: true)
  }
  #expect(deliveries == ["other"])
  callback.runInOrder { step in
    deliveries.append("press")
    step.finish(deliver: true)
  }
  #expect(deliveries == ["other", "press", "upload"])
  paste.finish(deliver: true)
  #expect(deliveries == ["other", "press", "upload", "release"])

  let interrupted = bridge.holdInput("pane")
  let queued = bridge.holdInput("pane")
  queued.onCancel = { deliveries.append("cleanup") }
  queued.runInOrder { _ in Issue.record("Started an upload for a closing pane") }
  let independent = bridge.holdInput("other")
  host.markClosing(["pane"], pending: true)
  #expect(!interrupted.active && !queued.active && independent.active)
  #expect(deliveries.last == "cleanup")
  host.markClosing(["pane"], pending: false)
  let fresh = bridge.holdInput("pane")
  interrupted.finish(deliver: true)
  #expect(fresh.active)
  host.detach("Disconnected")
  #expect(!fresh.active && !independent.active)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_PASTE_LAB"] == "1"))
@MainActor func desktopImagePaste() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let address = try #require(env["SAURUS_PASTE_ADDRESS"])
  let local = env["SAURUS_LOCAL_INSERT"] == "1"
  let h = local ? ws.local : Host("paste", "Lab", address)
  if let agent = env["SAURUS_SSH_AGENT_SOCKET"] {
    ws.prefs["remote_hosts.ssh.agent"] = "custom"
    ws.prefs["remote_hosts.ssh.custom_path"] = agent
  }
  if local { h.address = address } else { ws.hosts.append(h) }
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }
  func waitFor(_ step: String, _ predicate: () -> Bool) async throws {
    var messages = [String]()
    for _ in 0..<300 {
      if !ws.notice.isEmpty, messages.last != ws.notice { messages.append(ws.notice) }
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(
      domain:
        "\(step) \(messages) (connected \(h.connected), sessions \(h.sessions.count)) \(ws.notice) \(h.status) \(h.configError)",
      code: 1)
  }
  try await waitFor("connect") { h.connected && h.sessions.contains { $0.label == "image-paste" } }
  let tab = try #require(h.sessions.first(where: { $0.label == "image-paste" })?.tab)
  ws.select(h, tab)
  if local {
    let root = URL(fileURLWithPath: try #require(env["SAURUS_PASTE_FIXTURE"])).deletingLastPathComponent()
    let session = try #require(h.session?.id)
    for name in ["one photo.png", "two.png"] {
      Insertion(ws, host: h, session: session, block: tab.focus).submit([root.appendingPathComponent(name)])
      try #require(ws.sendPaneKey(["key": "a"]))
    }
    try #require(ws.sendPaneKey(["key": "enter"]))
    try await waitFor("local paste and Return") {
      (try? Data(contentsOf: root.appendingPathComponent("paste.raw")))?.last == 13
    }
    return
  }
  let view = try #require(ws.surface?.makePlatformView?() as? AccessibleTerminal)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 500, height: 260), styleMask: [.titled],
    backing: .buffered, defer: false)
  window.contentView = view
  #expect(window.makeFirstResponder(view))
  let board = NSPasteboard.withUniqueName()
  view.clipboard = { board }
  defer { board.releaseGlobally() }
  let png = try testImage(.png)
  try png.write(to: URL(fileURLWithPath: try #require(env["SAURUS_PASTE_FIXTURE"])))
  board.setData(png, forType: .png)
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1,
      windowNumber: window.windowNumber, context: nil, characters: "v",
      charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
  #expect(view.performKeyEquivalent(with: event))
  board.clearContents()
  if let mode = env["SAURUS_PASTE_ORDER"] {
    // Both PTYs are raw byte recorders. Return never executes a command.
    let root = helper.deletingLastPathComponent()
    func read(_ name: String) -> Data {
      (try? Data(contentsOf: root.appendingPathComponent(name))) ?? Data()
    }
    let output = try #require(h.surfaces[tab.focus]?.output)
    output.send(h.bridge, tab.focus, Data("n".utf8))
    try #require(ws.sendPaneKey(["key": "a"]))
    board.setData(try testImage(.jpeg), forType: .init("public.jpeg"))
    view.paste(nil)
    board.clearContents()
    try #require(ws.sendPaneKey(["key": "b"]))
    try #require(ws.sendPaneKey(["key": "enter"]))
    let neighbor = try #require(h.sessions.first { $0.label == "neighbor" }?.tab)
    ws.select(h, neighbor)
    try #require(ws.sendPaneKey(["key": "g"]))
    try await waitFor("independent neighbor") { read("neighbor.raw") == Data("g".utf8) }
    let early = read("paste.raw")
    try Data().write(to: root.appendingPathComponent("release"))
    if mode == "fail" {
      try await waitFor("upload failure") { ws.notice.contains("Upload interrupted") }
      ws.select(h, tab)
      try #require(ws.sendPaneKey(["key": "z"]))
      try await waitFor("input after failure") { read("paste.raw").last == UInt8(ascii: "z") }
    } else {
      try await waitFor("both attachments and Return") {
        let raw = String(decoding: read("paste.raw"), as: UTF8.self)
        return raw.contains("Image.png") && raw.contains("Image.jp") && raw.contains("\r")
          && ws.notice == "Inserted 1 file on Lab"
      }
      #expect(ws.tab?.id == neighbor.id)
    }
    #expect(early.isEmpty, "Input overtook upload: \(String(reflecting: String(decoding: early, as: UTF8.self)))")
    return
  }
  try await waitFor("PNG insert") { ws.notice == "Inserted 1 file on Lab" }
  ws.notice = ""
  board.setData(try testImage(.tiff), forType: .tiff)
  view.paste(nil)
  board.clearContents()
  try await waitFor("TIFF insert") { ws.notice == "Inserted 1 file on Lab" }
  board.setString("keep text handling", forType: .string)
  #expect(view.pasteAttachment?(board, false) == false)
  let pending = Insertion(ws, host: h, session: try #require(h.session?.id), block: tab.focus)
  h.connectionGeneration += 1
  pending.submit([helper])
  #expect(ws.notice == "The original pane is no longer connected.")
}
