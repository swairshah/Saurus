import SwiftUI

@MainActor
final class CanvasSampler: ObservableObject {
  @Published var screens = [String: CanvasScreen]()
  private var queue = [String]()
  private var active = 0
  private var generation = 0
  private weak var server: Host?
  private static let limit = 512 * 1024

  func stop() {
    generation += 1
    queue.removeAll()
    active = 0
    server = nil
  }

  func refresh(_ host: Host, _ blocks: [Block], priority: Set<String>) {
    if server !== host {
      stop()
      server = host
      screens.removeAll()
    }
    guard active == 0, host.connected, host.bridge != nil else { return }
    let current = Set(blocks.map(\.id))
    if screens.keys.contains(where: { !current.contains($0) }) {
      screens = screens.filter { current.contains($0.key) }
    }
    let ids = blocks.filter {
      !$0.onboarding && !$0.plugin && (priority.contains($0.id) || screens[$0.id] == nil)
    }.map(\.id)
    queue = ids.filter { !priority.contains($0) } + ids.filter { priority.contains($0) }
    pump()
  }

  private func request(
    _ block: String, _ method: String, _ args: Object,
    then reply: @escaping (CanvasSampler, Object?) -> Void
  ) {
    guard let host = server, let bridge = host.bridge else {
      stop()
      return
    }
    let key = UUID().uuidString
    let current = generation
    host.routes[key] = { [weak self] response in
      guard let self, self.generation == current else { return }
      reply(self, response["payload"] as? Object)
    }
    bridge.send("block.method", ["block_id": block, "method": method, "args": args], id: key)
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak host] in
      host?.routes.removeValue(forKey: key)?([:])
    }
  }

  private func pump() {
    while active < 4, let id = queue.popLast() {
      active += 1
      request(id, "size", [:]) { sampler, size in
        guard let size else {
          sampler.done()
          return
        }
        let screen = CanvasScreen(size: size)
        // Legacy servers include history in this reply, even with an area.
        let budget = min(Self.limit, max(16 * 1024, screen.columns * screen.rows * 4))
        sampler.request(
          id, "format",
          [
            "area": screen.area, "format": "vt", "trim": false, "max_bytes": budget,
          ]
        ) { sampler, value in
          guard let content = value?["content"] as? String else {
            sampler.done()
            return
          }
          let count = content.utf8.count
          if let total = value?["total"] as? Int, total > count {
            guard let blob = value?["id"] as? Int else {
              sampler.done()
              return
            }
            sampler.readTail(id, screen, blob: blob, total: total, first: content)
          } else {
            sampler.publish(id, screen, content, partial: false)
          }
        }
      }
    }
  }

  private func readTail(
    _ id: String, _ screen: CanvasScreen, blob: Int, total: Int, first: String
  ) {
    // A 64 KiB suffix fits in one 512 KiB reply even after JSON escaping.
    // Keep the original first page for smaller captures. For a dense VT
    // screen, expand the suffix once up to the renderer's byte limit.
    let suffix = 64 * 1024
    if total <= suffix {
      page(id, screen, blob: blob, total: total, offset: first.utf8.count, prefix: first)
      return
    }
    let args: Object = ["id": blob, "offset": total - suffix, "max_bytes": Self.limit]
    request(id, "blob_read", args) { sampler, result in
      var candidate = screen
      if result?["id"] as? Int == blob, result?["total"] as? Int == total,
        result?["eof"] as? Bool == true, let data = result?["data"] as? String,
        candidate.readViewport(data, partial: true)
      {
        if sampler.screens[id] != candidate { sampler.screens[id] = candidate }
        sampler.done()
        return
      }
      let skip = max(0, total - Self.limit)
      sampler.page(
        id, screen, blob: blob, total: total, offset: skip == 0 ? first.utf8.count : skip,
        prefix: skip == 0 ? first : "")
    }
  }

  private func page(
    _ id: String, _ screen: CanvasScreen, blob: Int, total: Int, offset: Int,
    prefix: String, attempts: Int = 10
  ) {
    let args: Object = ["id": blob, "offset": offset, "max_bytes": Self.limit]
    request(id, "blob_read", args) { sampler, page in
      // Seek past a partial UTF-8 scalar before using byte offsets. Rex
      // replaces invalid bytes, while Saurus rejects an unaligned offset.
      let data = page?["data"] as? String
      if prefix.isEmpty, offset < total - Self.limit + 3, attempts > 1,
        data == nil || data?.hasPrefix("\u{FFFD}") == true
      {
        sampler.page(
          id, screen, blob: blob, total: total, offset: offset + 1,
          prefix: "", attempts: attempts - 1)
        return
      }
      guard page?["id"] as? Int == blob, page?["total"] as? Int == total,
        let data, !data.isEmpty, data.utf8.count <= total - offset
      else {
        sampler.done()
        return
      }
      let next = offset + data.utf8.count
      if next == total {
        sampler.publish(id, screen, prefix + data, partial: total > Self.limit)
      } else if attempts > 1 {
        sampler.page(
          id, screen, blob: blob, total: total, offset: next,
          prefix: prefix + data, attempts: attempts - 1)
      } else {
        sampler.done()
      }
    }
  }

  private func publish(_ id: String, _ size: CanvasScreen, _ content: String, partial: Bool) {
    var screen = size
    if screen.readViewport(content, partial: partial), screens[id] != screen {
      screens[id] = screen
    }
    done()
  }

  private func done() {
    active -= 1
    pump()
  }
}

// A local event monitor lets the underlying SwiftUI cards keep their gestures.
// Ignore input in other windows or when the overview is covered by a dialog.
struct CanvasScroll: NSViewRepresentable {
  let scroll: (CGSize, CGPoint, Bool) -> Void
  final class Listener: NSView {
    var monitor: Any?
    var handler: ((CGSize, CGPoint, Bool) -> Void)?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
        guard let self, let window = self.window, event.window === window,
          window.attachedSheet == nil,
          let handler = self.handler
        else { return event }
        let point = self.convert(event.locationInWindow, from: nil)
        guard self.bounds.contains(point) else { return event }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        handler(
          CGSize(width: event.scrollingDeltaX * step, height: event.scrollingDeltaY * step), point,
          event.modifierFlags.contains(.command))
        return nil
      }
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
  }
  func makeNSView(context: Context) -> Listener { Listener() }
  func updateNSView(_ view: Listener, context: Context) { view.handler = scroll }
}
