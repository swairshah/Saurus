import AppKit

@MainActor extension AppDelegate {
  func installFolderServices() {
    NSApp.servicesProvider = self
    // AppKit installs its document handlers at the end of launch. Load
    // the script suite first so it cannot later take over open events.
    DispatchQueue.main.async { [weak self] in
      _ = NSScriptSuiteRegistry.shared()
      self?.installDocumentHandler()
    }
  }

  private func installDocumentHandler() {
    // Cocoa's document handler waits for an NSDocument, which a terminal
    // never creates. Accept a Finder drop and reply before opening any PTY.
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: #selector(openDocuments(_:reply:)),
      forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
  }

  @objc private func openDocuments(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    let direct = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
    let items: [NSAppleEventDescriptor]
    if let direct, direct.numberOfItems > 0 {
      items = (1...direct.numberOfItems).compactMap { direct.atIndex($0) }
    } else {
      items = [direct].compactMap { $0 }
    }
    do {
      let urls = try items.map { item -> URL in
        guard let url = item.coerce(toDescriptorType: typeFileURL)?.fileURLValue else {
          throw AutomationError("Expected a local file or folder.")
        }
        return url
      }
      try openInSaurus(urls, newSessions: false)
    } catch {
      reply.setParam(NSAppleEventDescriptor(int32: -1700), forKeyword: AEKeyword(keyErrorNumber))
      reply.setParam(NSAppleEventDescriptor(string: error.localizedDescription), forKeyword: AEKeyword(keyErrorString))
    }
  }

  // Let SwiftUI create a workspace on cold launch before processing URLs.
  // Handling them in the app delegate suppresses that first window.
  func openURLs(_ urls: [URL]) {
    if urls.count == 1, let url = urls.first, !url.isFileURL {
      guard let link = SessionLink(url) else {
        AppPresence.shared.updateNotice("Couldn’t open this session link.")
        return
      }
      AppPresence.shared.openSessionLink(link)
      return
    }
    do {
      try openInSaurus(urls, newSessions: false)
    } catch {
      AppPresence.shared.updateNotice(error.localizedDescription)
    }
  }

  @objc func newTabAtFolder(
    _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    handleFolders(pasteboard, newSessions: false, error: error)
  }

  @objc func newSessionAtFolder(
    _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    handleFolders(pasteboard, newSessions: true, error: error)
  }

  private func handleFolders(
    _ pasteboard: NSPasteboard, newSessions: Bool, error reply: AutoreleasingUnsafeMutablePointer<NSString?>
  ) {
    let urls = pasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    do { try openInSaurus(urls, newSessions: newSessions) }
    catch { reply.pointee = error.localizedDescription as NSString }
  }

  private func openInSaurus(_ urls: [URL], newSessions: Bool) throws {
    let folders = try Self.containingFolders(urls)
    Task { @MainActor in
      do {
        let app = try await MacAutomation.ready()
        try await app.openFolders(folders, newSessions: newSessions)
        if app.ws.window != nil { AppPresence.shared.reveal() }
      } catch {
        AppPresence.shared.updateNotice(error.localizedDescription)
      }
    }
  }

  static func containingFolders(_ urls: [URL]) throws -> [URL] {
    guard !urls.isEmpty else { throw AutomationError("Select a folder to open.") }
    var seen = Set<String>()
    return try urls.compactMap { url in
      var folder: ObjCBool = false
      guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) else {
        throw AutomationError("Select a file or folder on this Mac.")
      }
      let directory = (folder.boolValue ? url : url.deletingLastPathComponent()).standardizedFileURL
      return seen.insert(directory.path).inserted ? directory : nil
    }
  }
}
