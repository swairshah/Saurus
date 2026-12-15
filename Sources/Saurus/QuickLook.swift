import AppKit
import QuickLookUI
import WebKit

enum VisibleLinks {
  // Only scan the rendered viewport. Never pass a terminal token to a shell.
  static func candidates(_ text: String, directory: String?) -> [URL] {
    let pattern = #""([^"\n]+)"|'([^'\n]+)'|(?:\\ |[^\s"'<>`])+"#
    guard let tokens = try? NSRegularExpression(pattern: pattern) else { return [] }
    var results = [URL]()
    var seen = Set<URL>()
    let punctuation = CharacterSet(charactersIn: ",;!?()[]{}")
    let body = text as NSString
    for part in tokens.matches(in: text, range: NSRange(location: 0, length: body.length)).prefix(
      1500)
    {
      let range =
        part.range(at: 1).location != NSNotFound
        ? part.range(at: 1)
        : (part.range(at: 2).location != NSNotFound ? part.range(at: 2) : part.range)
      var path = body.substring(with: range).trimmingCharacters(in: punctuation)
      if path.hasSuffix(".") { path.removeLast() }
      if let u = URL(string: path), ["http", "https"].contains(u.scheme?.lowercased()),
        u.host != nil, u.user == nil, u.password == nil
      {
        if seen.insert(u).inserted { results.append(u) }
        continue
      }
      guard let directory, !path.isEmpty, !path.contains("://"), !path.hasPrefix("//") else {
        continue
      }
      path = path.replacingOccurrences(
        of: #":\d+(?::\d+)?:?$"#, with: "", options: .regularExpression
      )
      .replacingOccurrences(of: "\\ ", with: " ")
      if path.hasPrefix("~/") { path = (path as NSString).expandingTildeInPath }
      let u = URL(
        fileURLWithPath: path, relativeTo: URL(fileURLWithPath: directory, isDirectory: true)
      ).standardizedFileURL
      guard !u.path.hasPrefix("/dev/"), !u.path.hasPrefix("/net/"), !u.path.hasPrefix("/Volumes/"),
        seen.insert(u).inserted,
        (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
      else { continue }
      results.append(u)
    }
    return results
  }
}

@MainActor
final class TerminalPreview: NSObject, NSWindowDelegate, WKNavigationDelegate {
  private var panel: NSPanel?
  private var web: WKWebView?
  func close() {
    panel?.close()
    panel = nil
    web = nil
  }
  func windowWillClose(_ notification: Notification) {
    web?.stopLoading()
    web = nil
    panel = nil
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    let scheme = navigationAction.request.url?.scheme?.lowercased()
    decisionHandler(scheme == "http" || scheme == "https" ? .allow : .cancel)
  }
  func show(_ url: URL, parent: NSWindow?) {
    close()
    let frame = parent?.frame ?? NSRect(x: 0, y: 0, width: 1040, height: 820)
    let w = min(850, frame.width * 0.88)
    let h = min(650, frame.height * 0.88)
    let box = NSRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h)
    let p = NSPanel(
      contentRect: box, styleMask: [.titled, .closable, .resizable, .utilityWindow],
      backing: .buffered, defer: false)
    p.isReleasedWhenClosed = false
    p.delegate = self
    p.title = url.isFileURL ? url.lastPathComponent : url.absoluteString
    p.minSize = NSSize(width: 360, height: 230)
    let bounds = NSRect(origin: .zero, size: box.size)
    if url.isFileURL {
      let view = QLPreviewView(frame: bounds, style: .normal)
      view?.previewItem = url as NSURL
      p.contentView = view
    } else {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      config.defaultWebpagePreferences.allowsContentJavaScript = false
      let view = WKWebView(frame: bounds, configuration: config)
      web = view
      view.navigationDelegate = self
      p.contentView = view
      view.load(URLRequest(url: url))
    }
    panel = p
    p.makeKeyAndOrderFront(nil)
  }
}
extension Workspace {
  func quickLook() {
    guard let b = block, let text = host.surfaces[b.id]?.session.readViewportText() else { return }
    let directory = host === local ? b.cwd : nil
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let urls = VisibleLinks.candidates(text, directory: directory)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.block?.id == b.id else { return }
        guard !urls.isEmpty else {
          self.show("No files or web links in this pane.")
          return
        }
        if urls.count == 1, let url = urls.first, url.isFileURL {
          self.preview.show(url, parent: self.window)
          return
        }
        let choices = urls.map { u in
          Choice(
            id: u.absoluteString, title: u.isFileURL ? u.lastPathComponent : u.absoluteString,
            detail: u.isFileURL ? u.deletingLastPathComponent().path.shortPath : u.host ?? "",
            icon: u.isFileURL ? "doc" : "globe",
            run: { [weak self] in self?.preview.show(u, parent: self?.window) })
        }
        self.palette = Palette(title: "Quick Look", choices: choices)
      }
    }
  }
}
