import AppKit
import CryptoKit
import SwiftUI

enum DiagnosticSection: String, Identifiable, CaseIterable {
  case binary = "Saurus Binary"
  case server = "Saurus Server"
  case api = "Saurus API"
  case sync = "SaurusSync"
  case network = "Network"
  case gpu = "GPU"
  var id: String { rawValue }
  var icon: String {
    switch self {
    case .binary: "terminal"
    case .server: "server.rack"
    case .api: "network"
    case .sync: "arrow.triangle.2.circlepath"
    case .network: "point.3.connected.trianglepath.dotted"
    case .gpu: "gauge.with.dots.needle.33percent"
    }
  }
}

struct TranscriptEntry: Identifiable {
  let id = UUID()
  var name: String
  var body: String
  let failed: Bool
  let at = Date()
}

struct DiagnosticLog: Sendable {
  var next: UInt64 = 0
  var inode: UInt64 = 0
  var contents = ""
  static let limit = 128 * 1024
  static var url: URL {
    let env = ProcessInfo.processInfo.environment
    let base = env["SAURUS_HOME"] ?? ("~/.local/state/saurus" as NSString).expandingTildeInPath
    return URL(fileURLWithPath: base).appendingPathComponent("server.log")
  }
  mutating func read(_ url: URL) throws {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let length = try file.seekToEnd()
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    let identity = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    if identity != inode || length < next {
      next = 0
      inode = identity
      contents = ""
    }
    guard length > next else { return }
    if length - next > Self.limit {
      next = length - UInt64(Self.limit)
      contents = ""
    }
    try file.seek(toOffset: next)
    let data = try file.read(upToCount: Self.limit) ?? Data()
    next += UInt64(data.count)
    contents = String((contents + String(decoding: data, as: UTF8.self)).suffix(Self.limit))
  }
}

