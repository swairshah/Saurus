import Foundation
import GhosttyTerminal
import SwiftUI

typealias Object = [String: Any]
extension Dictionary where Key == String, Value == Any {
  func text(_ key: String) -> String { self[key] as? String ?? "" }
  func object(_ key: String) -> Object { self[key] as? Object ?? [:] }
  func rows(_ key: String) -> [Object] { self[key] as? [Object] ?? [] }
}
extension String {
  var nonempty: String? { isEmpty ? nil : self }
  var shortPath: String { (self as NSString).abbreviatingWithTildeInPath }
}
struct Block: Identifiable {
  let id, session, window, program, title, label, cwd, state, message: String
  let progress: Int?
  let statusCount: Int
  let onboarding: Bool
  let step: String
  let exited: Bool
  let exitCode: Int
  var name: String {
    if let label = label.nonempty { return label }
    if !title.isEmpty && !title.hasPrefix("~") && !title.hasPrefix("/") && !title.contains("@") {
      return title
    }
    return program
  }
  var path: String { name.contains(cwd.shortPath) || !label.isEmpty ? "" : cwd.shortPath }
  init(_ o: Object) {
    id = o.text("block_id")
    onboarding = o.text("creator_name") == "com.superlogical.onboarding"
    step = o.text("step")
    session = o.text("session_id")
    window = o.text("window_id")
    progress = o["progress"] as? Int
    statusCount = o["status_count"] as? Int ?? 0
    program = o.text("app").nonempty ?? o.text("program")
    title = o.text("status_title").nonempty ?? o.text("title")
    label = o.text("label")
    cwd = o.text("cwd")
    state = o.text("state")
    message = o.text("message")
    exited = o["exited"] as? Bool ?? false
    exitCode = o["exit_code"] as? Int ?? 0
  }
}
struct Layer: Identifiable {
  let id: String
  let floating, minimized: Bool
  let bounds: [CGFloat]
  let layout: Object
  let blocks: [Block]
  init(_ o: Object) {
    id = o.text("layer_id")
    floating = o.text("kind") == "floating"
    minimized = o["minimized"] as? Bool ?? false
    bounds = (o["bounds"] as? [Double] ?? [0, 0, 1, 1]).map { CGFloat($0) }
    layout = o.object("layout")
    blocks = o.rows("blocks").map(Block.init)
  }
}
struct Tab: Identifiable {
  let id, label, focus, zoom: String
  let layers: [Layer]
  var blocks: [Block] { layers.flatMap(\.blocks) }
  var focused: Block? { blocks.first { $0.id == focus } ?? blocks.first }
  var name: String { label.nonempty ?? focused?.name ?? "Terminal" }
  var path: String { label.isEmpty ? focused?.path ?? "" : "" }
  var alert: Block? {
    blocks.first { ["blocked", "error"].contains($0.state) } ?? blocks.first { !$0.state.isEmpty }
  }
  init(_ o: Object) {
    id = o.text("window_id")
    label = o.text("label")
    focus = o.text("focused_block_id")
    zoom = o.text("zoomed_block_id")
    layers = o.rows("layers").map(Layer.init)
  }
}
struct Session: Identifiable {
  let id, label: String
  var active: String
  let tabs: [Tab]
  init(_ o: Object) {
    id = o.text("session_id")
    label = o.text("label")
    active = o.text("active_window_id")
    tabs = o.rows("windows").map(Tab.init)
  }
  var tab: Tab? { tabs.first { $0.id == active } ?? tabs.first }
  mutating func keepSelection(_ prior: Session?) {
    if let prior, prior.id == id, tabs.contains(where: { $0.id == prior.active }) {
      active = prior.active
    }
  }
}

final class Bridge: @unchecked Sendable {
  let process = Process()
  private let writeQueue = DispatchQueue(label: "saurus.writer")
  private let input = Pipe()
  private let output = Pipe()
  private let errors = Pipe()
  private let address: String
  init(_ address: String) { self.address = address }
  func start(receive: @escaping (Object) -> Void, ended: @escaping (String) -> Void) throws {
    let exe = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Helpers/saurus")
    process.executableURL = exe
    process.arguments =
      (address.isEmpty ? [] : ["-S", address.hasPrefix("https://") ? address : "ssh://" + address])
      + ["bridge"]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    if let path =
      (UserDefaults.standard.dictionary(forKey: "preferences")?["remote_hosts.ssh.custom_path"]
      as? String)?.nonempty, !address.isEmpty
    {
      process.environment = ProcessInfo.processInfo.environment.merging([
        "SSH_AUTH_SOCK": (path as NSString).expandingTildeInPath
      ]) { _, v in v }
    }
    try process.run()
    let stdout = output.fileHandleForReading
    let stderr = errors.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async {
      var buffer = Data()
      while true {
        let chunk = stdout.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let i = buffer.firstIndex(of: 10) {
          let line = buffer[..<i]
          if let msg = try? JSONSerialization.jsonObject(with: line) as? Object {
            DispatchQueue.main.async { receive(msg) }
          }
          buffer.removeSubrange(...i)
        }
      }
      let issue = String(decoding: stderr.readDataToEndOfFile(), as: UTF8.self)
      DispatchQueue.main.async { ended(issue) }
    }
  }
  func send(_ method: String, _ args: Object, id: String = "") {
    let obj: Object = ["type": "request", "method": method, "payload": args, "id": id]
    guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
    data.append(10)
    let writer = input.fileHandleForWriting
    writeQueue.async { try? writer.write(contentsOf: data) }
  }
  func close() {
    try? input.fileHandleForWriting.close()
    if process.isRunning { process.terminate() }
  }
  deinit { close() }
}

