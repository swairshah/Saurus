import AppKit
import SwiftUI
import Testing

@testable import Saurus

@Test @MainActor func paneUploadCancellationKeepsPathsOutOfClosedPanes() throws {
  let ws = activityFixture()
  let host = ws.host
  let pane = try #require(ws.block)
  let queue = PaneUploads(ws, host: host, pane: pane)
  host.uploads[pane.id] = queue
  host.markClosing([pane.id], pending: true)
  #expect(host.uploads.isEmpty && !queue.busy)
  host.markClosing([pane.id], pending: false)
  let other = PaneUploads(ws, host: host, pane: pane)
  host.uploads[pane.id] = other
  host.detach("Stopped")
  #expect(host.uploads.isEmpty && !other.busy)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SAURUS_DROP_LAB"] != nil))
@MainActor func desktopShellDrops() async throws {
  _ = NSApplication.shared
  let env = ProcessInfo.processInfo.environment
  let ws = Workspace(helperURL: URL(fileURLWithPath: try #require(env["SAURUS_TEST_HELPER"])))
  let host = Host("drop", "Studio", try #require(env["SAURUS_DROP_LAB"]))
  if let agent = env["SAURUS_SSH_AGENT_SOCKET"] {
    ws.prefs["remote_hosts.ssh.agent"] = "custom"
    ws.prefs["remote_hosts.ssh.custom_path"] = agent
  }
  ws.hosts.append(host)
  ws.host = host
  ws.connect(host)
  defer { ws.stop() }
  let cwd = try #require(env["SAURUS_DROP_FOLDER"])
  func wait(_ step: String, _ satisfied: () -> Bool) async throws {
    for _ in 0..<750 {
      if satisfied() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    let statuses = host.uploads.values.flatMap { $0.items.map(\.status) }
    throw NSError(domain: "\(step) \(host.status) \(statuses) \(ws.notice)", code: 1)
  }
  func group(_ name: String) -> Session? { host.sessions.first { $0.label == name } }
  try await wait("connect") { host.connected && group("drop")?.tab != nil && group("other")?.tab != nil }
  let tab = try #require(group("drop")?.tab)
  ws.select(host, tab)
  try await wait("shell") { ws.block?.program == "zsh" && ws.block?.cwd == cwd }
  let pane = try #require(ws.block)
  let source = URL(fileURLWithPath: try #require(env["SAURUS_DROP_SOURCE"]), isDirectory: true)
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let files = ["Big file", "Skip", "report [2]'.pdf", "Project"]
  try #require(board.writeObjects(files.map { source.appendingPathComponent($0) as NSURL }))
  let insertion = Insertion(ws, host: host, session: pane.session, block: pane.id)
  var prompts = 0
  insertion.confirmUpload = { alert in
    #expect(alert.informativeText.contains(cwd) && alert.messageText.contains("Studio"))
    prompts += 1
    return prompts > 1
  }
  #expect(insertion.paste(board, drop: true))
  #expect(host.uploads.isEmpty)
  try #require(insertion.paste(board, drop: true))
  #expect(prompts == 2)
  let queue = try #require(host.uploads[pane.id])
  try #require(queue.items.map(\.title) == files)
  queue.cancel(queue.items[1].id)
  try await wait("streamed progress") {
    queue.items[0].sent > 0 && queue.items[0].sent < queue.items[0].size
  }
  if let path = env["SAURUS_DROP_PROOF"] {
    let view = NSHostingView(rootView: UploadsPanel(uploads: queue).background(.background))
    view.frame.size = view.fittingSize
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
  queue.cancel(queue.items[0].id)
  ws.select(host, try #require(group("other")?.tab))
  try await wait("completion") { !queue.busy }
  #expect(queue.items.map(\.state) == [
    .canceled, .canceled, .saved(cwd + "/report [2]' 2.pdf"), .saved(cwd + "/Project 2"),
  ])
  #expect(queue.items[2].sent == 3 && queue.items[3].sent == 5)
  #expect(ws.host.session?.label == "other")
  queue.dismiss()
  #expect(host.uploads.isEmpty)
  ws.select(host, tab)
  insertion.submit([source.appendingPathComponent("Big file")], toShell: true)
  let moved = try #require(host.uploads[pane.id])
  try await wait("second transfer") { moved.items.first?.sent ?? 0 > 0 }
  // The shell fixture handles this byte with a builtin cd during the stream.
  host.terminal("write", ["data": "!"], block: pane.id)
  try await wait("changed directory") { !moved.busy }
  #expect(moved.failed)
  try await Task.sleep(for: .milliseconds(200))
}