@MainActor final class DiagnosticsModel: ObservableObject {
  static let shared = DiagnosticsModel()
  weak var workspace: Workspace?
  @Published var section: DiagnosticSection? = .server
  @Published var inspect = false
  @Published var log = DiagnosticLog()
  @Published var status = Object()
  @Published var hash = ""
  @Published var connection = "Disconnected"
  @Published var hostID = "local"
  @Published var calls = [TranscriptEntry]()
  @Published var events = [TranscriptEntry]()
  @Published var sessionID = ""
  @Published var clients = [Object]()
  @Published var method = "server.version"
  @Published var payload = ""
  @Published var hostVersion = 0
  private var pending = [String: String]()
  private var api: Bridge?
  private var tracking = false
  private var lastQuery = Date.distantPast
  var hosts: [Host] { workspace?.hosts ?? [] }
  var host: Host? { hosts.first(where: { $0.id == hostID }) }
  var usesRex: Bool { workspace?.usesRex == true }
  var isRunning: Bool { workspace?.local.connected == true }
  var executable: URL {
    Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
  }
  var launch: String {
    guard let path = BrowserPath.quoted(executable.path) else { return "" }
    return path + " server start"
  }
  func open(_ ws: Workspace) {
    workspace = ws
    if host == nil { hostID = ws.host.id }
    poll()
  }
  func poll() {
    guard let ws = workspace else { return }
    if section == .server && ws.local.connected && Date().timeIntervalSince(lastQuery) > 2.0 {
      lastQuery = Date()
      ws.local.call(ws.local.statusMethod) { [weak self] data in
        self?.status = fieldsForDisplay(data)
      }
    }
    if !ws.local.connected && !status.isEmpty { status = [:] }
    if section == .api || section == .sync || section == .server { hostVersion &+= 1 }
  }
  func monitor() async {
    while !Task.isCancelled {
      poll()
      if section == .server {
        let current = log
        let value = await Task.detached(priority: .utility) {
          var updated = current
          try? updated.read(DiagnosticLog.url)
          return updated
        }.value
        if !Task.isCancelled && log.next == current.next && log.contents == current.contents
          && (value.next != log.next || value.inode != log.inode)
        {
          log = value
        }
      }
      try? await Task.sleep(for: .seconds(1))
    }
  }
  func checksum() async {
    guard hash.isEmpty else { return }
    let url = executable
    hash = await Task.detached(priority: .utility) {
      guard let file = try? FileHandle(forReadingFrom: url) else { return "Unavailable" }
      defer { try? file.close() }
      var algorithm = SHA256()
      do {
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
          algorithm.update(data: data)
        }
        return algorithm.finalize().map { String(format: "%02x", $0) }.joined()
      } catch { return "Unavailable" }
    }.value
  }
  func stopServer() {
    guard let ws = workspace, !ws.usesRex, ws.local.connected else { return }
    let alert = NSAlert()
    alert.messageText = "Stop Saurus Server on this Mac?"
    alert.informativeText =
      "All local shells and running jobs will end. Save your work first. Starting the server again restores the layout with new shells."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Stop Server").hasDestructiveAction = true
    guard alert.runModal() == .alertSecondButtonReturn else { return }
    disconnect()
    AppPresence.shared.stopLocalServer(from: ws)
  }
  func connect() {
    disconnect()
    guard let host, host.connected else { return }
    connection = "Connecting…"
    let bridge = Bridge(host.activeAddress, raw: true)
    api = bridge
    do {
      try bridge.start(
        receive: { [weak self, weak bridge] msg in
          guard let self, let bridge, self.api === bridge else { return }
          self.receive(msg)
        },
        ended: { [weak self, weak bridge] problem in
          guard let self, let bridge, self.api === bridge else { return }
          self.disconnect()
          if !problem.isEmpty { self.connection = problem }
        })
      bridge.send("session.attach_all", ["event_scope": "all"], id: "subscribe")
    } catch {
      disconnect()
      connection = error.localizedDescription
    }
  }
  func disconnect() {
    let old = api
    api = nil
    old?.close()
    tracking = false
    pending.removeAll()
    clients = []
    connection = "Disconnected"
  }
  func selectHost(_ id: String) {
    hostID = id
    sessionID = ""
    events = []
    calls = []
    connect()
  }
  func refreshClients() {
    guard !sessionID.isEmpty else { return }
    api?.send("client.list", ["session_id": sessionID], id: "clients:" + sessionID)
  }
  nonisolated static func parse(_ text: String) throws -> Object? {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
    let value = try JSONSerialization.jsonObject(with: Data(text.utf8))
    if let object = value as? Object { return object }
    throw NSError(
      domain: "Saurus", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected a JSON object."])
  }
  nonisolated static func prettyJSON(_ value: Any) -> String {
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: value,
        options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    else { return "No response" }
    if data.count > 64 * 1024 {
      return String(decoding: data.prefix(64 * 1024), as: UTF8.self) + "\n…"
    }
    return String(decoding: data, as: UTF8.self)
  }
  private func append(_ item: TranscriptEntry, event: Bool = false) {
    if event {
      events.insert(item, at: 0)
      if events.count > 200 { events.removeLast() }
    } else {
      calls.insert(item, at: 0)
      if calls.count > 100 { calls.removeLast() }
    }
  }
  func invoke() {
    let command = method.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let api, tracking, !command.isEmpty else { return }
    do {
      let body = try Self.parse(payload)
      let key = UUID().uuidString
      pending[key] = command
      api.send(command, body, id: key)
    } catch {
      append(TranscriptEntry(name: command, body: error.localizedDescription, failed: true))
    }
  }
  func receive(_ msg: Object) {
    let id = msg.text("id")
    let failure = msg["error"] != nil
    switch msg.text("type") {
    case "response":
      if id == "subscribe" {
        tracking = !failure
        connection = failure ? msg.object("error").text("message") : "Connected · Subscribed"
      } else if id.hasPrefix("clients:") {
        if id == "clients:" + sessionID { clients = msg.object("payload").rows("clients") }
      } else if let name = pending.removeValue(forKey: id) {
        append(
          TranscriptEntry(
            name: name, body: Self.prettyJSON(msg["error"] ?? msg["payload"] ?? NSNull()),
            failed: failure))
      }
    case "event":
      let event = msg.object("payload")
      let child = event.object("payload").object("event")
      let name = child.text("type").nonempty ?? event.text("type")
      append(TranscriptEntry(name: name, body: Self.prettyJSON(event), failed: false), event: true)
    default: break
    }
  }
  var canSend: Bool {
    tracking && !method.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && pending.count < 32
  }
}
private func fieldsForDisplay(_ data: Object) -> Object {
  data.filter {
    ["version", "instance_id", "pid", "started_at", "session_count", "endpoint", "api_revision"]
      .contains($0.key)
  }
}
