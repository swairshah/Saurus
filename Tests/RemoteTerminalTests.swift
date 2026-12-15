import AppKit
import GhosttyTerminal
import SwiftUI
import Testing

@testable import Saurus

// scripts/check_remote_latency.py keeps a narrower owner attached to this PTY.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_REFLOW_ADDRESS"] != nil))
@MainActor func remotePromptAfterReflow() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let helper = URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"]))
  let ws = Workspace(helperURL: helper)
  let h = Host("reflow", "Lab", try #require(env["SAURUS_REFLOW_ADDRESS"]))
  ws.size = 16
  ws.updateAppearance()
  ws.hosts.append(h)
  ws.host = h
  ws.connect(h)
  defer { ws.stop() }

  func waitFor(_ step: String, _ condition: () -> Bool) async throws {
    for _ in 0..<500 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw NSError(domain: "\(step) \(h.status) \(ws.notice)", code: 1)
  }
  try await waitFor("connect") { h.connected && h.session?.tab != nil }
  ws.select(h, try #require(h.session?.tab))
  let block = try #require(ws.block)
  let surface = try #require(h.surfaces[block.id])
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 1400, height: 850),
    styleMask: .borderless, backing: .buffered, defer: false)
  let content = NSHostingView(
    rootView: TerminalSurfaceView(context: surface.state)
      .frame(width: 1400, height: 850)
      .onReceive(surface.state.$surfaceSize.compactMap { $0 }) { size in
        if size.columns > 1 && size.rows > 1 { h.attached(block.id, surface) }
      })
  window.contentView = content
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  content.layoutSubtreeIfNeeded()
  func screen() -> String { surface.session.readViewportText() ?? "" }
  try await waitFor("replay") { screen().contains("user@server:~/play$") }
  let grid = try #require(surface.state.surfaceSize)
  #expect(grid.columns > 100)
  #expect(grid.rows > 15)
  #expect(surface.state.paste(text: "l"))
  #expect(surface.state.paste(text: "s"))
  try await waitFor("echo") { screen().contains("ls") }
  let rows = screen().components(separatedBy: "\n")
  #expect(rows.firstIndex { $0.contains("user@server:~/play$ ls") } == 7)
  // Resize the local grid while a different client retains control of the
  // PTY. Keys and the next prompt must land on consecutive rendered rows.
  ws.size = 18
  ws.updateAppearance()
  try await waitFor("grid resize") {
    guard let resized = surface.state.surfaceSize else { return false }
    return resized.columns != grid.columns && resized.columns > 100
  }
  #expect(surface.state.sendKey(.enter))
  try await waitFor("second prompt") { screen().contains("next$") }
  #expect(surface.state.paste(text: "ls"))
  try await waitFor("second echo") { screen().contains("next$ ls") }
  let after = screen().components(separatedBy: "\n")
  let first = try #require(after.firstIndex { $0.contains("user@server:~/play$ ls") })
  #expect(after.firstIndex { $0.contains("next$ ls") } == first + 1)
  #expect(!ws.notice.contains("cell pixel metrics"))
}
