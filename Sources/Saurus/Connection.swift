import Combine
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
  let app, iconName: String
  let foregroundPID, statusPID: Int
  let programTitle: Bool
  let progress: Int?
  let statusCount: Int
  let statusTitle: String
  let statusUpdatedAt: Date?
  let workStarted: String
  let statusRows: [Object]
  let metadataPending: Bool
  let onboarding, plugin: Bool
  let creator, flavor: String
  let methods: [String]
  let step: String
  let exited: Bool
  let exitCode: Int
  var methodSymbol: String {
    switch flavor {
    case "com.superlogical.fs.fs": "folder"
    case "com.superlogical.audio.microphone": "mic"
    case "com.superlogical.audio.speaker": "speaker.wave.2"
    case "com.superlogical.tunnel.listen", "com.superlogical.tunnel.dial": "arrow.left.arrow.right"
    default: "puzzlepiece.extension"
    }
  }
  var name: String { label.nonempty ?? automaticName }
  var automaticName: String {
    if programTitle { return title }
    if !title.isEmpty && !title.hasPrefix("~") && !title.hasPrefix("/") && !title.contains("@") {
      return title
    }
    return program
  }
  // A terminal's pane label is independent of the tab. Built-in and
  // plugin panes may only have a label to identify them.
  var tabLabel: String? {
    (plugin || onboarding || automaticName.isEmpty) ? label.nonempty : nil
  }
  init(_ o: Object) {
    id = o.text("block_id")
    creator = o.text("creator_name")
    onboarding = creator == "com.superlogical.onboarding"
    // Only a shell has a terminal data channel. Built-in services also
    // expose a method schema and can occupy a split or a floating pane.
    plugin = !creator.isEmpty && !onboarding && creator != "com.superlogical.terminal"
    flavor = o.text("flavor")
    methods = o["plugin_methods"] as? [String] ?? []
    step = o.text("step")
    session = o.text("session_id")
    window = o.text("window_id")
    progress = o["progress"] as? Int
    statusCount = o["status_count"] as? Int ?? 0
    statusTitle = o.text("status_title")
    statusUpdatedAt = o.text("status_updated_at").nonempty.flatMap(serverDate)
    workStarted = o.text("work_started")
    statusRows = o.rows("status_rows")
    metadataPending = o["metadata_pending"] as? Bool == true
    app = o.text("app")
    let identity = ProgramArtwork.identity(o)
    program = identity.program
    iconName = identity.icon
    foregroundPID = o.object("foreground")["pid"] as? Int ?? o["pid"] as? Int ?? 0
    statusPID = o["status_pid"] as? Int ?? 0
    title = identity.title
    programTitle = TerminalTitle.isProgramTitle(o, displayed: identity.title)
    let rawLabel = o.text("label")
    let isShell = creator == "com.superlogical.terminal" && rawLabel == "shell"
    label = isShell || rawLabel == "Block \(id.suffix(8))" ? "" : rawLabel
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
  let id, label: String
  var focus, zoom, tiledZoom: String
  let layers: [Layer]
  var blocks: [Block] { layers.flatMap(\.blocks) }
  private(set) var recentPanes: [String] = []
  private(set) var hiddenWindows = [String]()
  private(set) var focusAfterMinimize: String?
  mutating func inheritPaneOrder(from prior: Tab?) {
    let live = Set(blocks.map(\.id))
    recentPanes = (prior?.recentPanes ?? []).filter { live.contains($0) && $0 != focus }
    if live.contains(focus) { recentPanes.insert(focus, at: 0) }

    // Raising the next focused window can change stacking order. Remember
    // which window was actually minimized last, scoped to this tab.
    let hidden = layers.filter(\.minimized)
    guard !hidden.isEmpty else {
      hiddenWindows = []
      focusAfterMinimize = nil
      return
    }
    let ids = Set(hidden.map(\.id))
    hiddenWindows = (prior?.hiddenWindows ?? []).filter(ids.contains)
    let existing = Set(hiddenWindows)
    let added = hidden.filter { !existing.contains($0.id) }
    hiddenWindows += added.map(\.id)
    if let prior, prior.focus != focus {
      focusAfterMinimize = added.contains { layer in
        layer.blocks.contains { $0.id == prior.focus }
      } ? focus : nil
    } else {
      focusAfterMinimize = prior?.hiddenWindows.last == hiddenWindows.last
        ? prior?.focusAfterMinimize : nil
    }
  }
  var iconBlocks: [Block] {
    let all = blocks
    var byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let ordered = ([focus] + recentPanes).compactMap { byID.removeValue(forKey: $0) }
    return ordered + all.filter { byID[$0.id] != nil }
  }
  var focused: Block? { blocks.first { $0.id == focus } ?? blocks.first }
  var name: String { label.nonempty ?? focused?.tabLabel ?? focused?.automaticName ?? "Terminal" }
  var path: String {
    guard label.isEmpty, let block = focused, block.tabLabel == nil else { return "" }
    let path = block.cwd.shortPath
    return block.automaticName.contains(path) ? "" : path
  }
  var alert: Block? {
    blocks.first { ["blocked", "error"].contains($0.state) } ?? blocks.first { !$0.state.isEmpty }
  }
  init(_ o: Object) {
    id = o.text("window_id")
    let rawLabel = o.text("label")
    label = rawLabel == "Window \(id.suffix(8))" ? "" : rawLabel
    focus = o.text("focused_block_id")
    zoom = o.text("zoomed_block_id")
    tiledZoom = o.text("tiled_zoomed_block_id")
    layers = o.rows("layers").map(Layer.init)
    // Older servers expose only the active zoom.
    if tiledZoom.isEmpty, !zoom.isEmpty,
      layers.contains(where: { !$0.floating && $0.blocks.contains { $0.id == zoom } })
    {
      tiledZoom = zoom
    }
  }

  func zoomedPane(in layer: Layer) -> String? {
    let id = layer.floating ? zoom : tiledZoom
    return !id.isEmpty && layer.blocks.contains(where: { $0.id == id }) ? id : nil
  }

  func displayedPanes(in layer: Layer) -> [Block] {
    guard !layer.minimized else { return [] }
    guard let selected = zoomedPane(in: layer) else { return layer.blocks }
    return layer.blocks.filter { $0.id == selected }
  }

  // Match session.focus_block before its reply arrives. Floating windows
  // can take focus without changing the tiled pane underneath them.
  mutating func focusPane(_ id: String, restoringZoom: Bool? = nil) {
    guard let layer = layers.first(where: { $0.blocks.contains { $0.id == id } }) else { return }
    focus = id
    let maximized = restoringZoom ?? (zoomedPane(in: layer) == id)
    zoom = maximized ? id : ""
    if !layer.floating { tiledZoom = zoom }
  }
}
struct Session: Identifiable {
  let id, label: String
  let revision: Int
  var active: String
  var tabs: [Tab]
  init(_ o: Object) {
    id = o.text("session_id")
    revision = o["revision"] as? Int ?? 0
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

// A helper can write diagnostics while it is still serving requests. Read
// continuously so a full stderr pipe cannot block stdout or process exit.
final class HelperDiagnostics {
  private let finished = DispatchGroup()
  private var tail = Data()

  init(_ pipe: Pipe, limit: Int = 4096) {
    let handle = pipe.fileHandleForReading
    let queue = DispatchQueue(label: "saurus.diagnostics")
    let stream = DispatchIO(type: .stream, fileDescriptor: handle.fileDescriptor, queue: queue) {
      _ in try? handle.close()
    }
    finished.enter()
    stream.setLimit(lowWater: 1)
    stream.setLimit(highWater: 16384)
    stream.read(offset: 0, length: .max, queue: queue) { [self] done, data, _ in
      if let data {
        tail.append(contentsOf: data)
        if tail.count > limit { tail.removeFirst(tail.count - limit) }
      }
      if done {
        stream.close()
        finished.leave()
      }
    }
  }

  func onFinish(_ completion: @escaping @MainActor (String) -> Void) {
    finished.notify(queue: .main) { [self] in
      MainActor.assumeIsolated { completion(String(decoding: tail, as: UTF8.self)) }
    }
  }
}

// A history snapshot can span hundreds of pipe reads. Search only the
// new bytes and keep just the incomplete line between reads.
struct BridgeLines {
  private var partial = Data()

  mutating func read(_ chunk: Data, receive: (Data) -> Void) {
    chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      guard let base = bytes.baseAddress else { return }
      var start = 0
      while start < bytes.count, let newline = memchr(base + start, 10, bytes.count - start) {
        let end = base.distance(to: newline)
        let line = chunk[(chunk.startIndex + start)..<(chunk.startIndex + end)]
        if partial.isEmpty {
          receive(line)
        } else {
          partial.append(line)
          receive(partial)
          partial = Data()
        }
        start = end + 1
      }
      if start < bytes.count { partial.append(chunk.suffix(bytes.count - start)) }
    }
  }
}

// Reserve a place in the pane's input stream before an asynchronous action
// starts. Lua replies can become ready in any order. An upload must wait
// for its turn even to start, since the server inserts its path directly.
@MainActor final class PendingPaneInput {
  fileprivate weak var bridge: Bridge?
  fileprivate let block: String
  fileprivate var action: ((PendingPaneInput) -> Void)?
  var onCancel: (() -> Void)?
  var active: Bool { bridge != nil }

