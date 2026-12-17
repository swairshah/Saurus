import Foundation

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
          } else if !line.isEmpty {
            Log.transport.error("Dropped a malformed server line (\(line.count) bytes)")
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
    guard var data = try? JSONSerialization.data(withJSONObject: obj) else {
      Log.transport.error("Dropped an unserialisable request: \(method, privacy: .public)")
      return
    }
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
