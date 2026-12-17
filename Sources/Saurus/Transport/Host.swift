import Combine
import Foundation
import GhosttyTerminal
import SwiftUI

@MainActor
final class Host: Identifiable {
  let id: String
  var label, address: String
  var record = Object()
  var homeToken = ""
  var rexToken = ""
  var approvalToken: String { homeToken.nonempty ?? rexToken }
  var endpoints: [String] { record["endpoints"] as? [String] ?? [address] }
  var icon: String {
    let name = record.text("icon")
    return !name.isEmpty && NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
      ? name : "desktopcomputer"
  }
  func nextEndpoint() {
    let values = endpoints
    guard !values.isEmpty else { return }
    address = values[((values.firstIndex(of: address) ?? -1) + 1) % values.count]
  }
  var sessions = [Session]()
  var desktopSnapshots = DesktopSnapshots()
  var pendingTabOrders: [String: PendingTabOrder] = [:]
  var sessionsEndpoint: String?
  var active = ""
  var config = Object() {
    didSet {
      if config.text("key_revision").isEmpty
        || config.text("key_revision") != oldValue.text("key_revision")
      {
        cachedShortcuts = nil
      }
    }
  }
  private var cachedShortcuts: (
    overrides: [String: String], edits: [ShortcutEdit], bindings: ShortcutBindings
  )?
  func keyboard(overrides: [String: String], edits: [ShortcutEdit] = []) -> ShortcutBindings {
    if let cache = cachedShortcuts, cache.overrides == overrides, cache.edits == edits {
      return cache.bindings
    }
    let value = ShortcutBindings(config: config, overrides: overrides, edits: edits)
    cachedShortcuts = (overrides, edits, value)
    return value
  }
  var configError = ""
  var statusMethod = "server.status"
  var serverBuild: ServerBuild?
  var status = "Connecting…"
  var connected = false
  var connectionGeneration: UInt64 = 0
  // A transport generation changes on every attempt. The undo stack belongs
  // to a logical client and survives a confirmed resume of that same client.
  private(set) var undoScope = UUID()
  private(set) var controlID = ""
  private var recoveryEndpoint = ""
  private var resolvedEndpoint: String?
  // New transfers and forwards belong to the server owning this session.
  // Keep the saved address unmodified for editing and future discovery.
  var activeAddress: String {
    address == recoveryEndpoint ? resolvedEndpoint ?? address : address
  }
  private var recoveryToken = ""
  private var recoveryDeadline: ContinuousClock.Instant?

  func tokenForConnection(now: ContinuousClock.Instant = .now) -> String {
    guard address == recoveryEndpoint, let deadline = recoveryDeadline,
      now < deadline else { return "" }
    return recoveryToken
  }

  func retryDelay(attempt: Int, local: Bool, now: ContinuousClock.Instant = .now) -> Double? {
    let count = endpoints.count
    let delay = attempt < count ? 0.12 : Double(min(10, attempt))
    if local || attempt <= max(4, count - 1) { return delay }
    // Give a previously connected host the rest of its recovery window.
    // Don't keep dialing a new host indefinitely or retry an expired token.
    guard let deadline = recoveryDeadline, now.advanced(by: .seconds(delay)) < deadline else {
      return nil
    }
    return delay
  }

  func rememberConnection(_ message: Object) {
    let id = message.text("client_id")
    if id.isEmpty || id != controlID || message["resumed"] as? Bool != true {
      undoScope = UUID()
    }
    controlID = id
    recoveryEndpoint = address
    let resolved = HostEndpoint.resolved(address, port: message.text("endpoint_port"))
    resolvedEndpoint = resolved == address ? nil : resolved
    recoveryToken = message.text("token")
    recoveryDeadline = nil
  }

  func endConnection(unexpected: Bool, now: ContinuousClock.Instant = .now) {
    let failedResume = recoveryDeadline != nil && resolvedEndpoint != nil && address == recoveryEndpoint
    if unexpected && !recoveryToken.isEmpty && !failedResume {
      // Repeated failures cannot extend the original server deadline.
      if recoveryDeadline == nil { recoveryDeadline = now.advanced(by: .seconds(60)) }
    } else {
      controlID = ""
      recoveryToken = ""
      recoveryEndpoint = ""
      resolvedEndpoint = nil
      recoveryDeadline = nil
      undoScope = UUID()
    }
  }