  fileprivate init(_ bridge: Bridge, _ block: String) {
    self.bridge = bridge
    self.block = block
  }

  func runInOrder(_ action: @escaping (PendingPaneInput) -> Void) {
    self.action = action
    bridge?.advanceInput(block)
  }

  func finish(deliver: Bool) {
    bridge?.resumeInput(self, deliver: deliver)
  }
}

final class Bridge: @unchecked Sendable {
  // Readers drain independently of the main queue. At quit the app can
  // wait for all helpers together, even if a window just disappeared.
  private static let desktopReaders = DispatchGroup()
  static func finishDisconnectsOnQuit() {
    _ = desktopReaders.wait(timeout: .now() + .milliseconds(500))
  }

  let process = Process()
  private let writeQueue = DispatchQueue(label: "saurus.writer")
  @MainActor private var pendingInput = [String: [PendingPaneInput]]()
  @MainActor private var advancingInput = Set<String>()
  // Only the writer touches these buffers. Ghostty can produce text on
  // another thread while the Mac is awaiting a Lua callback or an upload.
  private var followingInput = [String: [Data]]()
  private let input = Pipe()
  private let output = Pipe()
  private let errors = Pipe()
  private let address: String
  private var closed = false
  private let raw: Bool
  private let agent: SSHAgent?
  private let traceID = UUID()
  init(_ address: String, raw: Bool = false, helperURL: URL? = nil, agent: SSHAgent? = nil) {
    self.agent = agent
    self.address = address
    self.raw = raw
    process.executableURL =
      helperURL
      ?? Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Helpers/saurus")
  }
  func start(
    recoveryToken: String? = nil, receive: @escaping (Object) -> Void,
    ended: @escaping (String) -> Void
  ) throws {
    process.arguments =
      (address.isEmpty ? [] : ["-S", HostEndpoint.target(address)])
      + (raw ? ["bridge", "--raw", "--autostart=false"] : ["bridge"])
    let recovery = recoveryToken != nil && !raw
    if recovery { process.arguments?.append("--desktop-recovery") }
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    if HostEndpoint.target(address).hasPrefix("ssh://") {
      let options =
        UserDefaults.standard.dictionary(forKey: "preferences") as? [String: String] ?? [:]
      process.environment = try (agent ?? SSHAgent(options)).environment(
        for: address, base: ProcessInfo.processInfo.environment)
    }
    let trace = TrafficRecorder.shared
    let traceID = self.traceID
    trace.connect(traceID)
    do { try process.run() } catch {
      trace.close(traceID, failed: true)
      throw error
    }
    if recovery {
      var line = Data((recoveryToken ?? "").utf8)
      guard line.count <= 255, !line.contains(10), !line.contains(13) else {
        throw CocoaError(.fileWriteUnknown)
      }
      line.append(10)
      try input.fileHandleForWriting.write(contentsOf: line)
    }
    let stdout = output.fileHandleForReading
    let diagnostics = HelperDiagnostics(errors)
    let readers = recovery ? Self.desktopReaders : nil
    DispatchQueue.global(qos: .userInitiated).async(group: readers) {
      var lines = BridgeLines()
      var first = true
      var awaitingHandshake = recovery
      while true {
        let chunk = stdout.availableData
        if chunk.isEmpty { break }
        lines.read(chunk) { line in
          if let msg = try? JSONSerialization.jsonObject(with: line) as? Object {
            // Recovery belongs to this app and its helper. It is never a
            // traffic event or a server action, even when recording is on.
            if msg.text("type") == "saurus.recovery" {
              if awaitingHandshake { DispatchQueue.main.async { receive(msg) } }
            } else {
              if awaitingHandshake {
                // A legacy SSH helper went straight to regular messages.
                DispatchQueue.main.async { receive(["type": "saurus.recovery"]) }
              }
              trace.incoming(traceID, msg, bytes: line.count, first: first)
              first = false
              DispatchQueue.main.async { receive(msg) }
            }
            awaitingHandshake = false
          }
        }
      }
      diagnostics.onFinish { issue in
        trace.close(traceID, failed: !issue.isEmpty)
        ended(issue)
      }
    }
  }
  @MainActor func holdInput(_ block: String) -> PendingPaneInput {
    let step = PendingPaneInput(self, block)
    pendingInput[block, default: []].append(step)
    writeQueue.async { self.followingInput[block, default: []].append(Data()) }
    return step
  }

  @MainActor fileprivate func advanceInput(_ block: String) {
    // A ready key may finish synchronously. Drain any such run iteratively.
    guard advancingInput.insert(block).inserted else { return }
    defer { advancingInput.remove(block) }
    while let step = pendingInput[block]?.first, let action = step.action {
      step.action = nil
      action(step)
    }
  }

