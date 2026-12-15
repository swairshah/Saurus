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
  private let address: String
  private var directory: URL?
  init(_ ws: Workspace, host h: Host, session sid: String, block bid: String) {
    workspace = ws
    host = h
    generation = h.connectionGeneration
    address = h.address
    session = sid
    block = bid
  }

  func paste(_ board: NSPasteboard, drop: Bool = false) -> Bool {
    if board.types?.contains(.fileURL) == true {
      guard !address.isEmpty else { return false }
      guard
        let urls = board.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
        !urls.isEmpty
      else { return false }
      // A clipboard producer can offer arbitrary file URLs. Always ask
      // before reading files from disk on its behalf.
      submit(urls, confirm: true)
      return true
    }
    do {
      guard let image = try ClipboardImage.read(board) else { return false }
      let fm = FileManager.default
      let root =
        address.isEmpty
        ? try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
          .appendingPathComponent("Saurus/Clipboard", isDirectory: true)
        : fm.temporaryDirectory
      if address.isEmpty {
        try fm.createDirectory(
          at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      }
      Task { [self] in
        do {
          let file = try await Task.detached(priority: .userInitiated) {
            try image.export(to: root)
          }.value
          directory = file.deletingLastPathComponent()
          submit([file], confirm: drop)
        } catch { workspace?.show(error.localizedDescription) }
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
      panel.prompt = host.address.isEmpty ? "Insert" : "Upload to \(host.label)"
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
  func submit(_ urls: [URL], confirm: Bool = false) {
    guard let ws = workspace, let h = host, h.connected,
      h.connectionGeneration == generation, h.address == address,
      h.sessions.contains(where: {
        $0.id == session
          && $0.tabs.contains(where: {
            $0.layers.contains(where: { $0.blocks.contains(where: { $0.id == block }) })
          })
      })
    else {
      removeExports()
      workspace?.show("The original pane is no longer connected.")
      return
    }
    let paths = urls.map(\.path)
    let quoted = paths.compactMap(BrowserPath.quoted)
    guard !paths.isEmpty, paths.count <= 128, quoted.count == paths.count,
      urls.allSatisfy(\.isFileURL)
    else {
      removeExports()
      ws.show("Choose up to 128 files without control characters in their names.")
      return
    }
    guard !h.address.isEmpty else {
      h.terminal("write", ["data": quoted.joined(separator: " ")], block: block)
      ws.focus()
      return
    }
    guard
      !address.contains("://")
        || ["ssh://", "https://", "unix://"].contains(where: address.hasPrefix)
    else {
      removeExports()
      ws.show("Use SSH, HTTPS or a local socket for file uploads.")
      return
    }
    if confirm {
      let alert = NSAlert()
      alert.messageText =
        "Upload \(urls.count == 1 ? "1 file" : "\(urls.count) files") to \(h.label)?"
      alert.informativeText =
        "The files will be stored on the server and their paths inserted in this terminal.\n\n"
        + paths.prefix(5).joined(separator: "\n") + (paths.count > 5 ? "\n…" : "")
      alert.addButton(withTitle: "Upload")
      alert.addButton(withTitle: "Cancel")
      if alert.runModal() == .alertFirstButtonReturn { submit(urls) } else { removeExports() }
      return
    }
    let task = Process()
    let errors = Pipe()
    task.executableURL =
      ws.helperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
    task.arguments =
      [
        "-S", address.contains("://") ? address : "ssh://" + address, "insert", "-s", session,
        "-b", block, "--",
      ] + paths
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = errors
    do {
      task.environment = try SSHAgent(ws.prefs).environment(
        for: h.address, base: ProcessInfo.processInfo.environment)
      let label = h.label
      try task.run()
      ws.show("Uploading to \(label)…")
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        let diagnostic = String(
          decoding: errors.fileHandleForReading.readDataToEndOfFile().prefix(512), as: UTF8.self)
        task.waitUntilExit()
        DispatchQueue.main.async {
          self.removeExports()
          self.workspace?.show(
            task.terminationStatus == 0
              ? "Inserted \(paths.count == 1 ? "1 file" : "\(paths.count) files") on \(label)"
              : diagnostic.nonempty ?? "Upload failed")
        }
      }
    } catch {
      removeExports()
      ws.show(error.localizedDescription)
    }
  }
}

extension Workspace {
  func chooseFiles(_ key: String, photos: Bool) {
    guard !key.isEmpty, let sid = host.session?.id else { return }
    Insertion(self, host: host, session: sid, block: key).choose(photos: photos)
  }
}