@MainActor
final class Host: Identifiable {
  let id, label, address: String
  var sessions = [Session]()
  var active = ""
  var config = Object()
  var configError = ""
  var status = "Connecting…"
  var connected = false
  var bridge: Bridge?
  var replies = [String: (Object) -> Void]()
  var watching = Set<String>()
  var placement = [String: String]()
  var surfaces = [String: Surface]()
  var session: Session? { sessions.first { $0.id == active } ?? sessions.first }
  var tab: Tab? { session?.tab }
  var block: Block? { tab?.focused }
  init(_ id: String, _ label: String, _ address: String) {
    self.id = id
    self.label = label
    self.address = address
  }
  func call(_ method: String, _ args: Object = [:], reply: ((Object) -> Void)? = nil) {
    let id = UUID().uuidString
    if let reply { replies[id] = reply }
    bridge?.send(method, args, id: id)
  }
  func terminal(
    _ name: String, _ args: Object = [:], block: String? = nil, reply: ((Object) -> Void)? = nil
  ) {
    guard let key = block ?? self.block?.id else { return }
    call("block.method", ["block_id": key, "method": name, "args": args], reply: reply)
  }
  func watch(_ ids: Set<String>, controller: TerminalController) {
    // A change of layer mounts a new native NSView. Reattach even if the
    // set of visible terminal IDs stayed identical.
    var next = [String: String]()
    for l in tab?.layers ?? [] {
      for b in l.blocks where ids.contains(b.id) { next[b.id] = l.id }
    }
    guard watching != ids || placement != next else { return }
    watching = ids
    surfaces = surfaces.filter { ids.contains($0.key) && next[$0.key] == placement[$0.key] }
    placement = next
    for id in ids where surfaces[id] == nil {
      surfaces[id] = Surface(id, bridge: bridge!, controller: controller)
    }
    subscribeReadyPanes()
  }
  // Ghostty creates a provisional grid before SwiftUI lays out the pane.
  // Resize the PTY first. The subscription takes a snapshot and starts
  // live output under the same server lock, so no output falls in between.
  func subscribeReadyPanes() {
    call("saurus.watch", ["blocks": surfaces.compactMap { id, s in s.ready ? id : nil }])
  }
  func attached(_ id: String, _ surface: Surface) {
    guard surfaces[id] === surface, !surface.ready else { return }
    surface.awaiting?.cancel()
    let task = DispatchWorkItem { [weak self, weak surface] in
      guard let self, let surface, self.surfaces[id] === surface,
        surface.state.attachedPlatformView != nil
      else { return }
      surface.ready = true
      self.subscribeReadyPanes()
    }
    surface.awaiting = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: task)
  }
}

@MainActor
final class AccessibleTerminal: AppTerminalView {
  weak var session: InMemoryTerminalSession?
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
  override func accessibilityLabel() -> String? { "Terminal" }
  override func accessibilityValue() -> Any? { session?.readViewportText() }
}

@MainActor
final class Surface {
  let session: InMemoryTerminalSession
  let state: TerminalViewState
  var ready = false
  var awaiting: DispatchWorkItem?
  init(_ id: String, bridge: Bridge, controller: TerminalController) {
    session = InMemoryTerminalSession(
      write: { [weak bridge] bytes in
        bridge?.send(
          "block.method",
          ["block_id": id, "method": "write", "args": ["base64": bytes.base64EncodedString()]])
      },
      resize: { [weak bridge] size in
        guard size.columns > 1 && size.rows > 1 else { return }
        bridge?.send(
          "block.method",
          [
            "block_id": id, "method": "resize",
            "args": ["cols": Int(size.columns), "rows": Int(size.rows)],
          ])
      }, suppressesPixelOnlyResizes: true)
    state = TerminalViewState(controller: controller)
    state.makePlatformView = { [weak session] in
      let view = AccessibleTerminal(frame: .zero)
      view.session = session
      return view
    }
    state.configuration = TerminalSurfaceOptions(
      backend: .inMemory(session), resizeThrottleMilliseconds: 32)
    state.onClipboardConfirmationRequest = { req in
      let a = NSAlert()
      a.messageText = "Allow clipboard access?"
      a.informativeText = String(req.contents.prefix(600))
      a.addButton(withTitle: "Allow")
      a.addButton(withTitle: "Cancel")
      req.respond(allow: a.runModal() == .alertFirstButtonReturn)
    }
  }
}
