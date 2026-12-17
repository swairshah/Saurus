import AppKit
import SwiftUI

struct TrafficEvent: Identifiable {
  enum Kind: String, CaseIterable {
    case connect = "Establish"
    case handshake = "Handshake"
    case request = "Request"
    case reply = "Response"
    case event = "Event"
    case snapshot = "Snapshot"
    case bytes = "Receiving data"
    case failure = "Failure"
    var tint: Color {
      switch self {
      case .connect: .indigo
      case .handshake: .mint
      case .request: .blue
      case .reply: .teal
      case .event: .purple
      case .snapshot: .orange
      case .bytes: .green
      case .failure: .red
      }
    }
  }
  let id = UUID()
  let kind: Kind
  let stream: UUID
  let name: String
  let timestamp: TimeInterval
  let duration: TimeInterval?
  let bytes: Int
}

// This records metadata at the app/helper boundary. Never retain request
// bodies, host addresses, terminal text or response data in the network log.
final class TrafficRecorder: @unchecked Sendable {
  static let shared = TrafficRecorder(
    recording: UserDefaults.standard.bool(forKey: "recordNetworkOnLaunch"))
  private let mutex = NSLock()
  private var enabled: Bool
  private var rows = [TrafficEvent]()
  private var streams = Set<UUID>()
  private var pending = [UUID: [String: (String, TimeInterval)]]()
  private var started = ProcessInfo.processInfo.systemUptime
  private var elapsed: TimeInterval = 0
  private var time: TimeInterval {
    elapsed + (enabled ? ProcessInfo.processInfo.systemUptime - started : 0)
  }
  init(recording: Bool = false) { enabled = recording }
  struct Snapshot {
    var recording = false
    var duration: TimeInterval = 0
    var events = [TrafficEvent]()
    var connections = 0
  }
  func snapshot() -> Snapshot {
    mutex.withLock {
      Snapshot(recording: enabled, duration: time, events: rows, connections: streams.count)
    }
  }
  func setRecording(_ active: Bool) {
    mutex.withLock {
      guard active != enabled else { return }
      elapsed = time
      started = ProcessInfo.processInfo.systemUptime
      enabled = active
      pending.removeAll()
    }
  }
  func clear() {
    mutex.withLock {
      rows.removeAll()
      pending.removeAll()
      elapsed = 0
      started = ProcessInfo.processInfo.systemUptime
    }
  }
  private func track(
    _ stream: UUID, _ kind: TrafficEvent.Kind, _ name: String, _ count: Int = 0,
    _ start: TimeInterval? = nil
  ) {
    guard enabled else { return }
    let now = time
    if rows.count >= 5000 { rows.removeFirst(500) }
    rows.append(
      TrafficEvent(
        kind: kind, stream: stream, name: name, timestamp: now,
        duration: start.map { max(0, now - $0) }, bytes: count))
  }
  func connect(_ stream: UUID) {
    mutex.withLock {
      streams.insert(stream)
      track(stream, .connect, "Opening connection")
    }
  }
  func close(_ stream: UUID, failed: Bool) {
    mutex.withLock {
      streams.remove(stream)
      pending[stream] = nil
      track(stream, failed ? .failure : .connect, "Connection closed")
    }
  }
  func outgoing(_ stream: UUID, _ method: String, id: String, bytes: Int) {
    mutex.withLock {
      guard enabled else { return }
      if !id.isEmpty && (pending[stream]?.count ?? 0) < 1024 {
        pending[stream, default: [:]][id] = (method, time)
      }
      track(stream, .request, method, bytes)
    }
  }
  func incoming(_ stream: UUID, _ msg: Object, bytes: Int, first: Bool) {
    mutex.withLock {
      guard enabled else { return }
      if first { track(stream, .handshake, "First message") }
      switch msg.text("type") {
      case "response":
        let original = pending[stream]?.removeValue(forKey: msg.text("id"))
        track(
          stream, msg["error"] == nil ? .reply : .failure, original?.0 ?? "Response", bytes,
          original?.1)
      case "state", "replay": track(stream, .snapshot, msg.text("type"), bytes)
      case "output": track(stream, .bytes, "Terminal output", bytes)
      case "event": track(stream, .event, msg.object("payload").text("type"), bytes)
      default: track(stream, .event, msg.text("type"), bytes)
      }
    }
  }
}

