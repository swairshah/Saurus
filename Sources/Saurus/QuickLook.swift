import AppKit
import QuickLookUI
import WebKit

@MainActor final class PreviewPanel: NSPanel {
  weak var gallery: TerminalPreview?
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown {
      let mods = event.modifierFlags.intersection([.control, .option, .command, .shift])
      if mods.isEmpty {
        switch event.keyCode {
        case 123:
          gallery?.step(-1)
          return
        case 124:
          gallery?.step(1)
          return
        case 49, 53:
          close()
          return
        default: break
        }
      } else if mods == .command && event.charactersIgnoringModifiers?.lowercased() == "y" {
        close()
        return
      }
    }
    super.sendEvent(event)
  }
}

@MainActor
final class TerminalPreview: NSObject, NSWindowDelegate, WKNavigationDelegate {
  private(set) var panel: PreviewPanel?
  private(set) var links = [PreviewLink]()
  private(set) var index = 0
  private(set) var currentURL: URL?
  private var source: PreviewSource?
  private let transfer = PreviewTransfer()
  private var temporary: PreviewFile?
  private var file: QLPreviewView?
  private var web: WKWebView?
  private var download = false
  private var counter: NSTextField?
  private var previous, next: NSButton?
  var request = UUID()

  func close() {
    request = UUID()
    panel?.close()
  }
  private func clear() {
    transfer.cancel()
    file?.previewItem = nil
    file?.close()
    file = nil
    web?.stopLoading()
    web?.navigationDelegate = nil
    web = nil
    temporary = nil
    currentURL = nil
  }
  func windowWillClose(_ notification: Notification) {
    clear()
    source = nil
    links.removeAll()
    panel = nil
    previous = nil
    next = nil
    counter = nil
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if let url = navigationAction.request.url,
      case .web = OpenDestination.parse(
        url.absoluteString, remote: source?.local != true, policy: "never")
    {
      decisionHandler(.allow)
    } else {
      decisionHandler(.cancel)
    }
  }
  func show(
    _ selection: LinkSelection, source: PreviewSource, parent: NSWindow?,
    download: Bool = false, orderFront: Bool = true
  ) {
    guard selection.links.indices.contains(selection.start), source.connected else { return }
    close()
    self.source = source
    self.download = download
    links = selection.links
    index = selection.start
    let frame =
      parent?.frame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1040, height: 820)
    let w = download ? 440 : min(850, frame.width * 0.88)
    let h = download ? 170 : min(650, frame.height * 0.88)
    let box = NSRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    let p = PreviewPanel(
      contentRect: box, styleMask: [.titled, .closable, .resizable, .utilityWindow],
      backing: .buffered, defer: false)
    p.isReleasedWhenClosed = false
    p.delegate = self
    p.gallery = self
    p.minSize = NSSize(width: 360, height: download ? 170 : 230)
    if links.count > 1 {
      let back = arrow("chevron.left", "Previous", #selector(backward))
      let forward = arrow("chevron.right", "Next", #selector(forward))
      let position = NSTextField(labelWithString: "")
      position.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
      position.textColor = .secondaryLabelColor
      let strip = NSStackView(views: [back, position, forward])
      strip.spacing = 3
      strip.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 8)
      let accessory = NSTitlebarAccessoryViewController()
      accessory.layoutAttribute = .right
      accessory.view = strip
      previous = back
      next = forward
      counter = position
      updateNavigation()
      strip.setFrameSize(strip.fittingSize)
      p.addTitlebarAccessoryViewController(accessory)
    }
    panel = p
    render()
    if orderFront { p.makeKeyAndOrderFront(nil) }
  }
  private func arrow(_ symbol: String, _ name: String, _ action: Selector) -> NSButton {
    let button = NSButton(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: name)!, target: self,
      action: action)
    button.isBordered = false
    button.toolTip = name
    button.controlSize = .small
    return button
  }
  private func updateNavigation() {
    counter?.stringValue = "\(index+1) of \(links.count)"
    previous?.isEnabled = index > 0
    next?.isEnabled = index + 1 < links.count
  }
  @objc private func backward() { step(-1) }
  @objc private func forward() { step(1) }
  @objc private func cancel() { close() }
  func step(_ delta: Int) {
    guard links.indices.contains(index + delta) else { return }
    index += delta
    render()
  }

  @objc private func render() {
    guard let panel, let source, links.indices.contains(index) else { return }
    clear()
    let link = links[index]
    panel.title = link.title
    updateNavigation()
    guard source.connected else {
      failure(PreviewFailure.disconnected)
      return
    }
    switch link {
    case .web(let url):
      guard
        case .web = OpenDestination.parse(
          url.absoluteString, remote: !source.local, policy: "never")
      else {
        _ = message(
          "Open this link to set up a port forward.", button: "Open Link",
          action: #selector(openForward))
        return
      }
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      config.defaultWebpagePreferences.allowsContentJavaScript = false
      let view = WKWebView(frame: .zero, configuration: config)
      web = view
      view.navigationDelegate = self
      panel.contentView = view
      currentURL = url
      view.load(URLRequest(url: url))
    case .file(let path):
      if source.local {
        display(link.localURL)
        return
      }
      let bar = NSProgressIndicator()
      bar.style = .bar
      bar.widthAnchor.constraint(equalToConstant: 260).isActive = true
      let title = "Downloading from \(source.label)…"
      let label = message(title, bar: bar, button: "Cancel", action: #selector(cancel))
      bar.startAnimation(nil)
      transfer.start(source: source, path: path) { count, size in
        bar.isIndeterminate = false
        bar.maxValue = Double(size)
        bar.doubleValue = Double(count)
        let done = ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        label.stringValue = "\(done) of \(total) from \(source.label)"
      } completion: { [weak self] result in
        guard let self else { return }
        do {
          let received = try result.get()
          if self.download {
            let root = try FileManager.default.url(
              for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let saved = try received.save(in: root, host: source.label)
            self.close()
            if !NSWorkspace.shared.open(saved) {
              NSWorkspace.shared.activateFileViewerSelecting([saved])
            }
          } else {
            self.temporary = received
            self.display(received.url)
          }
        } catch { self.failure(error) }
      }
    }
  }
  private func display(_ url: URL) {
    guard let panel,
      let view = QLPreviewView(frame: panel.contentView?.bounds ?? .zero, style: .normal)
    else {
      failure(PreviewFailure.incomplete)
      return
    }
    file = view
    currentURL = url
    panel.contentView = view
    view.previewItem = url as NSURL
  }
  @objc private func openForward() {
    guard let source, source.connected, let h = source.host, links.indices.contains(index) else {
      return
    }
    _ = source.workspace?.receiveOpen(links[index].value, from: h, fromNetwork: false)
  }
  private func failure(_ error: Error) {
    _ = message(error.localizedDescription, button: "Try Again", action: #selector(render))
  }
  private func message(
    _ text: String, bar: NSProgressIndicator? = nil, button: String, action: Selector
  ) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.alignment = .center
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 14
    stack.addArrangedSubview(label)
    if let bar { stack.addArrangedSubview(bar) }
    stack.addArrangedSubview(NSButton(title: button, target: self, action: action))
    let body = NSView()
    stack.translatesAutoresizingMaskIntoConstraints = false
    body.addSubview(stack)
    panel?.contentView = body
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: body.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: body.centerYAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -32),
    ])
    return label
  }
}
