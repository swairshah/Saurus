import Combine
import Foundation
import GhosttyTerminal
import SwiftUI

// A native view may deliver one last grid size after the model removed it.
// Only callbacks from a currently mounted, live surface may reach the PTY.
final class SurfaceOutput: @unchecked Sendable {
  private let lock = NSLock()
  private var active = true
  private var queuedKeys = [Data: (key: ScriptedKey, session: String)]()
  private var grid = Grid()
  private var onResize: (@MainActor @Sendable () -> Void)?
  private var onInitialGrid: (@MainActor @Sendable () -> Void)?

  // Ghostty's IO thread tells us when reflow is complete, but only the
  // platform view reports cell pixels. Either callback can arrive first.
  struct Grid {
    var parser: InMemoryTerminalViewport?
    var measured: InMemoryTerminalViewport?
    var sent: [String: Int]?

    func matches(_ args: [String: Int]) -> Bool {
      guard let parser else { return false }
      return args["cols"] == Int(parser.columns) && args["rows"] == Int(parser.rows)
    }

    mutating func nextResize() -> [String: Int]? {
      guard let parser, let sent else { return nil }
      let viewport: InMemoryTerminalViewport
      if let measured, measured.columns == parser.columns, measured.rows == parser.rows,
        measured.cellWidthPixels > 0, measured.cellHeightPixels > 0
      {
        viewport = measured
      } else {
        viewport = parser
      }
      guard let next = SurfaceOutput.resizeArguments(viewport),
        SurfaceOutput.needsResize(from: sent, to: next) else { return nil }
      self.sent = sent.merging(next) { _, new in new }
      return next
    }
  }

  var enabled: Bool {
    get { lock.withLock { active } }
    set { lock.withLock { active = newValue } }
  }
  static func resizeArguments(_ size: InMemoryTerminalViewport) -> [String: Int]? {
    guard size.columns > 1 && size.rows > 1 else { return nil }
    var args = ["cols": Int(size.columns), "rows": Int(size.rows)]
    // Ghostty reports the grid before the first drawable has measured its cells.
    if size.cellWidthPixels > 0 && size.cellHeightPixels > 0 {
      args["cell_width_px"] = Int(size.cellWidthPixels)
      args["cell_height_px"] = Int(size.cellHeightPixels)
    }
    return args
  }
  // Native keys are encoded asynchronously by Ghostty. A script key still
  // needs server-side client.key semantics, but must not pass earlier input.
  // The in-memory backend calls receive_buffer once per nonempty write.
  // Put a one-use token on that queue and consume it here, before the bridge.
  @MainActor func enqueue(_ key: ScriptedKey, session: String, via state: TerminalViewState) -> Bool {
    let token = UUID().uuidString
    let bytes = Data(token.utf8)
    lock.withLock { queuedKeys[bytes] = (key, session) }
    if state.performBindingAction("text:" + token) { return true }
    lock.withLock { queuedKeys[bytes] = nil }
    return false
  }

  func send(_ bridge: Bridge?, _ id: String, _ bytes: Data) {
    lock.withLock {
      if !queuedKeys.isEmpty, let entry = queuedKeys.removeValue(forKey: bytes) {
        if active, let bridge { entry.key.send(on: bridge, session: entry.session, block: id) }
        return
      }
      guard active else { return }
      // The pane may no longer be watched when pending input reaches the
      // bridge. Preserve its terminal identity across a tab switch.
      bridge?.send("block.method", [
        "block_id": id, "creator_name": "com.superlogical.terminal",
        "method": "write", "args": ["base64": bytes.base64EncodedString()],
      ], keyboard: true)
    }
  }
  // Only reserve the exact view measurement, including both pixel metrics.
  // A late callback from the provisional grid must never undo that resize.
  @MainActor func mountMeasured(
    _ measurement: TerminalGridMetrics, onReady: @escaping @MainActor @Sendable () -> Void,
    subscribe: ([String: Int]) -> Void
  ) -> Bool {
    lock.withLock {
      guard active, grid.sent == nil, let measured = grid.measured,
        measured.cellWidthPixels > 0, measured.cellHeightPixels > 0,
        measurement.columns == measured.columns, measurement.rows == measured.rows,
        measurement.cellWidthPixels == measured.cellWidthPixels,
        measurement.cellHeightPixels == measured.cellHeightPixels,
        let size = Self.resizeArguments(measured), !grid.matches(size) else { return false }
      grid.sent = size
      onResize = nil
      onInitialGrid = onReady
      subscribe(size)
      return true
    }
  }

  // Normal mounts subscribe once the view and parser agree on the cell grid.
  @MainActor static func mount(
    _ mounts: [(String, SurfaceOutput, [String: Int])],
    waitForSiblings: (@MainActor () -> Void)? = nil,
    retry: @escaping @MainActor @Sendable () -> Void,
    subscribe: ([String: [String: Int]]) -> Void
  ) {
    // Only the main actor locks multiple outputs. Each IO callback uses one.
    var sizes = [String: [String: Int]]()
    for (id, output, args) in mounts {
      output.lock.lock()
      guard output.grid.matches(args) else {
        output.onResize = retry
        continue
      }
      output.onResize = nil
      sizes[id] = args
    }
    defer { for (_, output, _) in mounts { output.lock.unlock() } }
    guard !sizes.isEmpty else { return }
    if sizes.count < mounts.count, let waitForSiblings {
      waitForSiblings()
      return
    }
    for (id, output, args) in mounts where sizes[id] != nil { output.grid.sent = args }
    subscribe(sizes)
  }
  static func needsResize(from previous: [String: Int], to next: [String: Int]) -> Bool {
    // IO can report the grid again without the measured cell pixels.
    // Omitted metrics preserve the previous values on both servers.
    next.contains { previous[$0.key] != $0.value }
  }
  func resize(_ bridge: Bridge?, _ id: String, _ size: InMemoryTerminalViewport) {
    lock.withLock {
      grid.parser = size
      if let onResize {
        self.onResize = nil
        DispatchQueue.main.async(execute: onResize)
      }
      sendResizeIfNeeded(bridge, id)
    }
  }
  func measure(_ bridge: Bridge?, _ id: String, _ size: InMemoryTerminalViewport) {
    lock.withLock {
      grid.measured = size
      sendResizeIfNeeded(bridge, id)
    }
  }
  // Hold the output lock through enqueue so the two callbacks cannot swap order.
  private func sendResizeIfNeeded(_ bridge: Bridge?, _ id: String) {
    if let onInitialGrid {
      guard let measured = grid.measured, let size = Self.resizeArguments(measured),
        grid.matches(size) else { return }
      self.onInitialGrid = nil
      DispatchQueue.main.async(execute: onInitialGrid)
    }
    guard active, let args = grid.nextResize() else { return }
    bridge?.send("block.method", ["block_id": id, "method": "resize", "args": args])
  }
}
