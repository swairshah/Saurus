import SwiftUI

enum LocalServer: String, Sendable {
  case saurus, rex
  var title: String { self == .rex ? "Rex Server" : "Saurus Server" }
  var address: String { self == .rex ? HostEndpoint.localRex : "" }
}

enum LocalServerChoice: String, CaseIterable {
  case saurus, automatic, rex
  static let key = "localServerChoice"
  var title: String {
    switch self {
    case .saurus: "Saurus Server"
    case .automatic: "Automatic"
    case .rex: "Rex Server"
    }
  }

  var detail: String {
    switch self {
    case .saurus: "Start Saurus Server if needed."
    case .automatic:
      "At launch, use Rex Server if it’s running on this Mac. Otherwise use Saurus Server."
    case .rex: "If Rex Server is offline, start it in Rex. Saurus will wait for it."
    }
  }

  func switchMessage(from current: LocalServer) -> String? {
    switch (self, current) {
    case (.rex, .saurus), (.saurus, .rex):
      "Relaunch to use \(title). Existing sessions stay on \(current.title)."
    case (.automatic, _), (.rex, .rex), (.saurus, .saurus):
      nil
    }
  }
}

// Resolve once per app launch. Every window, including Quick Terminal, stays
// on that server even if the connection drops or the preference changes.
struct LocalServerLaunch: Sendable {
  static let current = LocalServerLaunch()
  let overridden: Bool
  let immediate: LocalServer?
  private let probe: Task<LocalServer, Never>?

  init(
    defaults: UserDefaults = .standard,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    path: String = HostEndpoint.localRexPath,
    helper: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus")
  ) {
    let choice =
      defaults.string(forKey: LocalServerChoice.key).flatMap(LocalServerChoice.init) ?? .saurus
    // Custom sockets and isolated development profiles must stay isolated.
    let socket = environment["SAURUS_SOCKET"]?.nonempty
    overridden = socket != nil || environment["SAURUS_HOME"]?.nonempty != nil
    if overridden {
      immediate = socket == path ? .rex : .saurus
    } else if choice == .automatic && Self.privateSocket(path) {
      immediate = nil
      probe = Task.detached(priority: .userInitiated) {
        Self.responds(path: path, helper: helper) ? .rex : .saurus
      }
      return
    } else {
      immediate = choice == .rex ? .rex : .saurus
    }
    probe = nil
  }

  var result: LocalServer {
    get async {
      if let immediate { return immediate }
      return await probe?.value ?? .saurus
    }
  }

  static func privateSocket(_ path: String) -> Bool {
    guard let file = try? FileManager.default.attributesOfItem(atPath: path),
      file[.type] as? FileAttributeType == .typeSocket,
      (file[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
      let permissions = file[.posixPermissions] as? NSNumber
    else { return false }
    return permissions.intValue & 0o077 == 0
  }

  // A stale socket isn't a running server. Ask for the public version without
  // starting a daemon, creating a session, or attaching to any terminal.
  private static func responds(path: String, helper: URL) -> Bool {
    let task = Process()
    task.executableURL = helper
    task.arguments = ["-S", path, "--autostart=false", "api", "call", "server.version", "{}"]
    let output = Pipe()
    task.standardOutput = output
    task.standardInput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return false }
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
      if task.isRunning { task.terminate() }
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0,
      let response = try? JSONSerialization.jsonObject(with: data) as? Object,
      let version = ServerBuild(response), let api = version.api
    else { return false }
    return ServerBuild.included?.api?.overlaps(api) ?? true
  }
}

enum AppRelaunch {
  // Wait for normal termination to release global shortcuts, disconnect the
  // windows and save preferences. Opening too early can just raise this process.
  static func schedule(
    bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment,
    activate: Bool = true
  ) throws {
    guard bundle.bundleURL.pathExtension == "app", let executable = bundle.executableURL,
      FileManager.default.isExecutableFile(atPath: executable.path)
    else { throw CocoaError(.fileNoSuchFile) }

    // Launch Services can supply a different HOME than the calling process.
    // The CLI resolves its socket from HOME, while AppKit uses the CF home.
    var options = [activate ? "-n" : "-ngj"]
    for name in ["HOME", "CFFIXED_USER_HOME", "XDG_CONFIG_HOME", "SAURUS_CONFIG"] {
      if let value = environment[name]?.nonempty {
        options += ["--env", "\(name)=\(value)"]
      }
    }
    let waiter = Process()
    waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
    // Pass the bundle path as an argument, including for copies with spaces
    // in their names. A cancelled quit must not open another copy later.
    waiter.arguments = [
      "-c", """
      parent=$1
      shift
      remaining=150
      while kill -0 "$parent" 2>/dev/null; do
        [ "$remaining" -gt 0 ] || exit 1
        remaining=$((remaining - 1))
        /bin/sleep 0.1
      done
      exec /usr/bin/open "$@"
      """, "saurus-relaunch", String(getpid()),
    ] + options + [bundle.bundleURL.path]
    waiter.standardInput = FileHandle.nullDevice
    waiter.standardOutput = FileHandle.nullDevice
    waiter.standardError = FileHandle.nullDevice
    try waiter.run()
  }
}

struct LocalServerPicker: View {
  @AppStorage(LocalServerChoice.key) private var choice = LocalServerChoice.saurus
  @State private var confirming = false
  @State private var relaunchFailed = false
  let current: LocalServer
  // swift run and its launch check use their own preferences. The regular
  // app has no separate display name and keeps its usual labels.
  var appName =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Saurus"

  var body: some View {
    if LocalServerLaunch.current.overridden {
      Text("This launch of \(appName) uses a custom server location.").foregroundStyle(.secondary)
    } else {
      Picker("Local server at launch", selection: $choice) {
        ForEach(LocalServerChoice.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      if appName != "Saurus" {
        Text("\(appName) saves its server choice separately from Saurus.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let message = choice.switchMessage(from: current) {
        VStack(alignment: .leading, spacing: 8) {
          Text(message).fixedSize(horizontal: false, vertical: true)
          Button("Relaunch \(appName)…") { confirming = true }
            .alert("Relaunch \(appName) to use \(choice.title)?", isPresented: $confirming) {
              Button("Cancel", role: .cancel) {}
              Button("Relaunch \(appName)") {
                do {
                  try AppRelaunch.schedule()
                  NSApp.terminate(nil)
                } catch {
                  relaunchFailed = true
                }
              }
            } message: {
              Text(
                "\(appName) will close all its windows and reopen. Your sessions will keep running on their current servers."
              )
            }
          if relaunchFailed {
            Text("Couldn’t relaunch \(appName). Check that the app is still installed before quitting.")
              .foregroundStyle(.red)
          }
        }
      } else {
        Text(choice.detail).foregroundStyle(.secondary)
      }
    }
  }
}
