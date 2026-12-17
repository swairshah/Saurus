import Foundation

enum ReleaseChannel: String, CaseIterable {
  case stable, preview, snapshot
  var allowed: Set<String> {
    switch self {
    case .stable: []
    case .preview: ["preview"]
    case .snapshot: ["snapshot", "preview"]
    }
  }
  var detail: String {
    switch self {
    case .stable: "Public releases."
    case .preview: "Try upcoming releases before they reach Stable."
    case .snapshot: "Bleeding edge. Expect some instability."
    }
  }
}

enum UpdateAutomation: String, CaseIterable { case notify, download, install }
enum CheckFrequency: String, CaseIterable {
  case hour, day, week, manual
  var label: String {
    switch self {
    case .hour: "Every Hour (default)"
    case .day: "Every Day"
    case .week: "Every Week"
    case .manual: "Manually"
    }
  }
  var interval: TimeInterval? {
    switch self {
    case .hour: 3600
    case .day: 86400
    case .week: 604800
    case .manual: nil
    }
  }
  func due(last: Date?, now: Date) -> Bool {
    guard let interval else { return false }
    guard let last else { return true }
    return last > now || now.timeIntervalSince(last) >= interval
  }
}

enum UpdatePhase: String {
  case idle, checking, current, available, downloading, preparing, ready, installing, failed
  var busy: Bool { [.checking, .downloading, .preparing, .installing].contains(self) }
  var canChangeChannel: Bool { [.idle, .current, .available, .failed].contains(self) }
  var button: String {
    switch self {
    case .checking: "Checking…"
    case .downloading: "Downloading…"
    case .preparing: "Preparing…"
    case .available: "Download Update"
    case .ready: "Relaunch to Update"
    case .installing: "Installing…"
    case .failed: "Try Again"
    default: "Check Now"
    }
  }
}

enum UpdateIntent {
  case offer, download, now, whenIdle
  init(_ level: UpdateAutomation) {
    switch level {
    case .notify: self = .offer
    case .download: self = .download
    case .install: self = .whenIdle
    }
  }
  func shouldInstall(visible: Bool, hiddenSince: Date?, now: Date) -> Bool {
    if self == .now { return true }
    guard self == .whenIdle, !visible, let hiddenSince else { return false }
    return now.timeIntervalSince(hiddenSince) >= 3
  }
}

// Only invoked for a selected local release directory. An HTTPS distribution
// build passes its pinned SUFeedURL directly to Sparkle.
final class LocalUpdateFeed {
  private let process = Process()
  private let lifetime = Pipe()
  private let output = Pipe()
  func open(_ directory: URL, executable: URL) async throws -> String {
    guard
      FileManager.default.isReadableFile(
        atPath: directory.appendingPathComponent("appcast.xml").path)
    else {
      throw NSError(
        domain: "Saurus", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey:
            "No local release feed. Choose a folder containing appcast.xml."
        ])
    }
    process.executableURL = executable
    process.arguments = ["update-source", directory.path]
    process.standardInput = lifetime
    process.standardOutput = output
    try process.run()
    let read = output.fileHandleForReading
    return try await Task.detached(priority: .utility) {
      let bytes = read.availableData
      guard !bytes.isEmpty, bytes.count <= 512,
        let line = String(data: bytes, encoding: .utf8)?.trimmingCharacters(
          in: .whitespacesAndNewlines),
        line.hasPrefix("http://127.0.0.1:"), line.hasSuffix("/appcast.xml")
      else { throw CocoaError(.fileReadUnknown) }
      return line
    }.value
  }
  func close() { try? lifetime.fileHandleForWriting.close() }
  deinit { close() }
}
