import AppKit

// Script references are immutable snapshots keyed to the host, session or
// action ID. Resolve them against the current window again before acting.
class SaurusScriptObject: NSObject {
  @objc let uniqueID: String
  @objc let name: String
  private let collection: String

  init(_ id: String, _ name: String, collection: String) {
    uniqueID = id
    self.name = name
    self.collection = collection
  }

  override var objectSpecifier: NSScriptObjectSpecifier? {
    guard let root = NSClassDescription(for: NSApplication.self) as? NSScriptClassDescription else {
      return nil
    }
    return NSUniqueIDSpecifier(
      containerClassDescription: root, containerSpecifier: nil, key: collection, uniqueID: uniqueID)
  }
}

@objc(SaurusScriptSession)
final class SaurusScriptSession: SaurusScriptObject {
  @objc func handleShowScriptCommand(_ command: NSScriptCommand) -> Any? {
    command.performDefaultImplementation()
  }

  let hostID: String
  @objc let hostName: String
  @objc let isRemote: Bool
  @MainActor init(_ session: Session, _ host: Host, local: Host) {
    hostID = host.id
    hostName = host.label
    isRemote = host !== local
    super.init(session.id, session.label, collection: "scriptSessions")
  }
}

@objc(SaurusScriptHost)
final class SaurusScriptHost: SaurusScriptObject {
  @objc let isConnected: Bool
  @MainActor init(_ host: Host) {
    isConnected = host.connected
    super.init(host.id, host.label, collection: "scriptHosts")
  }
}

@objc(SaurusScriptAction)
final class SaurusScriptAction: SaurusScriptObject {
  @objc func handlePerformScriptCommand(_ command: NSScriptCommand) -> Any? {
    command.performDefaultImplementation()
  }

  enum Source { case client, lua, block }
  let source: Source
  @objc let category: String
  @objc let summary: String
  init(_ id: String, _ row: Object, _ source: Source) {
    self.source = source
    category = row.text("category")
    summary = row.text("description")
    super.init(id, row.text("title"), collection: "scriptActions")
  }
}

extension NSApplication {
  private var automation: MacAutomation? { AppPresence.shared.current.map(MacAutomation.init) }
  @objc var scriptSessions: [SaurusScriptSession] { automation?.sessions ?? [] }
  @objc var scriptCurrentSession: SaurusScriptSession? { automation?.currentSession }
  @objc var scriptHosts: [SaurusScriptHost] {
    automation?.ws.hosts.map(SaurusScriptHost.init) ?? []
  }
  @objc var scriptActions: [SaurusScriptAction] { automation?.actions ?? [] }
}

@objc(SaurusScriptCommand)
final class SaurusScriptCommand: NSScriptCommand {
  private var started = false

  override func performDefaultImplementation() -> Any? {
    // Cocoa calls each matching receiver. Process the entire ordered list
    // once, with a single suspension and a single reply.
    guard !started else { return nil }
    started = true
    // Evaluate references while Cocoa still has the sender's object context.
    // Never treat a failed explicit reference as a missing optional target.
    let args = evaluatedArguments ?? [:]
    guard (arguments ?? [:]).keys.allSatisfy({ args[$0] != nil }) else {
      scriptErrorNumber = -1728
      scriptErrorString = "The requested object is unavailable."
      return nil
    }
    let values: [Any]
    if let specifier = directParameter as? NSScriptObjectSpecifier {
      let result = specifier.objectsByEvaluatingSpecifier
      values = result as? [Any] ?? [result].compactMap { $0 }
    } else {
      values = directParameter as? [Any] ?? [directParameter].compactMap { $0 }
    }
    let event = commandDescription.appleEventCode
    // "ignoring application responses" is fire-and-forget. Suspending
    // that event can manufacture a timeout for a sender inside this app.
    let wantsReply = appleEvent?.attributeDescriptor(forKeyword: 0x72657071)?.booleanValue != false
    if wantsReply { suspendExecution() }
    Task { @MainActor in
      do {
        let app = try await MacAutomation.ready()
        let result: SaurusScriptSession?
        switch event {
        case 0x4E657753: // NewS
          result = try await app.newSession(
            name: args["name"] as? String, host: args["host"], folder: args["folder"],
            command: args["command"] as? String)
        case 0x52756E43: // RunC
          guard let line = values.first as? String else { throw AutomationError("Expected a command line.") }
          result = try await app.run(line, in: args["session"], at: args["folder"])
        case 0x53686F77: // Show
          guard let first = values.first else { throw AutomationError("No matching session.") }
          try app.show(first)
          result = nil
        case 0x50657266: // Perf
          guard !values.isEmpty else { throw AutomationError("No matching action.") }
          for value in values { try await app.perform(value) }
          result = nil
        default: throw AutomationError("Unknown script command.")
        }
        if wantsReply { resumeExecution(withResult: result) }
      } catch {
        guard wantsReply else {
          AppPresence.shared.updateNotice(error.localizedDescription)
          return
        }
        scriptErrorNumber = -10000
        scriptErrorString = error.localizedDescription
        resumeExecution(withResult: nil)
      }
    }
    return nil
  }
}
