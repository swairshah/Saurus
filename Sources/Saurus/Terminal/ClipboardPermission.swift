import AppKit
import GhosttyTerminal

enum ClipboardReadAccess: String, CaseIterable {
  case ask, allow, deny

  // Only the local Settings UI can grant access. Do not advertise this as a
  // client.setting action to a connected server or its plugins.
  static let preference = Preference(
    "terminal.permissions.clipboard_read", "Clipboard read access", "ask", allCases.map(\.rawValue))

  enum Decision { case prompt, allow, deny }
  func decide(_ kind: TerminalClipboardRequestKind, focused: Bool) -> Decision {
    guard focused else { return .deny }
    guard case .osc52Read = kind else { return .prompt }
    switch self {
    case .ask: return .prompt
    case .allow: return .allow
    case .deny: return .deny
    }
  }
}

extension Workspace {
  var clipboardAccess: ClipboardReadAccess {
    ClipboardReadAccess(rawValue: option(ClipboardReadAccess.preference.id)) ?? .ask
  }
}

extension Surface {
  private func focusedWindow(_ ws: Workspace) -> NSWindow? {
    guard output.enabled, ws.host.connected, ws.surface === state, ws.palette == nil, !ws.search,
      let view = state.attachedPlatformView, !view.isHiddenOrHasHiddenAncestor,
      let window = view.window, window.isKeyWindow, window.firstResponder === view,
      window.attachedSheet == nil, window.isVisible, !window.isMiniaturized, NSApp.isActive
    else { return nil }
    return window
  }

  func configureClipboard(_ ws: Workspace) {
    state.onClipboardConfirmationRequest = { [weak self, weak ws] request in
      guard let self, let ws else {
        request.respond(allow: false)
        return
      }
      let host = ws.host
      let generation = host.connectionGeneration
      let window = self.focusedWindow(ws)
      switch ws.clipboardAccess.decide(request.kind, focused: window != nil) {
      case .allow: request.respond(allow: true)
      case .deny: request.respond(allow: false)
      case .prompt:
        guard let window else {
          request.respond(allow: false)
          return
        }
        let alert = NSAlert()
        let whereRunning = host === ws.local ? "this Mac" : host.label
        switch request.kind {
        case .osc52Read:
          alert.messageText = "Allow this program to read your clipboard?"
          alert.informativeText =
            "This will send your clipboard contents to the focused terminal on \(whereRunning)."
        case .paste:
          alert.messageText = "Paste into the terminal on \(whereRunning)?"
          alert.informativeText = String(request.contents.prefix(600))
        case .osc52Write:
          alert.messageText = "Replace your clipboard with text from \(whereRunning)?"
          alert.informativeText = String(request.contents.prefix(600))
        @unknown default:
          request.respond(allow: false)
          return
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Allow Once")
        alert.beginSheetModal(for: window) { [weak self, weak ws, weak window] response in
          // Let AppKit restore the key window, then revalidate the original
          // requesting surface. A reconnect or tab change invalidates the grant.
          DispatchQueue.main.async {
            guard response == .alertSecondButtonReturn, let self, let ws, let window,
              ws.host === host, host.connectionGeneration == generation,
              self.focusedWindow(ws) === window,
              ws.clipboardAccess.decide(request.kind, focused: true) != .deny
            else {
              request.respond(allow: false)
              return
            }
            request.respond(allow: true)
          }
        }
      }
    }
  }
}
