import SwiftUI

extension Workspace {
  var showsHistoryButtons: Bool { enabled("interface.toolbar.navigation_buttons") }
}

struct HistoryButtons: View {
  @ObservedObject var ws: Workspace
  var body: some View {
    let live = Set(ws.navigationTargets.keys)
    HStack(spacing: 0) {
      ForEach([false, true], id: \.self) { forward in
        let available = !ws.paneNavigation.choices(forward: forward, live: live).isEmpty
        HistoryControl(ws: ws, forward: forward, available: available)
          .frame(width: 22, height: 24).disabled(!available)
      }
    }
  }
}

private struct HistoryControl: NSViewRepresentable {
  let ws: Workspace
  let forward: Bool
  let available: Bool

  func makeNSView(context: Context) -> HistoryButton {
    let button = HistoryButton()
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.setButtonType(.momentaryChange)
    button.target = button
    button.action = #selector(HistoryButton.step)
    return button
  }

  func updateNSView(_ button: HistoryButton, context: Context) {
    let name = forward ? "Go Forward" : "Go Back"
    button.workspace = ws
    button.forward = forward
    button.isEnabled = available
    button.toolTip = name + " (hold for history)"
    button.setAccessibilityLabel(name)
    button.image = NSImage(
      systemSymbolName: forward ? "chevron.forward" : "chevron.backward",
      accessibilityDescription: name
    )?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
    button.contentTintColor = NSColor(ws.ink.opacity(available ? 0.8 : 0.26))
  }
}

class HistoryButton: NSButton {
  weak var workspace: Workspace?
  var forward = false
  private var hold: DispatchWorkItem?

  @objc func step() { workspace?.stepThroughPanes(forward: forward) }

  @objc private func choose(_ sender: NSMenuItem) {
    guard let visit = sender.representedObject as? PaneNavigation.Visit else { return }
    workspace?.navigate(to: visit)
  }

  func historyMenu() -> NSMenu {
    let menu = NSMenu()
    guard let ws = workspace else { return menu }
    let destinations = ws.navigationTargets
    let visits = ws.paneNavigation.choices(forward: forward, live: Set(destinations.keys))
    for visit in visits {
      guard let target = destinations[visit.pane] else { continue }
      let name = ws.displayTitle(target.pane).name.nonempty ?? ws.displayTitle(target.tab).name
      var parts = [name, target.host.label + " / " + target.sessionName]
      if visit.zoomed { parts.append("Zoomed") }
      if let priority = visit.priority {
        parts.append(priority ? "Activity" : "Activity by Session")
      }
      let item = menu.addItem(
        withTitle: parts.joined(separator: "  ·  "), action: #selector(choose(_:)),
        keyEquivalent: "")
      item.target = self
      item.representedObject = visit
    }
    return menu
  }

  override func menu(for event: NSEvent) -> NSMenu? { historyMenu() }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    cancelHold()
    highlight(true)
    let action = DispatchWorkItem { [weak self] in
      guard let self, self.hold != nil else { return }
      self.cancelHold()
      if self.window != nil && self.isEnabled { self.showHistory() }
    }
    hold = action
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: action)
  }

  func showHistory() {
    historyMenu().popUp(
      positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height : 0), in: self)
  }

  override func mouseUp(with event: NSEvent) {
    guard hold != nil else { return }
    cancelHold()
    if isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) { step() }
  }

  override func mouseDragged(with event: NSEvent) {
    if !bounds.contains(convert(event.locationInWindow, from: nil)) { cancelHold() }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { cancelHold() }
    super.viewWillMove(toWindow: newWindow)
  }

  private func cancelHold() {
    hold?.cancel()
    hold = nil
    highlight(false)
  }
}