  var bridge: Bridge?
  var legacyProbe: Task<Void, Never>?
  var legacyIcons = [String: String]()
  var replies = [String: (Object) -> Void]()
  var routes = [String: (Object) -> Void]()
  var pendingHostActions = [String: (action: String, session: String?, block: String?)]()
  var watching = Set<String>()
  var watchedGuides = [String: String]()
  var openingGuide = false
  var unseenOutput = Set<String>()
  var sizesOnWatch = false
  var supportsSelectionRanges = false
  var supportsActionReplies = false
  var supportsTerminalNotifications = false
  weak var workspace: Workspace?
  var pendingTabFocus: (token: String, tab: String)?
  var usesPublicBridge = false
  var serverReplies = false
  var supportsTabPreparation = false
  var selectionGeneration: UInt64 = 0
  var pendingSelection: (session: String, tab: String?)?
  var terminalLaunch: TerminalLaunchInput?
  var pendingSplitRatios = [String: Double]()
  let dividerMoves = DividerMoves()
  var pendingLayerBounds = [String: LayerMove]()
  struct TabAddress: Hashable {
    let session, window: String
  }
  struct PanePlacement: Equatable {
    let tab: TabAddress
    let layer: String
  }
  var visibleTabAddress: TabAddress?
  var parkedTabs = [TabAddress]()
  // Keep a split together. Limit the number of native parsers and their
  // scrollback regardless of how many windows the server advertises.
  static let parkedPaneLimit = 48
  private var deferredRelease: DispatchWorkItem?
  private var splitMountDeadline: DispatchWorkItem?
  var placement = [String: PanePlacement]()
  var fontOverrides = [String: Double]()
  var closingBlocks = Set<String>()
  var uploads = [String: PaneUploads]()
  // Keep one completed screen per host as bytes. Rendering a hidden pane
  // would wake its terminal parser even if the user never returns to it.
  struct CompletionPreview {
    static let limit = 256 * 1024
    let session, block, token: String
    let data: Data
  }
  private(set) var completionPreview: CompletionPreview?
  var surfaces = [String: Surface]() {
    didSet {
      for (id, prior) in oldValue where surfaces[id] !== prior {
        discardPreview(block: id)
        prior.awaiting?.cancel()
        prior.output.enabled = false
      }
    }
  }
  func rememberPreview(_ message: Object) {
    let id = message.text("block_id"), sid = message.text("session_id")
    let encoded = message.text("data")
    let limit = CompletionPreview.limit
    guard connected, !usesPublicBridge, !watching.contains(id), session?.id != sid,
      surfaces[id]?.ready == true, placement[id]?.tab.session == sid,
      !closingBlocks.contains(id), let token = message.text("token").nonempty,
      encoded.utf8.count <= ((limit + 2) / 3) * 4, let bytes = Data(base64Encoded: encoded),
      !bytes.isEmpty, bytes.count <= limit
    else { return }
    completionPreview = CompletionPreview(session: sid, block: id, token: token, data: bytes)
  }
  func discardPreview(block: String) {
    if completionPreview?.block == block { completionPreview = nil }
  }
  func expirePreview(token: String) {
    if completionPreview?.token == token { completionPreview = nil }
  }