  @MainActor func cancelInput(_ block: String) {
    guard let steps = pendingInput.removeValue(forKey: block) else { return }
    for step in steps {
      step.bridge = nil
      step.onCancel?()
    }
    // Dropping just the failed step could submit a later Return against
    // a partial command. Discard everything waiting behind it in this pane.
    writeQueue.async { self.followingInput[block] = nil }
  }

  @MainActor func cancelAllInput() {
    for block in pendingInput.keys { cancelInput(block) }
  }

  @MainActor fileprivate func resumeInput(_ step: PendingPaneInput, deliver: Bool) {
    let block = step.block
    guard pendingInput[block]?.first === step else { return }
    guard deliver else { cancelInput(block); return }
    step.bridge = nil
    pendingInput[block]?.removeFirst()
    if pendingInput[block]?.isEmpty == true { pendingInput[block] = nil }
    writeQueue.async {
      guard let data = self.followingInput[block]?.removeFirst() else { return }
      if self.followingInput[block]?.isEmpty == true { self.followingInput[block] = nil }
      if !data.isEmpty { try? self.input.fileHandleForWriting.write(contentsOf: data) }
    }
    advanceInput(block)
  }
  func send(_ method: String, _ args: Object?, id: String = "", keyboard: Bool = false) {
    var obj: Object = ["type": "request", "method": method, "id": id]
    obj["payload"] = args
    guard var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
    TrafficRecorder.shared.outgoing(traceID, method, id: id, bytes: data.count)
    data.append(10)
    let writer = input.fileHandleForWriting
    let block = keyboard ? args?.text("block_id") : nil
    writeQueue.async { [data] in
      if let block, let index = self.followingInput[block]?.indices.last {
        self.followingInput[block]?[index].append(data)
      } else {
        try? writer.write(contentsOf: data)
      }
    }
  }
  func close(unexpected: Bool = false) {
    guard !closed else { return }
    closed = true
    let writer = input.fileHandleForWriting
    guard process.isRunning, process.arguments?.contains("--desktop-recovery") == true else {
      try? writer.close()
      if process.isRunning { process.terminate() }
      return
    }
    // SSH closes stdin on a lost connection, too. Queue an explicit marker
    // after any pending requests only when the user meant to disconnect.
    writeQueue.async {
      if !unexpected {
        try? writer.write(contentsOf: Data("{\"type\":\"saurus.disconnect\"}\n".utf8))
      }
      try? writer.close()
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
      if process.isRunning { process.terminate() }
    }
  }
  deinit { close() }
}

@MainActor
final class Host: Identifiable {
  let id: String
  var label, address: String
  var record = Object()
  var homeToken = ""
  var rexToken = ""
  var approvalToken: String { homeToken.nonempty ?? rexToken }
  var endpoints: [String] { record["endpoints"] as? [String] ?? [address] }
  var icon: String {
    let name = record.text("icon")
    return !name.isEmpty && NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
      ? name : "desktopcomputer"
  }
  func nextEndpoint() {
    let values = endpoints
    guard !values.isEmpty else { return }
    address = values[((values.firstIndex(of: address) ?? -1) + 1) % values.count]
  }
  var sessions = [Session]()
  var desktopSnapshots = DesktopSnapshots()
  var pendingTabOrders: [String: PendingTabOrder] = [:]
  var sessionsEndpoint: String?
  var active = ""
  var config = Object() {
    didSet {
      if config.text("key_revision").isEmpty
        || config.text("key_revision") != oldValue.text("key_revision")
      {
        cachedShortcuts = nil
      }
    }
  }
  private var cachedShortcuts: (
    overrides: [String: String], edits: [ShortcutEdit], bindings: ShortcutBindings
  )?
  func keyboard(overrides: [String: String], edits: [ShortcutEdit] = []) -> ShortcutBindings {
    if let cache = cachedShortcuts, cache.overrides == overrides, cache.edits == edits {
      return cache.bindings
    }
    let value = ShortcutBindings(config: config, overrides: overrides, edits: edits)
    cachedShortcuts = (overrides, edits, value)
    return value
  }
  var configError = ""
  var statusMethod = "server.status"
  var serverBuild: ServerBuild?
  var status = "Connecting…"
  var connected = false
  var connectionGeneration: UInt64 = 0
  // A transport generation changes on every attempt. The undo stack belongs
  // to a logical client and survives a confirmed resume of that same client.
  private(set) var undoScope = UUID()
  private(set) var controlID = ""
  private var recoveryEndpoint = ""
  private var resolvedEndpoint: String?
  // New transfers and forwards belong to the server owning this session.
  // Keep the saved address unmodified for editing and future discovery.
  var activeAddress: String {
    address == recoveryEndpoint ? resolvedEndpoint ?? address : address
  }
  private var recoveryToken = ""
  private var recoveryDeadline: ContinuousClock.Instant?

  func tokenForConnection(now: ContinuousClock.Instant = .now) -> String {
    guard address == recoveryEndpoint, let deadline = recoveryDeadline,
      now < deadline else { return "" }
    return recoveryToken
  }

  func retryDelay(attempt: Int, local: Bool, now: ContinuousClock.Instant = .now) -> Double? {
    let count = endpoints.count
    let delay = attempt < count ? 0.12 : Double(min(10, attempt))
    if local || attempt <= max(4, count - 1) { return delay }
    // Give a previously connected host the rest of its recovery window.
    // Don't keep dialing a new host indefinitely or retry an expired token.
    guard let deadline = recoveryDeadline, now.advanced(by: .seconds(delay)) < deadline else {
      return nil
    }
    return delay
  }

  func rememberConnection(_ message: Object) {
    let id = message.text("client_id")
    if id.isEmpty || id != controlID || message["resumed"] as? Bool != true {
      undoScope = UUID()
    }
    controlID = id
    recoveryEndpoint = address
    let resolved = HostEndpoint.resolved(address, port: message.text("endpoint_port"))
    resolvedEndpoint = resolved == address ? nil : resolved
    recoveryToken = message.text("token")
    recoveryDeadline = nil
  }

  func endConnection(unexpected: Bool, now: ContinuousClock.Instant = .now) {
    let failedResume = recoveryDeadline != nil && resolvedEndpoint != nil && address == recoveryEndpoint
    if unexpected && !recoveryToken.isEmpty && !failedResume {
      // Repeated failures cannot extend the original server deadline.
      if recoveryDeadline == nil { recoveryDeadline = now.advanced(by: .seconds(60)) }
    } else {
      controlID = ""
      recoveryToken = ""
      recoveryEndpoint = ""
      resolvedEndpoint = nil
      recoveryDeadline = nil
      undoScope = UUID()
    }
  }

