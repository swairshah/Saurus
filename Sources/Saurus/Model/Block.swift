import Foundation

struct Block: Identifiable {
  let id, session, window, program, title, label, cwd, state, message: String
  let app, iconName: String
  let foregroundPID, statusPID: Int
  let programTitle: Bool
  let progress: Int?
  let statusCount: Int
  let statusTitle: String
  let statusUpdatedAt: Date?
  let workStarted: String
  let statusRows: [Object]
  let metadataPending: Bool
  let onboarding, plugin: Bool
  let creator, flavor: String
  let methods: [String]
  let step: String
  let exited: Bool
  let exitCode: Int
  var methodSymbol: String {
    switch flavor {
    case "com.superlogical.fs.fs": "folder"
    case "com.superlogical.audio.microphone": "mic"
    case "com.superlogical.audio.speaker": "speaker.wave.2"
    case "com.superlogical.tunnel.listen", "com.superlogical.tunnel.dial": "arrow.left.arrow.right"
    default: "puzzlepiece.extension"
    }
  }
  var name: String { label.nonempty ?? automaticName }
  var automaticName: String {
    if programTitle { return title }
    if !title.isEmpty && !title.hasPrefix("~") && !title.hasPrefix("/") && !title.contains("@") {
      return title
    }
    return program
  }
  // A terminal's pane label is independent of the tab. Built-in and
  // plugin panes may only have a label to identify them.
  var tabLabel: String? {
    (plugin || onboarding || automaticName.isEmpty) ? label.nonempty : nil
  }
  init(_ o: Object) {
    id = o.text("block_id")
    creator = o.text("creator_name")
    onboarding = creator == "com.superlogical.onboarding"
    // Only a shell has a terminal data channel. Built-in services also
    // expose a method schema and can occupy a split or a floating pane.
    plugin = !creator.isEmpty && !onboarding && creator != "com.superlogical.terminal"
    flavor = o.text("flavor")
    methods = o["plugin_methods"] as? [String] ?? []
    step = o.text("step")
    session = o.text("session_id")
    window = o.text("window_id")
    progress = o["progress"] as? Int
    statusCount = o["status_count"] as? Int ?? 0
    statusTitle = o.text("status_title")
    statusUpdatedAt = o.text("status_updated_at").nonempty.flatMap(serverDate)
    workStarted = o.text("work_started")
    statusRows = o.rows("status_rows")
    metadataPending = o["metadata_pending"] as? Bool == true
    app = o.text("app")
    let identity = ProgramArtwork.identity(o)
    program = identity.program
    iconName = identity.icon
    foregroundPID = o.object("foreground")["pid"] as? Int ?? o["pid"] as? Int ?? 0
    statusPID = o["status_pid"] as? Int ?? 0
    title = identity.title
    programTitle = TerminalTitle.isProgramTitle(o, displayed: identity.title)
    let rawLabel = o.text("label")
    let isShell = creator == "com.superlogical.terminal" && rawLabel == "shell"
    label = isShell || rawLabel == "Block \(id.suffix(8))" ? "" : rawLabel
    cwd = o.text("cwd")
    state = o.text("state")
    message = o.text("message")
    exited = o["exited"] as? Bool ?? false
    exitCode = o["exit_code"] as? Int ?? 0
  }
}
