import AppKit
import PhotosUI
import UniformTypeIdentifiers

// Capture the destination when the user opens the picker. Delayed Photos
// exports must never land in a newly selected session or on a different host.
@MainActor
final class Insertion: NSObject, PHPickerViewControllerDelegate {
  weak var workspace: Workspace?
  weak var host: Host?
  let session: String
  let block: String
  private let generation: UInt64
  private let local: Bool
  private let address: String
  private var directory: URL?
  var confirmUpload: (NSAlert) -> Bool = { $0.runModal() == .alertFirstButtonReturn }
  init(_ ws: Workspace, host h: Host, session sid: String, block bid: String) {
    workspace = ws
    host = h
    generation = h.connectionGeneration
    local = h === ws.local
    address = h.activeAddress
    session = sid
    block = bid
  }

  func paste(_ board: NSPasteboard, drop: Bool = false) -> Bool {
    if board.types?.contains(.fileURL) == true {
      guard !local else { return false }
      guard
        let urls = board.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
        !urls.isEmpty
      else { return false }
      // A clipboard producer can offer arbitrary file URLs. Always ask
      // before reading files from disk on its behalf.
      let pane = host?.dropPane(session: session, block: block)
      submit(urls, confirm: true, toShell: drop && pane?.acceptsShellDrop == true)
      return true
    }
    do {
      guard let image = try ClipboardImage.read(board) else { return false }
      let fm = FileManager.default
      let root =
        local
        ? try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
          .appendingPathComponent("Saurus/Clipboard", isDirectory: true)
        : fm.temporaryDirectory
      if local {
        try fm.createDirectory(
          at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      }
      // Reserve before leaving the main actor. Converting a TIFF can take
      // longer than the next paste, even without network latency.
      guard let input = reserveInput() else { return true }
      Task { [self] in
        do {
          let file = try await Task.detached(priority: .userInitiated) {
            try image.export(to: root)
          }.value
          directory = file.deletingLastPathComponent()
          guard input.active else { removeExports(); return }
          input.runInOrder { [self] step in
            submit([file], confirm: drop, input: step)
          }
        } catch {
          guard input.active else { return }
          input.runInOrder { [self] step in
            workspace?.show(error.localizedDescription)
            step.finish(deliver: false)
          }
        }
      }
    } catch { workspace?.show(error.localizedDescription) }
    return true
  }

  func choose(photos: Bool) {
    guard let window = workspace?.window, let host else { return }
    if photos {
      var config = PHPickerConfiguration()
      config.filter = .images
      config.selectionLimit = 128
      config.selection = .ordered
      let picker = PHPickerViewController(configuration: config)
      picker.delegate = self
      let panel = NSWindow(contentViewController: picker)
      panel.isReleasedWhenClosed = false
      panel.title = "Insert Photo — \(host.label)"
      panel.setContentSize(NSSize(width: min(800, window.frame.width), height: 520))
      window.beginSheet(panel) { [self] _ in workspace?.focus() }
    } else {
      let panel = NSOpenPanel()
      panel.allowsMultipleSelection = true
      panel.canChooseDirectories = false
      panel.title = "Insert File"
      panel.prompt = local ? "Insert" : "Upload to \(host.label)"
      panel.beginSheetModal(for: window) { [self] response in
        if response == .OK { submit(panel.urls) }
        workspace?.focus()
      }
    }
  }

  nonisolated func picker(
    _ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]
  ) {
    Task { @MainActor in
      if let panel = picker.view.window { panel.sheetParent?.endSheet(panel) }
      guard !results.isEmpty else { return }
      do {
        let base = try FileManager.default.url(
          for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        .appendingPathComponent("Saurus/Photos/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
          at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        directory = base
        var urls = [URL]()
        for (index, result) in results.enumerated() {
          let provider = result.itemProvider
          let identifier =
            provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
            ?? UTType.image.identifier
          let url: URL = try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, error in
              guard let url else {
                continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                return
              }
              let ext = UTType(identifier)?.preferredFilenameExtension ?? "img"
              let dest = base.appendingPathComponent("Photo-\(index+1).\(ext)")
              do {
                try FileManager.default.copyItem(at: url, to: dest)
                continuation.resume(returning: dest)
              } catch { continuation.resume(throwing: error) }
            }
          }
          urls.append(url)
        }
        submit(urls, confirm: true)
      } catch {
        removeExports()
        workspace?.show(error.localizedDescription)
      }
    }
  }
  func removeExports() {
    if let directory {
      try? FileManager.default.removeItem(at: directory)
      self.directory = nil
    }
  }
  private var destination: (host: Host, pane: Block)? {
    guard let h = host, h.connectionGeneration == generation, h.activeAddress == address,
      let pane = h.dropPane(session: session, block: block) else { return nil }
    return (h, pane)
  }

  private func reserveInput() -> PendingPaneInput? {
    guard let bridge = destination?.host.bridge else {
      removeExports()
      workspace?.show("The original pane is no longer connected.")
      return nil
    }
    let input = bridge.holdInput(block)
    input.onCancel = { [weak self] in self?.removeExports() }
    return input
  }