  // A watch reactivates the entire selected session. Only acknowledge a
  // screen we actually applied. The server replays the others as usual.
  private func applyPreview(for sid: String) -> String? {
    guard let preview = completionPreview, preview.session == sid else { return nil }
    completionPreview = nil
    let id = preview.block
    guard watching.contains(id), !closingBlocks.contains(id), placement[id]?.tab.session == sid,
      let surface = surfaces[id], surface.ready else { return nil }
    surface.receive(preview.data, replay: true, serverReplies: true)
    return preview.token
  }
  func hasPane(_ id: String) -> Bool {
    !id.isEmpty && !closingBlocks.contains(id)
      && sessions.contains { session in
        session.tabs.contains { $0.blocks.contains { $0.id == id } }
      }
  }
  func markClosing(_ ids: Set<String>, pending: Bool) {
    if pending { closingBlocks.formUnion(ids) } else { closingBlocks.subtract(ids) }
    if pending {
      for id in ids {
        bridge?.cancelInput(id)
        uploads.removeValue(forKey: id)?.stop()
      }
    }
    for id in ids { surfaces[id]?.output.enabled = !pending && watching.contains(id) }
  }
  var session: Session? {
    sessions.first { $0.id == active } ?? sessions.first { $0.label != "Quick Terminal" }
  }
  var tab: Tab? { session?.tab }
  var block: Block? { tab?.focused }
  init(_ id: String, _ label: String, _ address: String) {
    self.id = id
    self.label = label
    self.address = address
  }
  func call(_ method: String, _ args: Object = [:], reply: ((Object) -> Void)? = nil) {
    guard let bridge else { return }
    if method == "session.focus_block" && !hasPane(args.text("block_id")) { return }
    let id = UUID().uuidString
    if let reply { replies[id] = reply }
    bridge.send(method, args, id: id)
  }
  func terminal(
    _ name: String, _ args: Object = [:], block: String? = nil, reply: ((Object) -> Void)? = nil
  ) {
    guard let key = block ?? self.block?.id, !closingBlocks.contains(key) else { return }
    call("block.method", ["block_id": key, "method": name, "args": args], reply: reply)
  }
  // Only retain views that were actually mounted on this host. A new
  // pane, or one moved between layers, must measure its own grid first.
  private func includeParkedPanes(
    beside visible: TabAddress?, in next: inout [String: PanePlacement]
  ) {
    guard let visible else {
      parkedTabs.removeAll()
      return
    }
    if let prior = visibleTabAddress, prior != visible {
      parkedTabs.insert(prior, at: 0)
    }
    guard !parkedTabs.isEmpty else { return }
    var live = [TabAddress: Tab]()
    for session in sessions {
      for tab in session.tabs { live[TabAddress(session: session.id, window: tab.id)] = tab }
    }
    var remaining = Self.parkedPaneLimit
    parkedTabs = parkedTabs.filter { address in
      guard address != visible, remaining > 0, let tab = live[address] else { return false }
      var retained = [String: PanePlacement]()
      for layer in tab.layers where !layer.minimized {
        let position = PanePlacement(tab: address, layer: layer.id)
        for pane in tab.displayedPanes(in: layer) {
          let id = pane.id
          guard !closingBlocks.contains(id), placement[id] == position,
            let surface = surfaces[id], surface.ready, surface.state.attachedPlatformView != nil
          else { continue }
          retained[id] = position
        }
      }
      guard !retained.isEmpty, retained.count <= remaining else { return false }
      remaining -= retained.count
      next.merge(retained) { current, _ in current }
      return true
    }
  }

  // Relinquish both the native views and the PTY sizes when another
  // window takes a tab or macOS asks us to shed background state.
  func releaseParkedTabs(windowID: String? = nil) {
    let released = Set(parkedTabs.filter { windowID == nil || $0.window == windowID })
    guard !released.isEmpty else { return }
    parkedTabs.removeAll { released.contains($0) }
    placement = placement.filter { !released.contains($0.value.tab) }
    surfaces = surfaces.filter { placement[$0.key] != nil }
    subscribeReadyPanes()
  }