  var bridge: Bridge?
  var legacyProbe: Task<Void, Never>?
  var legacyIcons = [String: String]()
  var replies = [String: (Object) -> Void]()
  var routes = [String: (Object) -> Void]()
  var pendingHostActions = [String: (action: String, session: String?, block: String?)]()
  var watching = Set<String>()
  var watchedGuides = [String: String]()
  var openingGuide = false
  var unseenOutput = Set<String>()
  var sizesOnWatch = false
  var supportsSelectionRanges = false
  var supportsActionReplies = false
  var supportsTerminalNotifications = false
  weak var workspace: Workspace?
  var pendingTabFocus: (token: String, tab: String)?
  var usesPublicBridge = false
  var serverReplies = false
  var supportsTabPreparation = false
  var selectionGeneration: UInt64 = 0
  var pendingSelection: (session: String, tab: String?)?
  var terminalLaunch: TerminalLaunchInput?
  var pendingSplitRatios = [String: Double]()
  let dividerMoves = DividerMoves()
  var pendingLayerBounds = [String: LayerMove]()
  struct TabAddress: Hashable {
    let session, window: String
  }
  struct PanePlacement: Equatable {
    let tab: TabAddress
    let layer: String
  }
  var visibleTabAddress: TabAddress?
  var parkedTabs = [TabAddress]()
  // Keep a split together. Limit the number of native parsers and their
  // scrollback regardless of how many windows the server advertises.
  static let parkedPaneLimit = 48
  private var deferredRelease: DispatchWorkItem?
  private var splitMountDeadline: DispatchWorkItem?
  var placement = [String: PanePlacement]()
  var fontOverrides = [String: Double]()
  var closingBlocks = Set<String>()
  var uploads = [String: PaneUploads]()
  // Keep one completed screen per host as bytes. Rendering a hidden pane
  // would wake its terminal parser even if the user never returns to it.
  struct CompletionPreview {
    static let limit = 256 * 1024
    let session, block, token: String
    let data: Data
  }
  private(set) var completionPreview: CompletionPreview?
  var surfaces = [String: Surface]() {
    didSet {
      for (id, prior) in oldValue where surfaces[id] !== prior {
        discardPreview(block: id)
        prior.awaiting?.cancel()
        prior.output.enabled = false
      }
    }
  }
  func rememberPreview(_ message: Object) {
    let id = message.text("block_id"), sid = message.text("session_id")
    let encoded = message.text("data")
    let limit = CompletionPreview.limit
    guard connected, !usesPublicBridge, !watching.contains(id), session?.id != sid,
      surfaces[id]?.ready == true, placement[id]?.tab.session == sid,
      !closingBlocks.contains(id), let token = message.text("token").nonempty,
      encoded.utf8.count <= ((limit + 2) / 3) * 4, let bytes = Data(base64Encoded: encoded),
      !bytes.isEmpty, bytes.count <= limit
    else { return }
    completionPreview = CompletionPreview(session: sid, block: id, token: token, data: bytes)
  }
  func discardPreview(block: String) {
    if completionPreview?.block == block { completionPreview = nil }
  }
  func expirePreview(token: String) {
    if completionPreview?.token == token { completionPreview = nil }
  }

  // A watch reactivates the entire selected session. Only acknowledge a
  // screen we actually applied. The server replays the others as usual.
  private func applyPreview(for sid: String) -> String? {
    guard let preview = completionPreview, preview.session == sid else { return nil }
    completionPreview = nil
    let id = preview.block
    guard watching.contains(id), !closingBlocks.contains(id), placement[id]?.tab.session == sid,
      let surface = surfaces[id], surface.ready else { return nil }
    surface.receive(preview.data, replay: true, serverReplies: true)
    return preview.token
  }
  func hasPane(_ id: String) -> Bool {
    !id.isEmpty && !closingBlocks.contains(id)
      && sessions.contains { session in
        session.tabs.contains { $0.blocks.contains { $0.id == id } }
      }
  }
  func markClosing(_ ids: Set<String>, pending: Bool) {
    if pending { closingBlocks.formUnion(ids) } else { closingBlocks.subtract(ids) }
    if pending {
      for id in ids {
        bridge?.cancelInput(id)
        uploads.removeValue(forKey: id)?.stop()
      }
    }
    for id in ids { surfaces[id]?.output.enabled = !pending && watching.contains(id) }
  }
  var session: Session? {
    sessions.first { $0.id == active } ?? sessions.first { $0.label != "Quick Terminal" }
  }
  var tab: Tab? { session?.tab }
  var block: Block? { tab?.focused }
  init(_ id: String, _ label: String, _ address: String) {
    self.id = id
    self.label = label
    self.address = address
  }
  func call(_ method: String, _ args: Object = [:], reply: ((Object) -> Void)? = nil) {
    guard let bridge else { return }
    if method == "session.focus_block" && !hasPane(args.text("block_id")) { return }
    let id = UUID().uuidString
    if let reply { replies[id] = reply }
    bridge.send(method, args, id: id)
  }
  func terminal(
    _ name: String, _ args: Object = [:], block: String? = nil, reply: ((Object) -> Void)? = nil
  ) {
    guard let key = block ?? self.block?.id, !closingBlocks.contains(key) else { return }
    call("block.method", ["block_id": key, "method": name, "args": args], reply: reply)
  }
  // Only retain views that were actually mounted on this host. A new
  // pane, or one moved between layers, must measure its own grid first.
  private func includeParkedPanes(
    beside visible: TabAddress?, in next: inout [String: PanePlacement]
  ) {
    guard let visible else {
      parkedTabs.removeAll()
      return
    }
    if let prior = visibleTabAddress, prior != visible {
      parkedTabs.insert(prior, at: 0)
    }
    guard !parkedTabs.isEmpty else { return }
    var live = [TabAddress: Tab]()
    for session in sessions {
      for tab in session.tabs { live[TabAddress(session: session.id, window: tab.id)] = tab }
    }
    var remaining = Self.parkedPaneLimit
    parkedTabs = parkedTabs.filter { address in
      guard address != visible, remaining > 0, let tab = live[address] else { return false }
      var retained = [String: PanePlacement]()
      for layer in tab.layers where !layer.minimized {
        let position = PanePlacement(tab: address, layer: layer.id)
        for pane in tab.displayedPanes(in: layer) {
          let id = pane.id
          guard !closingBlocks.contains(id), placement[id] == position,
            let surface = surfaces[id], surface.ready, surface.state.attachedPlatformView != nil
          else { continue }
          retained[id] = position
        }
      }
      guard !retained.isEmpty, retained.count <= remaining else { return false }
      remaining -= retained.count
      next.merge(retained) { current, _ in current }
      return true
    }
  }

  // Relinquish both the native views and the PTY sizes when another
  // window takes a tab or macOS asks us to shed background state.
  func releaseParkedTabs(windowID: String? = nil) {
    let released = Set(parkedTabs.filter { windowID == nil || $0.window == windowID })
    guard !released.isEmpty else { return }
    parkedTabs.removeAll { released.contains($0) }
    placement = placement.filter { !released.contains($0.value.tab) }
    surfaces = surfaces.filter { placement[$0.key] != nil }
    subscribeReadyPanes()
  }