  func submit(
    _ urls: [URL], confirm: Bool = false, toShell: Bool = false, input: PendingPaneInput? = nil
  ) {
    if !toShell, input == nil {
      reserveInput()?.runInOrder { [self] step in
        submit(urls, confirm: confirm, input: step)
      }
      return
    }
    guard let ws = workspace, let (h, pane) = destination, let bridge = h.bridge,
      input?.active != false
    else {
      removeExports()
      workspace?.show("The original pane is no longer connected.")
      input?.finish(deliver: false)
      return
    }
    let paths = urls.map(\.path)
    let quoted = paths.compactMap(BrowserPath.quoted)
    guard !paths.isEmpty, paths.count <= 128, quoted.count == paths.count,
      urls.allSatisfy(\.isFileURL)
    else {
      removeExports()
      ws.show("Choose up to 128 files without control characters in their names.")
      input?.finish(deliver: false)
      return
    }
    guard !local else {
      // The local shell may see the path before its acknowledgment arrives.
      // Keep the file if the connection disappears in between.
      input?.onCancel = nil
      let id = UUID().uuidString
      h.routes[id] = { [self] response in
        guard input?.active == true else { return }
        if let error = response.object("error").text("message").nonempty {
          removeExports()
          workspace?.show(error)
          input?.finish(deliver: false)
        } else {
          input?.finish(deliver: destination != nil)
        }
      }
      bridge.send("block.event", [
        "session_id": session, "block_id": block,
        "event": ["type": "paste", "payload": ["text": quoted.joined(separator: " ") + " "]] as Object,
      ], id: id)
      return
    }
    guard HostEndpoint.valid(address) else {
      removeExports()
      ws.show("Use SSH, HTTPS or a local socket for file uploads.")
      input?.finish(deliver: false)
      return
    }
    if confirm {
      let alert = NSAlert()
      let count = urls.count == 1 ? "1 item" : "\(urls.count) items"
      alert.messageText = "Upload \(count) to \(h.label)?"
      let detail = toShell
        ? "Copy to \(pane.cwd) and insert the paths in this terminal. Folders include their contents. Existing names get a number."
        : "The files will be stored on the server and their paths inserted in this terminal."
      alert.informativeText = detail + "\n\n" + paths.prefix(5).joined(separator: "\n")
        + (paths.count > 5 ? "\n…" : "")
      alert.addButton(withTitle: "Upload")
      alert.addButton(withTitle: "Cancel")
      guard confirmUpload(alert) else {
        removeExports()
        input?.finish(deliver: false)
        return
      }
      guard !toShell || h.dropPane(session: session, block: block)?.cwd == pane.cwd else {
        ws.show("The original shell or folder changed.")
        return
      }
      submit(urls, toShell: toShell, input: input)
      return
    }
    if toShell {
      guard pane.acceptsShellDrop else {
        ws.show("Drop files at a shell prompt.")
        return
      }
      if let queue = h.uploads[block], queue.busy {
        guard queue.directory == pane.cwd else {
          ws.show("Wait for uploads to the previous folder to finish.")
          return
        }
        queue.enqueue(urls)
      } else {
        let queue = PaneUploads(ws, host: h, pane: pane)
        h.uploads[block] = queue
        ws.objectWillChange.send()
        queue.enqueue(urls)
      }
      return
    }
    guard let input else { return }
    let task = Process()
    let errors = Pipe()
    task.executableURL =
      ws.helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    task.arguments =
      [
        "-S", HostEndpoint.target(address), "insert", "-s", session,
        "-b", block, "--",
      ] + paths
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = errors
    do {
      task.environment = try SSHAgent(ws.prefs).environment(
        for: address, base: ProcessInfo.processInfo.environment)
      let label = h.label
      try task.run()
      input.onCancel = {
        if task.isRunning { task.terminate() }
      }
      ws.show("Uploading to \(label)…")
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        let diagnostic = String(
          decoding: errors.fileHandleForReading.readDataToEndOfFile().prefix(512), as: UTF8.self)
        task.waitUntilExit()
        DispatchQueue.main.async {
          self.removeExports()
          guard input.active else { return }
          let succeeded = task.terminationStatus == 0 && self.destination != nil
          self.workspace?.show(
            succeeded
              ? "Inserted \(paths.count == 1 ? "1 file" : "\(paths.count) files") on \(label)"
              : diagnostic.nonempty ?? "Upload failed")
          input.finish(deliver: succeeded)
        }
      }
    } catch {
      removeExports()
      ws.show(error.localizedDescription)
      input.finish(deliver: false)
    }
  }
}

extension Workspace {
  func chooseFiles(_ key: String, photos: Bool) {
    guard !key.isEmpty, let sid = host.session?.id else { return }
    Insertion(self, host: host, session: sid, block: key).choose(photos: photos)
  }
}
