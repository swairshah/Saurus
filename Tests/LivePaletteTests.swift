import AppKit
import GhosttyTerminal
import SwiftUI
import Testing
import os

@testable import Saurus

@Test @MainActor func terminalColorQueries() async throws {
  _ = NSApplication.shared
  let ws = Workspace()
  ws.prefs = [:]
  ws.dark = false
  ws.dayTheme = "Coastal Linen"
  ws.updateAppearance()
  let replies = OSAllocatedUnfairLock(initialState: Data())
  let session = InMemoryTerminalSession(
    write: { data in replies.withLock { $0.append(data) } },
    resize: { _ in })
  let state = TerminalViewState(controller: ws.controller)
  state.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
  let window = NSWindow(
    contentRect: CGRect(x: 0, y: 0, width: 600, height: 250), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  let view = NSHostingView(rootView: TerminalSurfaceView(context: state))
  window.contentView = view
  window.orderBack(nil)
  defer {
    window.orderOut(nil)
    window.close()
  }
  view.layoutSubtreeIfNeeded()
  for _ in 0..<140 {
    if state.surfaceSize != nil { break }
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(state.surfaceSize != nil)
  let attached = try #require(state.attachedPlatformView)
  session.receive("Keep this output")
  func query(_ key: String) -> String { "\u{1b}]\(key);?\u{07}" }
  func response(_ key: String, _ hex: String) -> String {
    let value = Int(hex, radix: 16)!
    let rgb = [16, 8, 0].map { String(format: "%04x", ((value >> $0) & 255) * 257) }
    return "\u{1b}]\(key);rgb:\(rgb.joined(separator: "/"))"
  }
  func xterm(_ index: Int) -> String {
    if index >= 232 {
      return String(repeating: String(format: "%02x", 8 + (index - 232) * 10), count: 3)
    }
    let n = index - 16
    let levels = ["00", "5f", "87", "af", "d7", "ff"]
    return levels[n / 36] + levels[(n / 6) % 6] + levels[n % 6]
  }
  let ask = (0...255).map { query("4;\($0)") }.joined() + query("10") + query("11") + query("12")
  // Ask the running VT directly after each change. A fresh config string alone
  // cannot tell us whether existing panes have dropped the previous palette.
  func check(_ scheme: TerminalSchemes, wide: Bool, extended: Bool) async throws {
    ws.dark = scheme.dark
    ws.prefs["terminal.colors.display_p3"] = String(wide)
    ws.prefs[scheme.dark ? "themes.dark.extended_palette" : "themes.light.extended_palette"] =
      String(extended)
    let item = scheme.definition(wide)
    let context = "\(scheme.name), P3 = \(wide), extended = \(extended)"
    var expected = (0...255).map { index in
      response("4;\(index)", extended || index < 16 ? item.palette[index]! : xterm(index))
    }
    expected.append(response("10", item.foreground))
    expected.append(response("11", item.background))
    expected.append(response("12", try #require(item.cursorColor)))
    let inactive = scheme.dark ? ws.dayTheme : ws.nightTheme
    if extended {
      ws.perform("client.theme.change", ["name": scheme.identifier], fromAPI: true)
    } else {
      let mode = scheme.dark ? "dark" : "light"
      ws.perform("client.setting.themes.\(mode).palette", ["value": scheme.identifier], fromAPI: true)
    }
    try #require(ws.theme == scheme.name)
    #expect((scheme.dark ? ws.dayTheme : ws.nightTheme) == inactive)
    // An attached view can publish a stale system appearance after a
    // manual change. That must not replace the workspace's chosen colors.
    if extended {
      state.adopt(terminalColorScheme: scheme.dark ? .light : .dark)
    }
    // Ghostty applies changes asynchronously. The first read can still
    // contain the previous palette. Poll without applying the settings again.
    for attempt in 0...3 {
      if attempt > 0 { try await Task.sleep(for: .milliseconds(16)) }
      session.receive(ask)
      try #require(session.waitForPendingOutput())
      for _ in 0..<100 {
        if replies.withLock({ $0.contains(Data("\u{1b}]12;rgb:".utf8)) }) { break }
        try await Task.sleep(for: .milliseconds(3))
      }
      let received = replies.withLock { data in
        defer { data.removeAll(keepingCapacity: true) }
        return String(decoding: data, as: UTF8.self).split(separator: "\u{07}").map(String.init)
      }
      try #require(received.count == 259, "\(context) returned \(received.count) replies")
      if received == expected {
        if attempt != 0 { print("Palette changed on retry", attempt, context) }
        return
      }
      if attempt == 3, let mismatch = zip(received, expected).first(where: { $0 != $1 }) {
        Issue.record(
          "\(context) returned \(mismatch.0.debugDescription), expected \(mismatch.1.debugDescription)"
        )
      }
    }
  }
  for scheme in TerminalSchemes.all {
    for wide in [false, true] {
      try await check(scheme, wide: wide, extended: true)
      try await check(scheme, wide: wide, extended: false)
    }
  }
  #expect(state.attachedPlatformView === attached)
  #expect(session.readViewportText()?.contains("Keep this output") == true)
}
