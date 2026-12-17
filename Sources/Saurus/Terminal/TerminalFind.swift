import AppKit
import GhosttyTerminal
import SwiftUI

// Ghostty counts before selecting. Issue one initial movement for a new
// query, then follow the renderer's selected index as the history changes.
@MainActor final class TerminalFindPanel: NSPanel, NSTextFieldDelegate {
  weak var workspace: Workspace?
  let state: TerminalViewState
  let snapshotID: UUID?
  private var scan: Task<CopyMatches, Never>?
  private var acceptWhenReady = false
  private var pendingSteps = 0
  let field = NSTextField()
  let counter = NSTextField(labelWithString: "")
  let previous = NSButton()
  let next = NSButton()
  private let done = NSButton()
  private let divider = NSView()
  private var total = 0
  private(set) var selected: Int?
  private var needsFirstMatch = false
  private var query = ""

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  init(_ ws: Workspace, state: TerminalViewState, parent: NSWindow) {
    self.workspace = ws
    self.state = state
    snapshotID = ws.copyBuffer?.snapshotID
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 38), styleMask: .borderless,
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isExcludedFromWindowsMenu = true
    setAccessibilitySubrole(.systemDialog)
    isOpaque = false
    backgroundColor = .clear
    hidesOnDeactivate = false
    hasShadow = true
    alphaValue = parent.alphaValue
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
    let body = NSView(frame: NSRect(origin: .zero, size: frame.size))
    body.wantsLayer = true
    body.layer?.cornerRadius = 16
    body.layer?.cornerCurve = .continuous
    body.setAccessibilityElement(true)
    body.setAccessibilityRole(.group)
    body.setAccessibilityLabel("Find in Scrollback")
    contentView = body

