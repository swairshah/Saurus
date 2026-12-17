import SwiftUI
import TerminalStream

@MainActor
final class CanvasSampler: ObservableObject {
  @Published var screens = [String: CanvasScreen]()
  private var queue = [String]()
  private var active = 0
  private var generation = 0
  private weak var server: Host?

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
        guard let size, let host = sampler.server else {
          sampler.done()
          return
        }
        var screen = CanvasScreen(size: size)
        let budget = min(VTRead.limit, max(16 * 1024, screen.columns * screen.rows * 4))
        let generation = sampler.generation
        let read = VTRead(
          host: host, block: id, region: VTRegion(rows: screen.rows),
          current: { [weak sampler] in sampler?.generation == generation }
        ) { [weak sampler] content, _ in
          guard let sampler else { return }
          if let content {
            screen.read(content)
            if sampler.screens[id] != screen { sampler.screens[id] = screen }
          }
          sampler.done()
        }
        read.start(["area": screen.area, "format": "vt", "trim": false, "max_bytes": budget])
      }
    }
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