  // An explicit tab change takes the grid of each visible pane once, as
  // its view reports a usable size. Restoring a window remains passive.
  private var pendingTabGrids = Set<String>()
  func watch(
    _ ids: Set<String>, controller: TerminalController, workspace: Workspace,
    selectingTab: Bool = false
  ) {
    unseenOutput.subtract(ids)
    self.workspace = workspace
    if let requested = explicitSelection {
      let selected = block.flatMap { ids.contains($0.id) ? surfaces[$0.id] : nil }
      if workspace.host !== self || selected !== requested { explicitSelection = nil }
    }
    guard let bridge else { return }
    // A change of layer mounts a new native NSView. Reattach even if the
    // set of visible terminal IDs stayed identical.
    var next = [String: PanePlacement]()
    var visible: TabAddress?
    if workspace.host === self, let session, let tab = workspace.tab {
      let address = TabAddress(session: session.id, window: tab.id)
      visible = address
      for layer in tab.layers {
        for pane in layer.blocks where ids.contains(pane.id) {
          next[pane.id] = PanePlacement(tab: address, layer: layer.id)
        }
      }
    }
    let changed = visible != visibleTabAddress
    if changed {
      pendingTabGrids = selectingTab ? ids : []
    } else {
      pendingTabGrids.formIntersection(ids)
    }
    includeParkedPanes(beside: visible, in: &next)
    guard changed || watching != ids || placement != next else { return }
    splitMountDeadline?.cancel()
    splitMountDeadline = nil
    let changedPanes = watching != ids
    let previouslyReady = Set(surfaces.compactMap { $1.ready ? $0 : nil })
    visibleTabAddress = visible
    surfaces = surfaces.filter { next[$0.key] != nil && next[$0.key] == placement[$0.key] }
    for (id, surface) in surfaces where watching.contains(id) != ids.contains(id) {
      if !ids.contains(id) { surface.park() }
      surface.output.enabled = ids.contains(id) && !closingBlocks.contains(id)
    }
    watching = ids
    placement = next
    for id in ids where surfaces[id] == nil {
      surfaces[id] = Surface(id, bridge: bridge, controller: controller, fontSize: fontOverrides[id])
      surfaces[id]?.output.enabled = !closingBlocks.contains(id)
      surfaces[id]?.onReattach = { [weak self, weak workspace] in
        guard let self, self.terminalLaunch?.pane == id, workspace?.host === self,
          workspace?.block?.id == id else { return }
        workspace?.focus()
      }
      surfaces[id]?.linkSource = { [weak self, weak workspace] in
        guard let self, let workspace, let b = self.tab?.blocks.first(where: { $0.id == id }) else {
          return nil
        }
        return PreviewSource(workspace, self, b)
      }
      surfaces[id]?.preferences(workspace)
      if let sid = session?.id {
        let generation = connectionGeneration
        surfaces[id]?.reportFocus = { [weak self] focused in
          guard let self, generation == self.connectionGeneration else { return }
          self.call("block.event", [
            "session_id": sid, "block_id": id,
            "event": ["type": "focus", "payload": ["action": focused ? "in" : "out"]] as Object,
          ])
        }
        surfaces[id]?.pasteAttachment = { [weak self, weak workspace] board, drop in
          guard let self, let workspace, generation == self.connectionGeneration else {
            return true
          }
          return Insertion(workspace, host: self, session: sid, block: id).paste(board, drop: drop)
        }
      }
    }
    if previouslyReady.contains(where: { surfaces[$0]?.ready != true }) {
      if supportsTabPreparation, changed, visible != nil, ids.isDisjoint(with: previouslyReady) {
        // Let the next measured mount release the old grid in the same
        // batch. Still release promptly if AppKit never mounts the tab.
        deferredRelease?.cancel()
        let release = DispatchWorkItem { [weak self, weak bridge] in
          guard let self, let bridge, self.bridge === bridge else { return }
          self.subscribeReadyPanes()
        }
        deferredRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: release)
      } else {
        subscribeReadyPanes()
      }
    } else if changedPanes && !previouslyReady.isEmpty
      && (!supportsTabPreparation || !ids.isDisjoint(with: previouslyReady)) {
      // Retained views get no new mount callback. Tell the bridge which
      // panes need output now and which can be prepared in the background.
      subscribeReadyPanes()
    }
  }
  // A client action can select a tab without raising its window. Let that
  // one pane take a full-screen grid, including when it still needs layout.
  // An automatic state refresh in an inactive window stays passive.
  private weak var explicitSelection: Surface?
  func activateSelectedPane() {
    guard workspace?.window?.isKeyWindow == false, let id = block?.id, watching.contains(id),
      let pane = surfaces[id] else { return }
    explicitSelection = pane
    if pane.ready {
      subscribeReadyPanes(activating: id)
    }
  }