    field.placeholderString = "Find"
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 13)
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.delegate = self
    body.addSubview(field)

    counter.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    counter.alignment = .right
    body.addSubview(counter)
    divider.wantsLayer = true
    divider.setAccessibilityElement(false)
    body.addSubview(divider)
    func button(_ button: NSButton, _ icon: String, _ label: String, _ action: Selector) {
      button.isBordered = false
      button.setButtonType(.momentaryChange)
      button.title = ""
      button.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
      button.imagePosition = .imageOnly
      button.setAccessibilityLabel(label)
      button.toolTip = label
      button.target = self
      button.action = action
      body.addSubview(button)
    }
    button(previous, "chevron.up", "Find Previous", #selector(stepBack))
    button(next, "chevron.down", "Find Next", #selector(stepForward))
    button(done, "xmark", "Done", #selector(finish))
    updateColors(ws)
    updateCounter()
    if snapshotID == nil {
      state.onSearch = { [weak self] event in self?.report(event) }
    }
    parent.addChildWindow(self, ordered: .above)
    reposition()
    focusField()
  }

  func updateColors(_ ws: Workspace) {
    appearance = NSAppearance(named: ws.dark ? .darkAqua : .aqua)
    let ink = NSColor(ws.ink)
    contentView?.layer?.backgroundColor = NSColor(ws.raisedSurface).cgColor
    field.textColor = ink
    counter.textColor = ink.withAlphaComponent(0.65)
    divider.layer?.backgroundColor = ink.withAlphaComponent(0.10).cgColor
    for button in [previous, next, done] { button.contentTintColor = ink.withAlphaComponent(0.52) }
    (field.currentEditor() as? NSTextView)?.insertionPointColor = NSColor(ws.themeAccent)
  }

  func reposition() {
    guard let parent, let view = state.attachedPlatformView, view.window === parent else { return }
    let pane = parent.convertToScreen(view.convert(view.bounds, to: nil))
    let width = min(300, max(200, pane.width - 20), max(200, parent.frame.width - 16))
    let x = min(parent.frame.maxX - 8 - width, max(parent.frame.minX + 8, pane.maxX - 10 - width))
    let box = NSRect(x: x, y: max(parent.frame.minY + 8, pane.maxY - 48), width: width, height: 38)
    if frame != box { setFrame(box, display: true) }
    layoutControls()
  }

  private func layoutControls() {
    let w = frame.width
    for (i, button) in [previous, next, done].enumerated() {
      button.frame = NSRect(x: w - 83 + CGFloat(i * 26), y: 6, width: 26, height: 26)
    }
    divider.frame = NSRect(x: w - 91, y: 10, width: 1, height: 18)
    let label = counter.isHidden ? 0 : min(ceil(counter.intrinsicContentSize.width), w - 150)
    counter.frame = NSRect(x: w - 103 - label, y: 9, width: label, height: 18)
    field.frame = NSRect(x: 12, y: 9, width: w - 118 - label, height: 18)
  }

  func focusField() {
    makeKey()
    if field.currentEditor() == nil { makeFirstResponder(field) }
    if let workspace { updateColors(workspace) }
  }

  func controlTextDidChange(_ notification: Notification) {
    guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
    changeQuery(field.stringValue)
  }

  func changeQuery(_ value: String) {
    guard query != value else { return }
    query = value
    if field.stringValue != value { field.stringValue = value }
    total = 0
    selected = nil
    needsFirstMatch = snapshotID == nil && !value.isEmpty
    updateCounter()
    if let snapshotID {
      guard let workspace, workspace.copyBuffer?.snapshotID == snapshotID else { return }
      scan?.cancel()
      scan = nil
      pendingSteps = 0
      acceptWhenReady = false
      guard !value.isEmpty, let lines = workspace.copyBuffer?.source else {
        workspace.copyBuffer?.previewSearch(nil)
        return
      }
      // Keep the current preview on screen as the user refines the
      // query. Jumping back to the origin here would flash the viewport.
      counter.isHidden = true
      layoutControls()
      // Keep long histories off the UI thread. A cancelled scan cannot
      // publish into a subsequent Find panel or a newer query.
      let task = Task.detached(priority: .userInitiated) { CopyMatches(value, in: lines) }
      scan = task
      Task { @MainActor [weak self, weak workspace] in
        let matches = await task.value
        guard !task.isCancelled, let self, let workspace,
          workspace.findPanel === self, workspace.copyBuffer?.snapshotID == snapshotID
        else { return }
        self.scan = nil
        self.total = matches.count
        self.preview(matches, step: self.pendingSteps)
        if self.acceptWhenReady { self.acceptCopyMatch() }
      }
      return
    }
    _ = state.performBindingAction("search:" + value)
  }

  private func preview(_ matches: CopyMatches, step: Int) {
    selected = total == 0 ? nil : ((selected ?? 0) + step % total + total) % total
    workspace?.copyBuffer?.previewSearch(matches, at: selected ?? 0)
    updateCounter()
  }

  func acceptCopyMatch() {
    guard snapshotID != nil else { return }
    if scan != nil { acceptWhenReady = true }
    else { workspace?.endFind(acceptCopy: true) }
  }

  private func report(_ event: TerminalSearchEvent) {
    switch event {
    case .started(let needle):
      if let needle { changeQuery(needle) }
      focusField()
    case .ended:
      workspace?.endFind()
    case .total(let count):
      guard !query.isEmpty else { return }
      total = count ?? 0
      if total == 0 { selected = nil }
      updateCounter()
      if total > 0 && needsFirstMatch {
        // Avoid calling back into Ghostty while it is publishing results.
        DispatchQueue.main.async { [weak self] in
          guard let self, self.needsFirstMatch, self.total > 0 else { return }
          self.stepForward()
        }
      }
    case .selected(let index):
      selected = index
      if index != nil { needsFirstMatch = false }
      updateCounter()
    }
  }

  private func updateCounter() {
    let number = min((selected ?? 0) + 1, total)
    counter.isHidden = query.isEmpty
    counter.stringValue = query.isEmpty ? "" : "\(number)/\(total)"
    counter.setAccessibilityLabel(total == 0 ? "No matches" : "Match \(number) of \(total)")
    previous.isEnabled = total > 0
    next.isEnabled = total > 0
    layoutControls()
  }

  func navigate(previous: Bool) {
    if snapshotID != nil {
      let step = previous ? -1 : 1
      if scan != nil { pendingSteps += step }
      else if let matches = workspace?.copyBuffer?.previewMatches {
        preview(matches, step: step)
      }
      return
    }
    guard total > 0 else { return }
    needsFirstMatch = false
    _ = state.performBindingAction(previous ? "navigate_search:previous" : "navigate_search:next")
  }

  @objc private func stepForward() { navigate(previous: false) }
  @objc private func stepBack() { navigate(previous: true) }
  @objc private func finish() { workspace?.endFind() }

  func detach() {
    scan?.cancel()
    scan = nil
    if snapshotID == nil {
      state.onSearch = nil
      needsFirstMatch = false
      _ = state.performBindingAction("end_search")
    }
    parent?.removeChildWindow(self)
    close()
  }
}

extension Workspace {
  func openFind(backward: Bool = false) {
    guard pendingClose == nil, palette == nil, activityPopup == nil, !canvas,
      let surface, let parent = surface.attachedPlatformView?.window
    else { return }
    if filtering { endTabFilter() }
    if let findPanel, findPanel.state === surface {
      findPanel.focusField()
      return
    }
    endFind(restoreFocus: false)
    copyBuffer?.beginSearch(backward: backward)
    search = true
    findPanel = TerminalFindPanel(self, state: surface, parent: parent)
  }

  func endFind(restoreFocus: Bool = true, acceptCopy: Bool = false) {
    guard search else { return }
    search = false
    let panel = findPanel
    findPanel = nil
    if let snapshotID = panel?.snapshotID, copyBuffer?.snapshotID == snapshotID {
      copyBuffer?.finishSearch(accept: acceptCopy)
    }
    let wasKey = panel?.isKeyWindow == true
    panel?.detach()
    if wasKey { window?.makeKey() }
    if restoreFocus { focus() }
  }
}
