import AppKit
import SwiftUI

extension Host {
  func dropPane(session: String, block: String) -> Block? {
    guard connected, !closingBlocks.contains(block),
      let group = sessions.first(where: { $0.id == session })
    else { return nil }
    return group.tabs.lazy.flatMap(\.blocks).first { $0.id == block && !$0.exited }
  }

  // Use the terminal's own paste mode. Acknowledgment gates subsequent
  // typing, including Return, on the server accepting the entire paste.
  func pasteQuotedPaths(
    _ paths: [String], session: String, block: String, completion: @escaping (String?) -> Void
  ) {
    guard !paths.isEmpty, let bridge, dropPane(session: session, block: block) != nil else {
      completion("The original pane is no longer connected.")
      return
    }
    let token = UUID().uuidString
    routes[token] = { response in
      completion(response.object("error").text("message").nonempty)
    }
    let event: Object = ["type": "paste", "payload": ["text": paths.joined(separator: " ") + " "]]
    bridge.send("block.event", [
      "session_id": session, "block_id": block, "event": event,
    ], id: token)
  }
}

extension Block {
  var acceptsShellDrop: Bool {
    cwd.hasPrefix("/") && [
      "sh", "bash", "zsh", "dash", "ash", "ksh", "mksh", "oksh", "pdksh", "yash", "fish", "nu",
    ].contains(program.lowercased())
  }
}

// One queue per terminal keeps the user's drop order, even if they switch
// sessions during the transfer. A canceled item never contributes a path.
@MainActor
final class PaneUploads: ObservableObject {
  struct Item: Identifiable {
    enum State: Equatable {
      case waiting, sending, canceled, saved(String), failed(String)
    }
    let id = UUID()
    let url: URL
    var state = State.waiting
    var sent: Int64 = 0
    var size: Int64 = 0
    var pending: Bool { state == .waiting || state == .sending }
    var title: String {
      if case .saved(let path) = state { return (path as NSString).lastPathComponent }
      return url.lastPathComponent
    }
    var status: String {
      switch state {
      case .waiting: return "Waiting"
      case .sending:
        guard size > 0 else { return "Preparing…" }
        if sent >= size { return "Finishing…" }
        return "\(ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)) of "
          + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
      case .canceled: return "Canceled"
      case .saved: return "Uploaded"
      case .failed(let message): return message
      }
    }
  }
  struct Progress: Decodable {
    let bytes, size: Int64
    let path: String?
  }

  @Published private(set) var items = [Item]()
  private weak var ws: Workspace?
  private weak var host: Host?
  private let generation: UInt64
  let session, block, directory, address: String
  private var process: Process?
  private var batch: (range: Range<Int>, input: PendingPaneInput)?
  @Published private var finished = false
  var busy: Bool { !finished }
  var failed: Bool { items.contains { if case .failed = $0.state { return true }; return false } }
  init(_ ws: Workspace, host: Host, pane: Block) {
    self.ws = ws
    self.host = host
    session = pane.session
    block = pane.id
    address = host.activeAddress
    directory = pane.cwd
    generation = host.connectionGeneration
  }

  private var pane: Block? {
    guard let host, host.connectionGeneration == generation, host.activeAddress == address
    else { return nil }
    return host.dropPane(session: session, block: block)
  }
  var attached: Bool { pane != nil }

  func enqueue(_ urls: [URL]) {
    guard !urls.isEmpty, attached, !finished, let bridge = host?.bridge else { return }
    guard items.count + urls.count <= 128 else {
      ws?.show("Wait for uploads to finish before adding more files.")
      return
    }
    // Share progress across drops without merging their pastes. Text typed
    // between two drops must land between the two sets of paths.
    let start = items.count
    items.append(contentsOf: urls.map { Item(url: $0) })
    let range = start..<items.count
    let input = bridge.holdInput(block)
    input.onCancel = { [weak self] in self?.stop() }
    input.runInOrder { [weak self] step in
      guard let self, !self.finished else { step.finish(deliver: false); return }
      self.batch = (range, step)
      self.startNext()
    }
  }

  func cancel(_ id: UUID) {
    guard let i = items.firstIndex(where: { $0.id == id }), items[i].pending else { return }
    let running = items[i].state == .sending
    items[i].state = .canceled
    if running, let process, process.isRunning { process.terminate() }
  }

  func stop() {
    guard !finished else { return }
    finished = true
    for item in items where item.pending { cancel(item.id) }
    batch?.input.finish(deliver: false)
    batch = nil
  }

  func dismiss() {
    guard finished, let host, host.uploads[block] === self else { return }
    host.uploads[block] = nil
    ws?.objectWillChange.send()
  }

