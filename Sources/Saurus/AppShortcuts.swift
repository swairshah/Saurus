import AppIntents
import Foundation
import UniformTypeIdentifiers

// Keep Shortcuts values independent of live windows. Resolve the saved
// identifier each time an intent runs, including after a Lua reload.
struct SaurusSessionEntity: AppEntity {
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Saurus Session"
  static var defaultQuery = SaurusSessionQuery()
  let id: String
  @Property(title: "Name") var name: String
  @Property(title: "Host Name") var hostName: String
  @Property(title: "Remote") var isRemote: Bool

  init(_ value: SaurusScriptSession) {
    id = value.uniqueID
    name = value.name
    hostName = value.hostName
    isRemote = value.isRemote
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(hostName)", image: .init(systemName: "rectangle.stack"))
  }
}

struct SaurusHostEntity: AppEntity {
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Saurus Host"
  static var defaultQuery = SaurusHostQuery()
  let id: String
  @Property(title: "Name") var name: String
  @Property(title: "Connected") var isConnected: Bool

  @MainActor init(_ host: Host) {
    id = host.id
    name = host.label
    isConnected = host.connected
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(
      title: "\(name)", subtitle: isConnected ? "Connected" : "Offline",
      image: .init(systemName: "desktopcomputer"))
  }
}

struct SaurusActionEntity: AppEntity {
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Saurus Action"
  static var defaultQuery = SaurusActionQuery()
  let id: String
  @Property(title: "Title") var title: String
  @Property(title: "Category") var category: String

  init(_ action: SaurusScriptAction) {
    id = action.uniqueID
    title = action.name
    category = action.category
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)", subtitle: "\(category)", image: .init(systemName: "command"))
  }
}

private func ordered<T: AppEntity>(_ ids: [String], in rows: [T]) -> [T] where T.ID == String {
  ids.compactMap { id in rows.first { $0.id == id } }
}

struct SaurusSessionQuery: EntityStringQuery {
  @MainActor func suggestedEntities() async throws -> [SaurusSessionEntity] {
    MacAutomation.current?.sessions.map(SaurusSessionEntity.init) ?? []
  }
  func entities(for identifiers: [String]) async throws -> [SaurusSessionEntity] {
    try await ordered(identifiers, in: suggestedEntities())
  }
  func entities(matching string: String) async throws -> [SaurusSessionEntity] {
    try await suggestedEntities().filter {
      string.isEmpty || [$0.name, $0.hostName, $0.id].contains { $0.localizedCaseInsensitiveContains(string) }
    }
  }
}

struct SaurusHostQuery: EntityStringQuery {
  @MainActor func suggestedEntities() async throws -> [SaurusHostEntity] {
    MacAutomation.current?.ws.hosts.map(SaurusHostEntity.init) ?? []
  }
  func entities(for identifiers: [String]) async throws -> [SaurusHostEntity] {
    try await ordered(identifiers, in: suggestedEntities())
  }
  func entities(matching string: String) async throws -> [SaurusHostEntity] {
    try await suggestedEntities().filter {
      string.isEmpty || $0.name.localizedCaseInsensitiveContains(string) || $0.id == string
    }
  }
}

struct SaurusActionQuery: EntityStringQuery {
  @MainActor func suggestedEntities() async throws -> [SaurusActionEntity] {
    MacAutomation.current?.actions.map(SaurusActionEntity.init) ?? []
  }
  func entities(for identifiers: [String]) async throws -> [SaurusActionEntity] {
    try await ordered(identifiers, in: suggestedEntities())
  }
  func entities(matching string: String) async throws -> [SaurusActionEntity] {
    try await suggestedEntities().filter {
      string.isEmpty || [$0.title, $0.category, $0.id].contains { $0.localizedCaseInsensitiveContains(string) }
    }
  }
}

private extension IntentFile {
  func directory() throws -> URL {
    guard let fileURL, fileURL.isFileURL else {
      throw AutomationError("Select a folder on this Mac.")
    }
    return fileURL
  }
}

struct GetSaurusSessionsIntent: AppIntent {
  static var title: LocalizedStringResource = "Get Saurus Sessions"
  static var description = IntentDescription("List the sessions in the last active Saurus window.")
  @Parameter(title: "Only Current Session", default: false) var onlyCurrent: Bool

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[SaurusSessionEntity]> {
    let app = try await MacAutomation.ready()
    let rows = onlyCurrent ? [app.currentSession].compactMap { $0 } : app.sessions
    return .result(value: rows.map(SaurusSessionEntity.init))
  }
}