struct NetworkDiagnostics: View {
  @State private var snapshot = TrafficRecorder.shared.snapshot()
  @State private var filter = ""
  @State private var muted = Set<TrafficEvent.Kind>()
  @AppStorage("recordNetworkOnLaunch") private var onLaunch = false
  private let recorder = TrafficRecorder.shared
  var body: some View {
    let events = snapshot.events.filter {
      !muted.contains($0.kind)
        && (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter))
    }
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button {
          recorder.setRecording(!snapshot.recording)
          snapshot = recorder.snapshot()
        } label: {
          Label(
            snapshot.recording ? "Stop" : "Record",
            systemImage: snapshot.recording ? "stop.fill" : "record.circle"
          ).foregroundStyle(.red)
        }
        Button {
          recorder.clear()
          snapshot = recorder.snapshot()
        } label: {
          Image(systemName: "clear")
        }.help("Clear").disabled(snapshot.events.isEmpty)
        Toggle("Record from Launch", isOn: $onLaunch)
        Spacer()
        TextField("Filter methods and events", text: $filter).textFieldStyle(.roundedBorder).frame(
          maxWidth: 225)
      }
      HStack {
        Text(String(format: "%.1fs recorded", snapshot.duration))
        Spacer()
        Text("\(snapshot.connections) open")
        Text("· \(events.count) messages")
        Text(
          "· "
            + ByteCountFormatter.string(
              fromByteCount: Int64(events.reduce(0) { $0 + $1.bytes }), countStyle: .file))
      }.monospacedDigit().foregroundStyle(.secondary)
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 106), alignment: .leading)], alignment: .leading
      ) {
        ForEach(TrafficEvent.Kind.allCases, id: \.self) { kind in
          Button {
            if !muted.insert(kind).inserted { muted.remove(kind) }
          } label: {
            HStack(spacing: 5) {
              Circle().fill(kind.tint).frame(width: 8, height: 8)
              Text(kind.rawValue)
            }.opacity(muted.contains(kind) ? 0.38 : 1)
          }.buttonStyle(.plain).font(.caption)
        }
      }
      chart(events)
      Divider()
      if events.isEmpty {
        ContentUnavailableView(
          snapshot.recording ? "Waiting for activity" : "No matching activity",
          systemImage: "network",
          description: Text(
            snapshot.recording
              ? "Use a terminal to see traffic." : "Press Record to capture new activity."))
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(events.reversed()) { e in
              HStack(spacing: 7) {
                Circle().fill(e.kind.tint).frame(width: 7, height: 7)
                Text(String(format: "%7.3fs", e.timestamp)).foregroundStyle(.secondary)
                Text(e.name).lineLimit(1)
                Spacer()
                if let latency = e.duration { Text(String(format: "%.1fms", 1000 * latency)) }
                Text("\(e.bytes) B").foregroundStyle(.secondary).frame(
                  minWidth: 55, alignment: .trailing)
              }.font(.system(size: 11, design: .monospaced))
            }
          }
        }
      }
    }.padding(18).task {
      while !Task.isCancelled {
        snapshot = recorder.snapshot()
        try? await Task.sleep(for: .milliseconds(300))
      }
    }
  }
  func chart(_ events: [TrafficEvent]) -> some View {
    let duration = max(1, snapshot.duration)
    return Canvas { context, size in
      let rowHeight = size.height / CGFloat(TrafficEvent.Kind.allCases.count)
      for i in 0...10 {
        context.fill(
          Path(CGRect(x: CGFloat(i) * size.width / 10, y: 0, width: 0.6, height: size.height)),
          with: .color(.secondary.opacity(0.17)))
      }
      for e in events {
        let i = TrafficEvent.Kind.allCases.firstIndex(of: e.kind) ?? 0
        let x = e.timestamp / duration * size.width
        let width = max(2, (e.duration ?? 0) / duration * size.width)
        let rect = CGRect(
          x: max(0, x - width), y: CGFloat(i) * rowHeight + 1, width: width, height: rowHeight - 2)
        context.fill(
          Path(roundedRect: rect, cornerRadius: 2), with: .color(e.kind.tint.opacity(0.83)))
      }
    }.frame(height: 134).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
      .accessibilityLabel("Timeline of requests and events")
  }
}