  // The subscription orders the measured PTY size before the first key.
  func subscribeReadyPanes(activating id: String? = nil, sizes: [String: [String: Int]] = [:]) {
    deferredRelease?.cancel()
    deferredRelease = nil
    let ready = surfaces.compactMap { id, s in s.ready && !closingBlocks.contains(id) ? id : nil }
    // The public bridge uses visibility to manage its streams. Native
    // servers use this list to identify views that answer VT queries.
    let responders = serverReplies && !usesPublicBridge ? [] : ready.filter { watching.contains($0) }
    var request: Object = [
      "blocks": ready, "notify_paused": true, "visible_blocks": responders,
    ]
    if !usesPublicBridge { request["defer_background"] = true }
    if workspace?.host === self, !ready.isEmpty, let session {
      request["prefetch_session_id"] = session.id
      let taking = pendingTabGrids.intersection(ready)
      if !taking.isEmpty {
        request["take_blocks"] = Array(taking)
        pendingTabGrids.subtract(taking)
      }
      if let token = applyPreview(for: session.id) { request["completion_preview"] = token }
    }
    if !sizes.isEmpty {
      if sizesOnWatch {
        request["sizes"] = sizes
      } else {
        for (pane, size) in sizes { terminal("resize", size, block: pane) }
      }
    }
    if let id, let pane = surfaces[id], ready.contains(id), workspace?.host === self,
      workspace?.window?.isKeyWindow != false || explicitSelection === pane
    {
      explicitSelection = nil
      request["interactive"] = id
    }
    call("saurus.watch", request)
  }
  func attached(_ id: String, _ surface: Surface, measured: TerminalGridMetrics? = nil) {
    guard surfaces[id] === surface, !surface.ready else { return }
    surface.awaiting?.cancel()
    if let measured, mountSelectedPane(id, surface, measured) {
      // Let SwiftUI finish publishing the size before replaying native events.
      workspace?.completeMountedSessionAction(on: self)
      DispatchQueue.main.async { [weak self] in self?.deliverLaunchInput() }
      return
    }
    let task = DispatchWorkItem { [weak self, weak surface] in
      guard let self, let surface, self.surfaces[id] === surface, !surface.ready else { return }
      self.mountReadyPanes()
    }
    surface.awaiting = task
    // Let @Published finish setting surfaceSize. A single pane has no
    // siblings to collect, and mount still waits for Ghostty's parser grid.
    if watching.count == 1 {
      DispatchQueue.main.async(execute: task)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: task)
    }
  }

  // An explicitly selected terminal can start an ordered resize while
  // Ghostty reflows. Keep split mounts atomic and restored windows passive.
  private func mountSelectedPane(_ id: String, _ surface: Surface, _ size: TerminalGridMetrics) -> Bool {
    guard usesPublicBridge, supportsTabPreparation, sizesOnWatch, watching == [id],
      pendingTabGrids.contains(id), !closingBlocks.contains(id),
      let window = workspace?.window, surface.state.attachedPlatformView?.window === window
    else { return false }
    return surface.output.mountMeasured(
      size,
      onReady: { [weak self, weak surface] in
        guard let self, let surface else { return }
        self.releaseInitialScreen(id, surface)
      }
    ) { measured in
      surface.initialScreen = InitialScreen()
      surface.awaiting = nil
      surface.ready = true
      subscribeReadyPanes(activating: id, sizes: [id: measured])
    }
  }

  func releaseInitialScreen(_ id: String, _ surface: Surface) {
    guard surfaces[id] === surface, let screen = surface.initialScreen else { return }
    surface.initialScreen = nil
    for message in screen.messages { workspace?.receive(message, self) }
  }

  // SwiftUI mounts a split tab one view at a time. Include all the measured
  // siblings in this frame, leaving any unmeasured views for their callbacks.
  private func mountReadyPanes(allowPartial: Bool = false) {
    var mounts = [(String, SurfaceOutput, [String: Int])]()
    for (id, surface) in surfaces {
      guard surface.awaiting != nil, !surface.ready, !closingBlocks.contains(id),
        surface.state.attachedPlatformView != nil, let grid = surface.state.surfaceSize,
        let args = SurfaceOutput.resizeArguments(InMemoryTerminalViewport(
          columns: grid.columns, rows: grid.rows,
          cellWidthPixels: grid.cellWidthPixels, cellHeightPixels: grid.cellHeightPixels))
      else { continue }
      mounts.append((id, surface.output, args))
    }
    var subscribed = false
    SurfaceOutput.mount(
      mounts, waitForSiblings: supportsTabPreparation && !allowPartial ? waitForSplitPanes : nil,
      retry: { [weak self] in self?.mountReadyPanes() }
    ) { sizes in
      splitMountDeadline?.cancel()
      splitMountDeadline = nil
      for id in sizes.keys {
        surfaces[id]?.awaiting?.cancel()
        surfaces[id]?.awaiting = nil
        surfaces[id]?.ready = true
      }
      let active = block.flatMap { sizes[$0.id] == nil ? nil : $0.id }
      subscribeReadyPanes(activating: active, sizes: sizes)
      subscribed = true
    }
    // Mount locks each output through subscription. Release those locks
    // before replaying input that needs the same outputs.
    guard subscribed else { return }
    deliverLaunchInput()
    workspace?.completeMountedSessionAction(on: self)
  }
  // Ghostty's IO threads can finish a few milliseconds apart. Let the
  // final callback open the whole group in one trip. A stalled sibling
  // cannot hold up the other panes for more than one additional frame.
  private func waitForSplitPanes() {
    guard splitMountDeadline == nil else { return }
    let deadline = DispatchWorkItem { [weak self] in
      self?.splitMountDeadline = nil
      self?.mountReadyPanes(allowPartial: true)
    }
    splitMountDeadline = deadline
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: deadline)
  }
}

@MainActor
final class AccessibleTerminal: TerminalInputView {
  weak var session: InMemoryTerminalSession?
  var pointerGesture: TerminalPointerGesture?
  var linkPress = false
  var linkMenuPress = false
  let selectionCorners = SelectionCorners()
  override func rightMouseDown(with event: NSEvent) {
    linkMenuPress = handleLink(event, menu: true)
    if !linkMenuPress { super.rightMouseDown(with: event) }
  }
  override func rightMouseUp(with event: NSEvent) {
    if linkMenuPress {
      linkMenuPress = false
      return
    }
    super.rightMouseUp(with: event)
  }
  override func mouseDown(with event: NSEvent) {
    pointerGesture = TerminalPointerGesture(self, event)
    linkPress = handleLink(event, menu: false)
    guard !linkPress else { return }
    super.mouseDown(with: event)
    selectionCorners.update(self)
  }
  override func mouseDragged(with event: NSEvent) {
    guard !linkPress else { return }
    super.mouseDragged(with: event)
    pointerGesture?.drag(self, event)
    selectionCorners.update(self)
  }
  override func mouseUp(with event: NSEvent) {
    defer {
      pointerGesture?.finish(self, event)
      pointerGesture = nil
      linkPress = false
    }
    if linkPress { return }
    super.mouseUp(with: event)
    selectionCorners.update(self)
  }
  private var earlyScroll = InitialScroll()
  func discardEarlyScroll() { earlyScroll = InitialScroll() }
  func deliverEarlyScroll() {
    let events = earlyScroll.take()
    guard window != nil, !isHiddenOrHasHiddenAncestor, let pane = linkSurface,
      pane.output.enabled, pane.state.attachedPlatformView === self, !pane.display.exited
    else { return }
    for event in events { applyScroll(event) }
  }
  override func scrollWheel(with event: NSEvent) {
    if linkSurface?.scroller?.scrollCopy(event) == true { return }
    if let pane = linkSurface, !pane.screenReady {
      if pane.output.enabled { earlyScroll.append(event) }
      return
    }
    applyScroll(event)
  }
  private func applyScroll(_ event: NSEvent) {
    if event.scrollingDeltaY != 0 || event.scrollingDeltaX != 0 {
      if terminalState?.isMouseCaptured == true || linkSurface?.display.alternateScreen == true {
        terminalState?.clearTerminalSelection()
      } else {
        linkSurface?.scroller?.reveal()
      }
    }
    // Ghostty's scroll API carries only deltas. After a tab switch the new
    // surface may never have seen the stationary pointer, so mouse-reporting
    // programs need the event's cell before the first wheel delta.
    if terminalState?.isMouseCaptured == true,
      visibleRect.contains(convert(event.locationInWindow, from: nil))
    {
      super.mouseMoved(with: event)
    }
    super.scrollWheel(with: event)
    linkSurface?.display.sampleAfterOutput()
    selectionCorners.update(self)
  }
  override func selectAll(_ sender: Any?) {
    super.selectAll(sender)
    selectionCorners.update(self)
  }
  // Ghostty starts a new surface focused. AppKit may attach every split
  // after the window's last key notification, without a responder change.
  // Reconcile once per surface, including a rebuild after the first layout.
  private weak var focusSurface: TerminalSurface?
  private func syncInitialFocus() {
    guard let window, let surface = terminalState?.surface, surface !== focusSurface else { return }
    focusSurface = surface
    if window.isKeyWindow && window.firstResponder === self && !isHiddenOrHasHiddenAncestor {
      _ = super.becomeFirstResponder()
    } else {
      _ = super.resignFirstResponder()
    }
  }
  override func layout() {
    super.layout()
    syncInitialFocus()
    linkSurface?.display.sampleAfterOutput()
  }
  override func becomeFirstResponder() -> Bool {
    // A background window can remember its keyboard target. The superclass
    // will focus that target when the window actually becomes key.
    let accepted = window?.isKeyWindow == true ? super.becomeFirstResponder() : acceptsFirstResponder
    if accepted { linkSurface?.display.focusChanged() }
    return accepted
  }
  override func resignFirstResponder() -> Bool {
    let accepted = super.resignFirstResponder()
    if accepted { linkSurface?.display.focusChanged() }
    return accepted
  }
  override func viewDidHide() {
    discardEarlyScroll()
    super.viewDidHide()
    if window?.firstResponder === self { _ = super.resignFirstResponder() }
    focusSurface = nil
    linkSurface?.display.focusChanged()
  }
  override func viewDidUnhide() {
    super.viewDidUnhide()
    focusSurface = nil
    syncInitialFocus()
    linkSurface?.display.focusChanged()
  }
  override func viewDidMoveToWindow() {
    if window == nil { discardEarlyScroll() }
    super.viewDidMoveToWindow()
    focusSurface = nil
    syncInitialFocus()
    linkSurface?.display.moved(to: window)
    // SwiftUI can return a parked view after the selection's focus pass.
    // It already has a grid, so no initial resize will drain held keys.
    if window != nil, let pane = linkSurface, pane.ready { pane.onReattach?() }
    selectionCorners.update(self)
  }
  var pasteAttachment: ((NSPasteboard, Bool) -> Bool)?
  var clipboard: () -> NSPasteboard = { .general }
  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    if pasteAttachment?(sender.draggingPasteboard, true) == true { return true }
    return super.performDragOperation(sender)
  }
  // Ghostty can consume command-V as a key binding before AppKit dispatches paste(_:).
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.isFunctionChord { return false }
    if event.type == .keyDown, window?.firstResponder === self,
      event.modifierFlags.intersection([.command, .control, .shift, .option]) == .command,
      event.charactersIgnoringModifiers?.lowercased() == "v",
      pasteAttachment?(clipboard(), false) == true
    {
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
  override func paste(_ sender: Any?) {
    if pasteAttachment?(clipboard(), false) != true { super.paste(sender) }
  }
  @IBAction func pasteAsPlainText(_ sender: Any?) {
    super.paste(sender)
  }
  override func copy(_ sender: Any?) {
    shine()
    super.copy(sender)
  }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
  override func accessibilityLabel() -> String? { "Terminal" }
  override func accessibilityValue() -> Any? { session?.readViewportText() }
}

