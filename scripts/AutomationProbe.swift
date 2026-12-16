// Linked to the SwiftPM testable executable by check_automation.py. All
// Apple events target this probe itself, never an installed application.
import AppKit
import AppIntents
import UniformTypeIdentifiers
@testable import Saurus

@MainActor
final class Probe: NSObject, NSApplicationDelegate {
  let ws = Workspace()
  let services = AppDelegate()

  func application(_ application: NSApplication, open urls: [URL]) {
    services.application(application, open: urls)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    services.installFolderServices()
    ws.start()
    AppPresence.shared.register(ws)
    Task { @MainActor in
      do {
        try await run()
        ws.stop()
        exit(0)
      } catch {
        try? await Task.sleep(for: .seconds(2))
        fputs("Selected \(ws.host.session?.label ?? "?") \(ws.block?.cwd ?? "?") \(ws.local.sessions.flatMap(\.tabs).map { $0.focused?.cwd })\n", stderr)
        fputs("State after command: \(ws.hosts.map { $0.sessions.map(\.label) }) \(ws.notice)\n", stderr)
        fputs("Probe failed: \(error)\n", stderr)
        ws.stop()
        exit(1)
      }
    }
  }

  func wait(_ reason: String, _ check: () -> Bool) async throws {
    for _ in 0..<400 {
      if check() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw AutomationError("\(reason) \(ws.notice) \(ws.local.status)")
  }

  func script(_ body: String) throws -> NSAppleEventDescriptor {
    let code = """
      using terms from application "\(Bundle.main.bundlePath)"
        tell current application
          \(body)
        end tell
      end using terms from
      """
    var error: NSDictionary?
    guard let script = NSAppleScript(source: code) else { throw AutomationError("no source") }
    let result = script.executeAndReturnError(&error)
    if let error { throw AutomationError("\(body) \(error)") }
    return result
  }

  // An in-process Apple event cannot wait for its own suspended reply.
  // Send the actual script and check the next snapshot independently.
  func post(_ command: String) throws {
    _ = try script("""
      ignoring application responses
        \(command)
      end ignoring
      """)
  }

  func run() async throws {
    if let folder = ProcessInfo.processInfo.environment["SAURUS_PROBE_COLD"] {
      try await wait("cold open") {
        guard let cwd = ws.block?.cwd else { return false }
        return ws.host === ws.local && ws.host.session?.tabs.count == 2 &&
          URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path ==
            URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
      }
      try Data("yes".utf8).write(to: URL(fileURLWithPath: folder).appendingPathComponent("opened"))
      return
    }
    try await wait("hosts") { ws.hosts.count == 2 && ws.hosts.allSatisfy(\.connected) }
    let base = ProcessInfo.processInfo.environment["SAURUS_PROBE_FOLDER"]!
    let remote = ProcessInfo.processInfo.environment["SAURUS_PROBE_REMOTE"]!
    fputs("Reading session and action lists\n", stderr)
    let counts = try script("""
      return {count sessions, count hosts, count actions, name of current session, name of host 1, connected of host 2, host name of session 2, remote of session 2, id of action "Record Probe"}
      """)
    fputs("Read \(counts)\n", stderr)
    guard counts.atIndex(1)?.int32Value == 2, counts.atIndex(2)?.int32Value == 2,
      (counts.atIndex(3)?.int32Value ?? 0) > 100, counts.atIndex(4)?.stringValue == "Desk",
      counts.atIndex(6)?.booleanValue == true, counts.atIndex(7)?.stringValue == "Studio",
      counts.atIndex(8)?.booleanValue == true, counts.atIndex(9)?.stringValue == "probe_record"
    else { throw AutomationError("Unexpected list values") }
    try post("new session named \"Script Test\" at \"\(base)\" running \"pwd > first-path && printf first-marker\"")
    try await wait("new session") { ws.host.session?.label == "Script Test" }
    let created = try script("return current session")
    fputs("Current session \(created)\n", stderr)
    guard try script("return id of current session").stringValue == ws.host.session?.id else {
      throw AutomationError("New session is not selected")
    }
    try post("run command \"pwd > second-path && printf second-marker\" in session \"Script Test\"")
    try await wait("run command") { ws.host.session?.tabs.count == 2 }
    try post("new session named \"Remote Test\" on host \"Studio\" at \"\(remote)\" running \"pwd > remote-path && printf remote-marker\"")
    try await wait("remote session") { ws.host.session?.label == "Remote Test" }
    try post("perform action \"Record Probe\"")
    try await wait("Lua action") { FileManager.default.fileExists(atPath: ProcessInfo.processInfo.environment["HOME"]! + "/context") }
    guard try script("return host name of current session").stringValue == "Studio" else {
      throw AutomationError("Remote session is not selected")
    }
    let sidebar = ws.sidebar
    try post("perform \"client.sidebar.toggle\"")
    try await wait("perform by ID") { ws.sidebar != sidebar }
    try post("show session \"Desk\"")
    try await wait("show") { ws.host.session?.label == "Desk" }
    try post("show \"Remote Test\"")
    try await wait("show by name") { ws.host !== ws.local }
    let first = URL(fileURLWithPath: base)
    let second = first.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    guard board.writeObjects([first as NSURL, second as NSURL]) else {
      throw AutomationError("Cannot write folder URLs")
    }
    var message: NSString?
    services.newTabAtFolder(board, userData: nil, error: &message)
    if let message { throw AutomationError(message as String) }
    try await wait("tab service") {
      ws.host === ws.local && ws.host.session?.label == "Desk" && ws.host.session?.tabs.count == 3
    }
    let count = ws.local.sessions.count
    services.newSessionAtFolder(board, userData: nil, error: &message)
    if let message { throw AutomationError(message as String) }
    try await wait("session service") { ws.local.sessions.count == count + 2 }
    let paths = ws.local.sessions.suffix(2).compactMap { $0.tab?.focused?.cwd }
      .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    guard paths == [first, second].map({ $0.resolvingSymlinksInPath().path }) else {
      throw AutomationError("Wrong paths \(paths)")
    }
    try post("open POSIX file \"\(base)\"")
    try await wait("open directory") { ws.local.session?.tabs.count == 2 }
    guard let cwd = ws.local.block?.cwd,
      URL(fileURLWithPath: cwd).resolvingSymlinksInPath() == first.resolvingSymlinksInPath()
    else { throw AutomationError("Open folder selected the wrong directory") }
    fputs("Both folder services opened two directories on the Mac.\n", stderr)
    try await shortcuts(first, second)
  }

  func shortcuts(_ first: URL, _ second: URL) async throws {
    let get = GetSaurusSessionsIntent()
    get.onlyCurrent = false
    guard let sessions = try await get.perform().value,
      sessions.count == MacAutomation(ws: ws).sessions.count,
      let desk = sessions.first(where: { $0.name == "Desk" }),
      let studio = try await SaurusHostQuery().entities(matching: "stu").first, studio.isConnected,
      let record = try await SaurusActionQuery().entities(matching: "Record Shortcut").first
    else { throw AutomationError("Missing Shortcuts results") }

    let create = NewSaurusSessionIntent()
    create.name = "Shortcut Test"
    create.host = studio
    create.folder = nil
    create.command = "printf shortcut-one"
    guard let target = try await create.perform().value, target.isRemote, target.hostName == "Studio",
      target.name == "Shortcut Test"
    else { throw AutomationError("New Session returned the wrong host") }

    let command = RunSaurusCommandIntent()
    command.session = target
    command.command = "printf '%s' 'shortcut-two'\nprintf ' --ok'"
    command.folder = nil
    guard try await command.perform().value?.id == target.id,
      ws.host.session?.tabs.count == 2
    else { throw AutomationError("Command went to the wrong session") }
    let action = RunSaurusActionIntent()
    action.action = record
    _ = try await action.perform()
    get.onlyCurrent = true
    guard try await get.perform().value?.map(\.id) == [target.id],
      try await SaurusSessionQuery().entities(for: [target.id, "missing", desk.id]).map(\.id) == [target.id, desk.id]
    else { throw AutomationError("Session query lost the current selection or order") }

    let tabs = ws.local.session?.tabs.count ?? 0
    let open = OpenFoldersInSaurusIntent()
    open.folders = [first, second].map { IntentFile(fileURL: $0, type: .folder) }
    _ = try await open.perform()
    guard ws.host === ws.local, ws.local.session?.tabs.count == tabs + 2 else {
      throw AutomationError("Shortcuts folders went to the wrong host")
    }
    let show = OpenSaurusSessionIntent()
    show.session = desk
    _ = try await show.perform()
    guard ws.host.session?.id == desk.id else { throw AutomationError("Open Session failed") }
    fputs("All six Shortcuts actions and three queries passed.\n", stderr)
  }
}

@main
struct ProbeEntry {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let delegate = Probe()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}