  private func startNext() {
    guard !finished, let batch, let pane, let ws, let host else { stop(); return }
    guard pane.acceptsShellDrop, pane.cwd == directory else {
      stop()
      ws.show("The shell or folder changed. No paths were inserted.")
      return
    }
    guard let i = batch.range.first(where: { items[$0].state == .waiting }) else {
      let paths = items[batch.range].compactMap { item -> String? in
        if case .saved(let path) = item.state { return BrowserPath.quoted(path) }
        return nil
      }
      if paths.isEmpty {
        finishBatch(complete: false)
      } else {
        host.pasteQuotedPaths(paths, session: session, block: block) { [weak self] error in
          self?.finishBatch(complete: paths.count == batch.range.count, error: error)
        }
      }
      return
    }
    let job = Process()
    let output = Pipe()
    let errors = Pipe()
    job.executableURL = ws.helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    job.arguments = ["-S", HostEndpoint.target(address), "drop-file", "-s", session, "-b", block,
      "--cwd", directory, "--", items[i].url.path]
    job.standardInput = FileHandle.nullDevice
    job.standardOutput = output
    job.standardError = errors
    do {
      job.environment = try SSHAgent(ws.prefs).environment(for: address, base: ProcessInfo.processInfo.environment)
      try job.run()
    } catch {
      items[i].state = .failed(error.localizedDescription)
      startNext()
      return
    }
    process = job
    items[i].state = .sending
    let diagnostic = Task.detached {
      String(decoding: errors.fileHandleForReading.readDataToEndOfFile().prefix(512), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    Task.detached(priority: .userInitiated) { [weak self] in
      var path: String?
      do {
        for try await line in output.fileHandleForReading.bytes.lines {
          let progress = try JSONDecoder().decode(Progress.self, from: Data(line.utf8))
          if let name = progress.path, progress.bytes == progress.size { path = name }
          await self?.update(i, progress)
        }
      } catch {
        if job.isRunning { job.terminate() }
      }
      job.waitUntilExit()
      let message = await diagnostic.value
      await self?.complete(i, path: job.terminationStatus == 0 ? path : nil, error: message)
    }
  }

  private func finishBatch(complete: Bool, error: String? = nil) {
    guard let batch, !finished else { return }
    self.batch = nil
    if let error { ws?.show(error) }
    else if failed { ws?.show("Some files couldn’t be uploaded. Check Uploads in the pane header.") }
    let deliver = complete && error == nil && pane?.cwd == directory
    if batch.range.upperBound == items.count || !deliver {
      stop()
      if !failed {
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.dismiss() }
      }
    }
    batch.input.finish(deliver: deliver)
  }

  private func update(_ i: Int, _ progress: Progress) {
    guard items[i].state == .sending else { return }
    items[i].sent = progress.bytes
    items[i].size = progress.size
  }

  private func complete(_ i: Int, path: String?, error: String) {
    process = nil
    guard !finished else { return }
    if items[i].state == .sending {
      if let path, (path as NSString).deletingLastPathComponent == directory,
        BrowserPath.quoted(path) != nil
      {
        items[i].state = .saved(path)
      } else {
        items[i].state = .failed(error.nonempty ?? "Upload failed")
      }
    }
    startNext()
  }
}

struct UploadsButton: View {
  @ObservedObject var uploads: PaneUploads
  @State private var showing = false
  var body: some View {
    IconButton(uploads.failed ? "exclamationmark.circle" :
      uploads.busy ? "arrow.up.circle" : "checkmark.circle", "Uploads") {
        showing.toggle()
      }
      .foregroundStyle(uploads.failed ? Color.orange : Color.accentColor)
      .popover(isPresented: $showing, arrowEdge: .bottom) {
        UploadsPanel(uploads: uploads)
      }
  }
}

struct UploadsPanel: View {
  @ObservedObject var uploads: PaneUploads
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Uploads").font(.headline)
        Spacer()
        if !uploads.busy { Button("Clear") { uploads.dismiss() }.buttonStyle(.link) }
      }
      Text(uploads.directory).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(.secondary).font(.callout).help(uploads.directory)
      Divider()
      ScrollView {
        LazyVStack(spacing: 13) {
          ForEach(uploads.items) { item in
            HStack(spacing: 9) {
              Image(systemName: item.url.hasDirectoryPath ? "folder.fill" : "doc.fill")
                .font(.title2).foregroundStyle(.secondary).frame(width: 24)
              VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1).truncationMode(.middle).help(item.title)
                if item.state == .sending && item.size > 0 {
                  ProgressView(value: Double(item.sent), total: Double(item.size))
                    .progressViewStyle(.linear).controlSize(.small)
                }
                Text(item.status).font(.caption).foregroundStyle(.secondary)
                  .lineLimit(2).help(item.status)
              }
              Spacer(minLength: 0)
              if item.pending {
                IconButton("xmark.circle", "Cancel \(item.title)") { uploads.cancel(item.id) }
              } else if case .saved = item.state {
                Image(systemName: "checkmark").foregroundStyle(.secondary)
              } else if case .failed = item.state {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
              }
            }
          }
        }
      }.frame(height: min(296, CGFloat(uploads.items.count) * 49 + 4))
    }.padding(15).frame(width: 340)
  }
}