// A native view may deliver one last grid size after the model removed it.
// Only callbacks from a currently mounted, live surface may reach the PTY.
final class SurfaceOutput: @unchecked Sendable {
  private let lock = NSLock()
  private var active = true
  private var queuedKeys = [Data: (key: ScriptedKey, session: String)]()
  private var grid = Grid()
  private var onResize: (@MainActor @Sendable () -> Void)?
  private var onInitialGrid: (@MainActor @Sendable () -> Void)?

  // Ghostty's IO thread tells us when reflow is complete, but only the
  // platform view reports cell pixels. Either callback can arrive first.
  struct Grid {
    var parser: InMemoryTerminalViewport?
    var measured: InMemoryTerminalViewport?
    var sent: [String: Int]?

    func matches(_ args: [String: Int]) -> Bool {
      guard let parser else { return false }
      return args["cols"] == Int(parser.columns) && args["rows"] == Int(parser.rows)
    }

    mutating func nextResize() -> [String: Int]? {
      guard let parser, let sent else { return nil }
      let viewport: InMemoryTerminalViewport
      if let measured, measured.columns == parser.columns, measured.rows == parser.rows,
        measured.cellWidthPixels > 0, measured.cellHeightPixels > 0
      {
        viewport = measured
      } else {
        viewport = parser
      }
      guard let next = SurfaceOutput.resizeArguments(viewport),
        SurfaceOutput.needsResize(from: sent, to: next) else { return nil }
      self.sent = sent.merging(next) { _, new in new }
      return next
    }
  }

  var enabled: Bool {
    get { lock.withLock { active } }
    set { lock.withLock { active = newValue } }
  }
  static func resizeArguments(_ size: InMemoryTerminalViewport) -> [String: Int]? {
    guard size.columns > 1 && size.rows > 1 else { return nil }
    var args = ["cols": Int(size.columns), "rows": Int(size.rows)]
    // Ghostty reports the grid before the first drawable has measured its cells.
    if size.cellWidthPixels > 0 && size.cellHeightPixels > 0 {
      args["cell_width_px"] = Int(size.cellWidthPixels)
      args["cell_height_px"] = Int(size.cellHeightPixels)
    }
    return args
  }
  // Native keys are encoded asynchronously by Ghostty. A script key still
  // needs server-side client.key semantics, but must not pass earlier input.
  // The in-memory backend calls receive_buffer once per nonempty write.
  // Put a one-use token on that queue and consume it here, before the bridge.
  @MainActor func enqueue(_ key: ScriptedKey, session: String, via state: TerminalViewState) -> Bool {
    let token = UUID().uuidString
    let bytes = Data(token.utf8)
    lock.withLock { queuedKeys[bytes] = (key, session) }
    if state.performBindingAction("text:" + token) { return true }
    lock.withLock { queuedKeys[bytes] = nil }
    return false
  }

  func send(_ bridge: Bridge?, _ id: String, _ bytes: Data) {
    lock.withLock {
      if !queuedKeys.isEmpty, let entry = queuedKeys.removeValue(forKey: bytes) {
        if active, let bridge { entry.key.send(on: bridge, session: entry.session, block: id) }
        return
      }
      guard active else { return }
      // The pane may no longer be watched when pending input reaches the
      // bridge. Preserve its terminal identity across a tab switch.
      bridge?.send("block.method", [
        "block_id": id, "creator_name": "com.superlogical.terminal",
        "method": "write", "args": ["base64": bytes.base64EncodedString()],
      ], keyboard: true)
    }
  }
  // Only reserve the exact view measurement, including both pixel metrics.
  // A late callback from the provisional grid must never undo that resize.
  @MainActor func mountMeasured(
    _ measurement: TerminalGridMetrics, onReady: @escaping @MainActor @Sendable () -> Void,
    subscribe: ([String: Int]) -> Void
  ) -> Bool {
    lock.withLock {
      guard active, grid.sent == nil, let measured = grid.measured,
        measured.cellWidthPixels > 0, measured.cellHeightPixels > 0,
        measurement.columns == measured.columns, measurement.rows == measured.rows,
        measurement.cellWidthPixels == measured.cellWidthPixels,
        measurement.cellHeightPixels == measured.cellHeightPixels,
        let size = Self.resizeArguments(measured), !grid.matches(size) else { return false }
      grid.sent = size
      onResize = nil
      onInitialGrid = onReady
      subscribe(size)
      return true
    }
  }

