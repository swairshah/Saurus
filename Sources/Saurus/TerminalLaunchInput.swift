import AppKit

// The old view can remain first responder for several network round trips.
// Hold keystrokes for a new or previously hidden pane until its own view mounts.
@MainActor final class TerminalLaunchInput {
  enum Input {
    case native(NSEvent)
    case named(ScriptedKey)
    case paste(change: Int, plain: Bool)
  }

  var pane: String?
  private var held = Set<UInt16>()
  private(set) var events = [Input]()
  private(set) var overflow = false
  // A cancelled launch drops its continuations together with its input.
  var afterDelivery = [() -> Void]()

  private func append(_ event: Input) {
    guard !overflow else { return }
    guard events.count < 512 else {
      // Never execute a truncated command.
      events.removeAll()
      overflow = true
      return
    }
    events.append(event)
  }

  func send(_ key: ScriptedKey) { append(.named(key)) }

  func paste(plain: Bool = false) {
    append(.paste(change: NSPasteboard.general.changeCount, plain: plain))
  }

  func press(_ event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if modifiers.contains(.command) {
      guard event.charactersIgnoringModifiers?.lowercased() == "v",
        modifiers == .command || modifiers == [.command, .option, .shift] else { return false }
      if !event.isARepeat { paste(plain: modifiers != .command) }
      return true
    }
    if event.isARepeat && !held.contains(event.keyCode) { return true }
    held.insert(event.keyCode)
    append(.native(event))
    return true
  }

  func release(_ event: NSEvent) -> Bool {
    guard held.remove(event.keyCode) != nil else { return false }
    append(.native(event))
    return true
  }

  func confirm(_ result: Object) {
    let window = result.rows("initial_windows").first ?? result
    pane = result.text("block_id").nonempty ?? (window["block_ids"] as? [String])?.first?.nonempty
  }
}

extension Host {
  // A shortcut can arrive after the first layout but before the foreground
  // process reports its working directory. Resolve the same source in the
  // helper without delaying input to the existing pane.
  func inheritingPendingDirectory(_ method: String, _ args: Object) -> Object {
    guard ["session.new_window", "session.new_split", "session.new_layer"].contains(method),
      args.object("layout").object("block").object("options").text("cwd").isEmpty
    else { return args }
    let source: Block?
    if let id = args.text("anchor_id").nonempty ?? args.text("block_id").nonempty {
      source = tabContaining(id)?.blocks.first { $0.id == id }
    } else {
      source = sessions.first { $0.id == args.text("session_id") }?.tab?.focused
    }
    guard let source, source.metadataPending else { return args }
    var request = args
    request["inherit_cwd_from"] = source.id
    return request
  }

  func openTerminal(_ method: String, _ args: Object, completion: (() -> Void)? = nil) {
    guard let bridge else { return }
    let args = inheritingPendingDirectory(method, args)
    // A control request can split a background tab without moving this
    // window. Its new pane must never receive foreground keystrokes.
    if let anchor = args.text("anchor_id").nonempty ?? args.text("block_id").nonempty,
      tab?.blocks.contains(where: { $0.id == anchor }) != true
    {
      call(method, args)
      return
    }
    cancelSelectionRequest()
    let launch = holdTerminalInput()
    let token = UUID().uuidString
    routes[token] = { [weak self, weak launch] message in
      guard let self else { return }
      if let error = message.object("error").text("message").nonempty {
        if terminalLaunch === launch { terminalLaunch = nil }
        workspace?.show(error)
        return
      }
      defer { completion?() }
      guard let launch, terminalLaunch === launch else { return }
      let result = message.object("payload")
      launch.confirm(result)
      if method == "session.create" || method == "session.new_window" {
        followCreatedTab(result, session: args.text("session_id"))
      }
      workspace?.refresh()
    }
    bridge.send(method, args, id: token)
  }

  @discardableResult
  func holdTerminalInput(for pane: String? = nil, using input: TerminalLaunchInput? = nil) -> TerminalLaunchInput {
    // A scripted selection can also request the same hold for its resize.
    if input == nil, let pane, let pending = terminalLaunch, pending.pane == pane { return pending }
    let launch = input ?? TerminalLaunchInput()
    launch.pane = pane
    terminalLaunch = launch
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak launch] in
      guard let self, let launch, terminalLaunch === launch else { return }
      cancelSelectionRequest()
      if !launch.events.isEmpty || launch.overflow || !launch.afterDelivery.isEmpty {
        workspace?.show("The terminal took too long to open. Pending input was discarded.")
      }
    }
    return launch
  }

  func deliverLaunchInput() {
    guard let launch = terminalLaunch, let id = launch.pane, let workspace,
      workspace.host === self, workspace.block?.id == id, !closingBlocks.contains(id),
      watching.contains(id), let surface = surfaces[id], surface.ready,
      let view = surface.state.attachedPlatformView as? AccessibleTerminal,
      view.window === workspace.window else { return }
    terminalLaunch = nil
    if launch.overflow {
      workspace.show("Too much input while opening the terminal. Pending input was discarded.")
      return
    }
    var usedGhostty = false
    for event in launch.events {
      switch event {
      case .native(let key):
        usedGhostty = true
        if key.type == .keyUp { view.keyUp(with: key) } else { view.keyDown(with: key) }
      case .named(let key):
        guard sendScriptedKey(key, to: id, afterNativeInput: usedGhostty ? surface : nil) else {
          workspace.show("The terminal could not accept the remaining input.")
          return
        }
      case .paste(let change, let plain):
        guard NSPasteboard.general.changeCount == change else {
          workspace.show("The clipboard changed while opening the terminal. Paste cancelled.")
          return
        }
        usedGhostty = true
        if plain { view.pasteAsPlainText(nil) } else { view.paste(nil) }
      }
    }
    for resume in launch.afterDelivery { resume() }
  }
}