  // An explicit tab change takes the grid of each visible pane once, as
  // its view reports a usable size. Restoring a window remains passive.
  private var pendingTabGrids = Set<String>()
  func watch(
    _ ids: Set<String>, controller: TerminalController, workspace: Workspace,
    selectingTab: Bool = false
  ) {
    unseenOutput.subtract(ids)
    self.workspace = workspace
    if let requested = explicitSelection {
      let selected = block.flatMap { ids.contains($0.id) ? surfaces[$0.id] : nil }
      if workspace.host !== self || selected !== requested { explicitSelection = nil }
    }
    guard let bridge else { return }
    // A change of layer mounts a new native NSView. Reattach even if the
    // set of visible terminal IDs stayed identical.
    var next = [String: PanePlacement]()
    var visible: TabAddress?
    if workspace.host === self, let session, let tab = workspace.tab {
      let address = TabAddress(session: session.id, window: tab.id)
      visible = address
      for layer in tab.layers {
        for pane in layer.blocks where ids.contains(pane.id) {
          next[pane.id] = PanePlacement(tab: address, layer: layer.id)
        }
      }
    }
    let changed = visible != visibleTabAddress
    if changed {
      pendingTabGrids = selectingTab ? ids : []
    } else {
      pendingTabGrids.formIntersection(ids)
    }
    includeParkedPanes(beside: visible, in: &next)
    guard changed || watching != ids || placement != next else { return }
    splitMountDeadline?.cancel()
    splitMountDeadline = nil
    let changedPanes = watching != ids
    let previouslyReady = Set(surfaces.compactMap { $1.ready ? $0 : nil })
    visibleTabAddress = visible
    surfaces = surfaces.filter { next[$0.key] != nil && next[$0.key] == placement[$0.key] }
    for (id, surface) in surfaces where watching.contains(id) != ids.contains(id) {
      if !ids.contains(id) { surface.park() }
      surface.output.enabled = ids.contains(id) && !closingBlocks.contains(id)
    }
    watching = ids
    placement = next
    for id in ids where surfaces[id] == nil {
      surfaces[id] = Surface(id, bridge: bridge, controller: controller, fontSize: fontOverrides[id])
      surfaces[id]?.output.enabled = !closingBlocks.contains(id)
      surfaces[id]?.onReattach = { [weak self, weak workspace] in
        guard let self, self.terminalLaunch?.pane == id, workspace?.host === self,
          workspace?.block?.id == id else { return }
        workspace?.focus()
      }
      surfaces[id]?.linkSource = { [weak self, weak workspace] in
        guard let self, let workspace, let b = self.tab?.blocks.first(where: { $0.id == id }) else {
          return nil
        }
        return PreviewSource(workspace, self, b)
      }
      surfaces[id]?.preferences(workspace)
      if let sid = session?.id {
        let generation = connectionGeneration
        surfaces[id]?.reportFocus = { [weak self] focused in
          guard let self, generation == self.connectionGeneration else { return }
          self.call("block.event", [
            "session_id": sid, "block_id": id,
            "event": ["type": "focus", "payload": ["action": focused ? "in" : "out"]] as Object,
          ])
        }
        surfaces[id]?.pasteAttachment = { [weak self, weak workspace] board, drop in
          guard let self, let workspace, generation == self.connectionGeneration else {
            return true
          }
          return Insertion(workspace, host: self, session: sid, block: id).paste(board, drop: drop)
        }
      }
    }
    if previouslyReady.contains(where: { surfaces[$0]?.ready != true }) {
      if supportsTabPreparation, changed, visible != nil, ids.isDisjoint(with: previouslyReady) {
        // Let the next measured mount release the old grid in the same
        // batch. Still release promptly if AppKit never mounts the tab.
        deferredRelease?.cancel()
        let release = DispatchWorkItem { [weak self, weak bridge] in
          guard let self, let bridge, self.bridge === bridge else { return }
          self.subscribeReadyPanes()
        }
        deferredRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: release)
      } else {
        subscribeReadyPanes()
      }
    } else if changedPanes && !previouslyReady.isEmpty
      && (!supportsTabPreparation || !ids.isDisjoint(with: previouslyReady)) {
      // Retained views get no new mount callback. Tell the bridge which
      // panes need output now and which can be prepared in the background.
      subscribeReadyPanes()
    }
  }
  // A client action can select a tab without raising its window. Let that
  // one pane take a full-screen grid, including when it still needs layout.
  // An automatic state refresh in an inactive window stays passive.
  private weak var explicitSelection: Surface?
  func activateSelectedPane() {
    guard workspace?.window?.isKeyWindow == false, let id = block?.id, watching.contains(id),
      let pane = surfaces[id] else { return }
    explicitSelection = pane
    if pane.ready {
      subscribeReadyPanes(activating: id)
    }
  }

  // The subscription orders the measured PTY size before the first key.
  func subscribeReadyPanes(activating id: String? = nil, sizes: [String: [String: Int]] = [:]) {
    deferredRelease?.cancel()
    deferredRelease = nil
    let ready = surfaces.compactMap { id, s in s.ready && !closingBlocks.contains(id) ? id : nil }
    // The public bridge uses visibility to manage its streams. Native
    // servers use this list to identify views that answer VT queries.
    let responders = serverReplies && !usesPublicBridge ? [] : ready.filter { watching.contains($0) }
    var request: Object = [
      "blocks": ready, "notify_paused": true, "visible_blocks": responders,
    ]
    if !usesPublicBridge { request["defer_background"] = true }
    if workspace?.host === self, !ready.isEmpty, let session {
      request["prefetch_session_id"] = session.id
      let taking = pendingTabGrids.intersection(ready)
      if !taking.isEmpty {
        request["take_blocks"] = Array(taking)
        pendingTabGrids.subtract(taking)
      }
      if let token = applyPreview(for: session.id) { request["completion_preview"] = token }
    }
    if !sizes.isEmpty {
      if sizesOnWatch {
        request["sizes"] = sizes
      } else {
        for (pane, size) in sizes { terminal("resize", size, block: pane) }
      }
    }
    if let id, let pane = surfaces[id], ready.contains(id), workspace?.host === self,
      workspace?.window?.isKeyWindow != false || explicitSelection === pane
    {
      explicitSelection = nil
      request["interactive"] = id
    }
    call("saurus.watch", request)
  }
  func attached(_ id: String, _ surface: Surface, measured: TerminalGridMetrics? = nil) {
    guard surfaces[id] === surface, !surface.ready else { return }
    surface.awaiting?.cancel()
    if let measured, mountSelectedPane(id, surface, measured) {
      // Let SwiftUI finish publishing the size before replaying native events.
      workspace?.completeMountedSessionAction(on: self)
      DispatchQueue.main.async { [weak self] in self?.deliverLaunchInput() }
      return
    }
    let task = DispatchWorkItem { [weak self, weak surface] in
      guard let self, let surface, self.surfaces[id] === surface, !surface.ready else { return }
      self.mountReadyPanes()
    }
    surface.awaiting = task
    // Let @Published finish setting surfaceSize. A single pane has no
    // siblings to collect, and mount still waits for Ghostty's parser grid.
    if watching.count == 1 {
      DispatchQueue.main.async(execute: task)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: task)
    }
  }

  // An explicitly selected terminal can start an ordered resize while
  // Ghostty reflows. Keep split mounts atomic and restored windows passive.
  private func mountSelectedPane(_ id: String, _ surface: Surface, _ size: TerminalGridMetrics) -> Bool {
    guard usesPublicBridge, supportsTabPreparation, sizesOnWatch, watching == [id],
      pendingTabGrids.contains(id), !closingBlocks.contains(id),
      let window = workspace?.window, surface.state.attachedPlatformView?.window === window
    else { return false }
    return surface.output.mountMeasured(
      size,
      onReady: { [weak self, weak surface] in
        guard let self, let surface else { return }
        self.releaseInitialScreen(id, surface)
      }
    ) { measured in
      surface.initialScreen = InitialScreen()
      surface.awaiting = nil
      surface.ready = true
      subscribeReadyPanes(activating: id, sizes: [id: measured])
    }
  }

  func releaseInitialScreen(_ id: String, _ surface: Surface) {
    guard surfaces[id] === surface, let screen = surface.initialScreen else { return }
    surface.initialScreen = nil
    for message in screen.messages { workspace?.receive(message, self) }
  }

  // SwiftUI mounts a split tab one view at a time. Include all the measured
  // siblings in this frame, leaving any unmeasured views for their callbacks.
  private func mountReadyPanes(allowPartial: Bool = false) {
    var mounts = [(String, SurfaceOutput, [String: Int])]()
    for (id, surface) in surfaces {
      guard surface.awaiting != nil, !surface.ready, !closingBlocks.contains(id),
        surface.state.attachedPlatformView != nil, let grid = surface.state.surfaceSize,
        let args = SurfaceOutput.resizeArguments(InMemoryTerminalViewport(
          columns: grid.columns, rows: grid.rows,
          cellWidthPixels: grid.cellWidthPixels, cellHeightPixels: grid.cellHeightPixels))
      else { continue }
      mounts.append((id, surface.output, args))
    }
    var subscribed = false
    SurfaceOutput.mount(
      mounts, waitForSiblings: supportsTabPreparation && !allowPartial ? waitForSplitPanes : nil,
      retry: { [weak self] in self?.mountReadyPanes() }
    ) { sizes in
      splitMountDeadline?.cancel()
      splitMountDeadline = nil
      for id in sizes.keys {
        surfaces[id]?.awaiting?.cancel()
        surfaces[id]?.awaiting = nil
        surfaces[id]?.ready = true
      }
      let active = block.flatMap { sizes[$0.id] == nil ? nil : $0.id }
      subscribeReadyPanes(activating: active, sizes: sizes)
      subscribed = true
    }
    // Mount locks each output through subscription. Release those locks
    // before replaying input that needs the same outputs.
    guard subscribed else { return }
    deliverLaunchInput()
    workspace?.completeMountedSessionAction(on: self)
  }
  // Ghostty's IO threads can finish a few milliseconds apart. Let the
  // final callback open the whole group in one trip. A stalled sibling
  // cannot hold up the other panes for more than one additional frame.
  private func waitForSplitPanes() {
    guard splitMountDeadline == nil else { return }
    let deadline = DispatchWorkItem { [weak self] in
      self?.splitMountDeadline = nil
      self?.mountReadyPanes(allowPartial: true)
    }
    splitMountDeadline = deadline
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: deadline)
  }
}