  // Normal mounts subscribe once the view and parser agree on the cell grid.
  @MainActor static func mount(
    _ mounts: [(String, SurfaceOutput, [String: Int])],
    waitForSiblings: (@MainActor () -> Void)? = nil,
    retry: @escaping @MainActor @Sendable () -> Void,
    subscribe: ([String: [String: Int]]) -> Void
  ) {
    // Only the main actor locks multiple outputs. Each IO callback uses one.
    var sizes = [String: [String: Int]]()
    for (id, output, args) in mounts {
      output.lock.lock()
      guard output.grid.matches(args) else {
        output.onResize = retry
        continue
      }
      output.onResize = nil
      sizes[id] = args
    }
    defer { for (_, output, _) in mounts { output.lock.unlock() } }
    guard !sizes.isEmpty else { return }
    if sizes.count < mounts.count, let waitForSiblings {
      waitForSiblings()
      return
    }
    for (id, output, args) in mounts where sizes[id] != nil { output.grid.sent = args }
    subscribe(sizes)
  }
  static func needsResize(from previous: [String: Int], to next: [String: Int]) -> Bool {
    // IO can report the grid again without the measured cell pixels.
    // Omitted metrics preserve the previous values on both servers.
    next.contains { previous[$0.key] != $0.value }
  }
  func resize(_ bridge: Bridge?, _ id: String, _ size: InMemoryTerminalViewport) {
    lock.withLock {
      grid.parser = size
      if let onResize {
        self.onResize = nil
        DispatchQueue.main.async(execute: onResize)
      }
      sendResizeIfNeeded(bridge, id)
    }
  }
  func measure(_ bridge: Bridge?, _ id: String, _ size: InMemoryTerminalViewport) {
    lock.withLock {
      grid.measured = size
      sendResizeIfNeeded(bridge, id)
    }
  }
  // Hold the output lock through enqueue so the two callbacks cannot swap order.
  private func sendResizeIfNeeded(_ bridge: Bridge?, _ id: String) {
    if let onInitialGrid {
      guard let measured = grid.measured, let size = Self.resizeArguments(measured),
        grid.matches(size) else { return }
      self.onInitialGrid = nil
      DispatchQueue.main.async(execute: onInitialGrid)
    }
    guard active, let args = grid.nextResize() else { return }
    bridge?.send("block.method", ["block_id": id, "method": "resize", "args": args])
  }
}

// Keep the first replay and any following live bytes in order until the
// parser has its real grid. Bound a stalled renderer to one public snapshot
// (256 MiB, base64 on the helper pipe) plus a small burst of live output.
struct InitialScreen {
  private(set) var messages = [Object]()
  private var remaining = 344 << 20

  mutating func append(_ message: Object) -> Bool {
    let bytes = message.text("data").utf8.count
    guard messages.count < 4096, bytes <= remaining else { return false }
    remaining -= bytes
    messages.append(message)
    return true
  }
}

@MainActor
final class Surface {
  let output = SurfaceOutput()
  weak var scroller: TerminalScroller?
  let session: InMemoryTerminalSession
  let state: TerminalViewState
  private var measurements: AnyCancellable?
  private var focusChanges: AnyCancellable?
  var reportFocus: ((Bool) -> Void)?
  var onReattach: (() -> Void)?
  let display = TerminalDisplay()
  var selectionBackground: CGColor?
  var pasteAttachment: ((NSPasteboard, Bool) -> Bool)?
  var linkSource: (() -> PreviewSource?)?
  var hoveredLink: String?
  var ready = false
  var initialScreen: InitialScreen?
  var awaiting: DispatchWorkItem?
  // A measured grid can accept keystrokes while the display is connecting.
  // Wheel input first needs Ghostty to know whether to scroll history, emit
  // arrow keys or send mouse reports. The parser runs on a separate queue.
  private(set) var screenReady = false
  private var parsingFirstScreen = false
  func receive(_ bytes: Data, replay: Bool, serverReplies: Bool) {
    display.receive(bytes, replay: replay, serverReplies: serverReplies)
    guard !screenReady, !parsingFirstScreen, replay || !bytes.isEmpty else { return }
    parsingFirstScreen = true
    Task { [weak self, session] in
      let parsed = await Task.detached(priority: .userInitiated) {
        session.waitForPendingOutput()
      }.value
      guard let self else { return }
      self.parsingFirstScreen = false
      self.screenReady = parsed
      if parsed { (self.state.attachedPlatformView as? AccessibleTerminal)?.deliverEarlyScroll() }
    }
  }
  // Ghostty keeps parsing on a detached view and stops its display link.
  // TerminalViewState holds this view weakly, so retain it until SwiftUI
  // asks to display it again. Its delegate and link back to us are weak.
  private var parkedView: AppTerminalView?
  func park() {
    if state.isFocused && output.enabled && display.reportsFocus { reportFocus?(false) }
    parkedView = state.attachedPlatformView
    (parkedView as? AccessibleTerminal)?.pointerGesture = nil
    (parkedView as? AccessibleTerminal)?.discardEarlyScroll()
    hoveredLink = nil
  }
  init(_ id: String, bridge: Bridge, controller: TerminalController, fontSize: Double? = nil) {
    let gate = output
    session = InMemoryTerminalSession(
      write: { [weak bridge] bytes in
        gate.send(bridge, id, bytes)
      },
      resize: { [weak bridge] size in
        gate.resize(bridge, id, size)
      }, suppressesPixelOnlyResizes: false)
    state = TerminalViewState(controller: controller)
    // AppKit can change focus without a layout RPC (window activation or
    // the command palette). Let the server deduplicate it against pane moves.
    focusChanges = state.$isFocused.removeDuplicates().dropFirst().sink { [weak self] focused in
      guard let self, self.output.enabled, self.display.reportsFocus else { return }
      self.reportFocus?(focused)
    }
    measurements = state.$surfaceSize.compactMap { $0 }.sink { [weak bridge] size in
      gate.measure(bridge, id, InMemoryTerminalViewport(
        columns: size.columns, rows: size.rows,
        cellWidthPixels: size.cellWidthPixels, cellHeightPixels: size.cellHeightPixels))
    }
    state.makePlatformView = { [weak self, weak session, weak state] in
      if let view = self?.parkedView {
        self?.parkedView = nil
        return view
      }
      let view = AccessibleTerminal(frame: .zero)
      view.linkSurface = self
      view.session = session
      view.terminalState = state
      view.selectionCorners.background = self?.selectionBackground
      view.pasteAttachment = self?.pasteAttachment
      return view
    }
    state.configuration = TerminalSurfaceOptions(
      backend: .inMemory(session), fontSize: fontSize.map(Float.init), resizeThrottleMilliseconds: 32)
  }
}
