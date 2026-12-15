import AppKit
import CoreServices

// A download is bound to the exact connection and terminal that displayed
// the link. A subsequent tab switch or a failover must not change its source.
@MainActor final class PreviewSource {
  weak var workspace: Workspace?
  weak var host: Host?
  let block, session, address, label, directory: String
  let generation: UInt64
  let local: Bool

  init(_ ws: Workspace, _ h: Host, _ pane: Block) {
    workspace = ws
    host = h
    block = pane.id
    session = pane.session.nonempty ?? h.session?.id ?? ""
    directory = pane.cwd
    address = h.address
    label = h.label
    generation = h.connectionGeneration
    local = ws.local === h
  }

  var connected: Bool {
    guard let h = host, h.connected, h.connectionGeneration == generation, h.address == address
    else { return false }
    return h.sessions.contains { s in
      s.id == session && s.tabs.contains { t in t.blocks.contains { $0.id == block } }
    }
  }
  func command(path: String) throws -> Process {
    guard let ws = workspace, !local, connected, !address.isEmpty, VisibleLinks.safeFile(path),
      !address.contains("://")
        || ["unix://", "ssh://", "https://"].contains(where: address.hasPrefix)
    else { throw PreviewFailure.disconnected }
    let process = Process()
    process.executableURL =
      ws.helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    process.arguments = [
      "-S", address.contains("://") ? address : "ssh://" + address,
      "preview-stream", "-s", session, "-b", block, "--", path,
    ]
    process.environment = try SSHAgent(ws.prefs).environment(
      for: address, base: ProcessInfo.processInfo.environment)
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    return process
  }
}

enum PreviewFailure: LocalizedError {
  case disconnected, incomplete, insufficientSpace, invalidName
  var errorDescription: String? {
    switch self {
    case .disconnected: return "The original terminal is no longer connected."
    case .incomplete: return "The host couldn’t send the complete file."
    case .insufficientSpace: return "This Mac doesn’t have enough free space for the file."
    case .invalidName: return "The file name can’t be used on this Mac."
    }
  }
}

final class PreviewFile: @unchecked Sendable {
  let directory: URL
  let url: URL
  init(name: String) throws {
    guard !name.isEmpty, ![".", ".."].contains(name), name.utf8.count <= 255,
      !name.contains("/"), !name.contains(":"),
      name.rangeOfCharacter(from: .controlCharacters) == nil
    else { throw PreviewFailure.invalidName }
    let fm = FileManager.default
    directory = fm.temporaryDirectory.appendingPathComponent(
      "Saurus-Preview-\(UUID().uuidString)", isDirectory: true)
    url = directory.appendingPathComponent(name, isDirectory: false)
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }
  deinit { try? FileManager.default.removeItem(at: directory) }

  // Never replace an earlier download. Explicit Open Link creates a durable
  // copy. Quick Look alone keeps the temporary file only while viewing it.
  func save(in root: URL, host: String) throws -> URL {
    let fm = FileManager.default
    let valid = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-. "))
    let label = String(
      host.unicodeScalars.map { valid.contains($0) ? Character($0) : "_" }.prefix(60)
    )
    .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    let folder = root.appendingPathComponent("Saurus", isDirectory: true)
      .appendingPathComponent(label.nonempty ?? "Remote", isDirectory: true)
    for dir in [folder.deletingLastPathComponent(), folder] {
      try fm.createDirectory(
        at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
        throw PreviewFailure.invalidName
      }
    }
    var index = 1
    while true {
      let ext = url.pathExtension
      let suffix = ext.isEmpty ? "" : "." + ext
      let name =
        index == 1
        ? url.lastPathComponent
        : url.deletingPathExtension().lastPathComponent + " \(index)" + suffix
      let dest = folder.appendingPathComponent(name, isDirectory: false)
      do {
        try fm.copyItem(at: url, to: dest)
        return dest
      } catch CocoaError.fileWriteFileExists { index += 1 }
    }
  }

  func receive(_ pipe: FileHandle, progress: (Int64, Int64) -> Void) throws {
    var header = Data()
    while header.count < 8 {
      guard let bytes = try pipe.read(upToCount: 8 - header.count), !bytes.isEmpty else {
        throw PreviewFailure.incomplete
      }
      header.append(bytes)
    }
    let size = header.withUnsafeBytes { Int64(bigEndian: $0.loadUnaligned(as: Int64.self)) }
    guard size >= 0 else { throw PreviewFailure.incomplete }
    if let available = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
      .volumeAvailableCapacity, size > available
    {
      throw PreviewFailure.insufficientSpace
    }
    guard
      FileManager.default.createFile(
        atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else {
      throw CocoaError(.fileWriteUnknown)
    }
    let stream = try FileHandle(forWritingTo: url)
    defer { try? stream.close() }
    var written: Int64 = 0
    var last = Date.distantPast
    while let data = try pipe.read(upToCount: 65536), !data.isEmpty {
      written += Int64(data.count)
      guard written <= size else { throw PreviewFailure.incomplete }
      try stream.write(contentsOf: data)
      if Date().timeIntervalSince(last) >= 0.06 || written == size {
        progress(written, size)
        last = Date()
      }
    }
    guard written == size else { throw PreviewFailure.incomplete }
    try stream.close()
    var target = url
    var values = URLResourceValues()
    values.quarantineProperties = [
      kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
      kLSQuarantineAgentNameKey as String: "Saurus",
    ]
    try target.setResourceValues(values)
  }
}

@MainActor final class PreviewTransfer {
  private var active: Process?
  func cancel() {
    if let child = active, child.isRunning { child.terminate() }
    active = nil
  }
  func start(
    source: PreviewSource, path: String, progress: @escaping (Int64, Int64) -> Void,
    completion: @escaping (Result<PreviewFile, Error>) -> Void
  ) {
    cancel()
    do {
      let process = try source.command(path: path)
      let output = Pipe()
      process.standardOutput = output
      let file = try PreviewFile(name: (path as NSString).lastPathComponent)
      try process.run()
      active = process
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        let result = Result<PreviewFile, Error> {
          do {
            try file.receive(output.fileHandleForReading) { count, size in
              DispatchQueue.main.async { [weak self] in
                if self?.active === process { progress(count, size) }
              }
            }
          } catch {
            if process.isRunning { process.terminate() }
            try? output.fileHandleForReading.close()
            process.waitUntilExit()
            throw error
          }
          process.waitUntilExit()
          guard process.terminationStatus == 0 else { throw PreviewFailure.incomplete }
          return file
        }
        DispatchQueue.main.async { [weak self] in
          guard let self, self.active === process else { return }
          self.active = nil
          completion(source.connected ? result : .failure(PreviewFailure.disconnected))
        }
      }
    } catch { completion(.failure(error)) }
  }
}