struct NewSaurusSessionIntent: AppIntent {
  static var title: LocalizedStringResource = "New Saurus Session"
  static var description = IntentDescription("Start a session on this Mac or a connected host.")
  static var openAppWhenRun: Bool = true
  @Parameter(title: "Name") var name: String?
  @Parameter(title: "Host") var host: SaurusHostEntity?
  @Parameter(title: "Folder", supportedContentTypes: [.folder]) var folder: IntentFile?
  @Parameter(
    title: "Command",
    inputOptions: .init(
      keyboardType: .default, capitalizationType: .none, multiline: true, autocorrect: false,
      smartQuotes: false, smartDashes: false))
  var command: String?

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<SaurusSessionEntity> {
    let app = try await MacAutomation.ready()
    let session = try await app.newSession(
      name: name, host: host.map { MacAutomation.ID(value: $0.id) },
      folder: folder?.directory(), command: command)
    return .result(value: SaurusSessionEntity(session))
  }
}

struct OpenSaurusSessionIntent: AppIntent {
  static var title: LocalizedStringResource = "Open Saurus Session"
  static var description = IntentDescription("Switch to a running session.")
  static var openAppWhenRun: Bool = true
  @Parameter(title: "Session") var session: SaurusSessionEntity

  @MainActor func perform() async throws -> some IntentResult {
    try await MacAutomation.ready().show(MacAutomation.ID(value: session.id))
    return .result()
  }
}

struct RunSaurusCommandIntent: AppIntent {
  static var title: LocalizedStringResource = "Run Command in Saurus"
  static var description = IntentDescription("Run a shell command in a new tab and keep its output visible.")
  static var openAppWhenRun: Bool = true
  @Parameter(
    title: "Command",
    inputOptions: .init(
      keyboardType: .default, capitalizationType: .none, multiline: true, autocorrect: false,
      smartQuotes: false, smartDashes: false))
  var command: String
  @Parameter(title: "Folder", supportedContentTypes: [.folder]) var folder: IntentFile?
  @Parameter(title: "Session") var session: SaurusSessionEntity?

  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<SaurusSessionEntity> {
    let app = try await MacAutomation.ready()
    let target = try await app.run(
      command, in: session.map { MacAutomation.ID(value: $0.id) }, at: folder?.directory())
    return .result(value: SaurusSessionEntity(target))
  }
}

struct RunSaurusActionIntent: AppIntent {
  static var title: LocalizedStringResource = "Run Saurus Action"
  static var description = IntentDescription("Run a built-in or Lua action that takes no arguments.")
  static var openAppWhenRun: Bool = true
  @Parameter(title: "Action") var action: SaurusActionEntity

  @MainActor func perform() async throws -> some IntentResult {
    try await MacAutomation.ready().perform(MacAutomation.ID(value: action.id))
    return .result()
  }
}

struct OpenFoldersInSaurusIntent: AppIntent {
  static var title: LocalizedStringResource = "Open Folders in Saurus"
  static var description = IntentDescription("Open a local terminal tab for each folder.")
  static var openAppWhenRun: Bool = true
  @Parameter(title: "Folders", supportedContentTypes: [.folder]) var folders: [IntentFile]

  @MainActor func perform() async throws -> some IntentResult {
    let app = try await MacAutomation.ready()
    let urls = try AppDelegate.containingFolders(folders.map { try $0.directory() })
    try await app.openFolders(urls, newSessions: false)
    return .result()
  }
}

struct SaurusShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: RunSaurusCommandIntent(),
      phrases: ["Run a command in \(.applicationName)", "Run in \(.applicationName)"],
      shortTitle: "Run Command", systemImageName: "terminal")
    AppShortcut(
      intent: NewSaurusSessionIntent(),
      phrases: ["New \(.applicationName) session", "Start a \(.applicationName) session"],
      shortTitle: "New Session", systemImageName: "plus.rectangle.on.rectangle")
    AppShortcut(
      intent: OpenSaurusSessionIntent(),
      phrases: ["Open a \(.applicationName) session", "Switch \(.applicationName) session"],
      shortTitle: "Open Session", systemImageName: "rectangle.stack")
    AppShortcut(
      intent: RunSaurusActionIntent(),
      phrases: ["Run a \(.applicationName) action", "Do something in \(.applicationName)"],
      shortTitle: "Run Action", systemImageName: "command")
  }
}
