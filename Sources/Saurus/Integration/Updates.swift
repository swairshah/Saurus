import AppKit
import Sparkle
import SwiftUI

@MainActor final class Updates: NSObject, ObservableObject {
  static let shared = Updates()
  nonisolated static let actions: [Command] = [
    Command("client.update.accept", "Install Update", "shift+cmd+u", "arrow.down.circle"),
    Command("client.update.accept_when_idle", "Relaunch when Idle", "alt+shift+cmd+u", "moon"),
    Command("client.update.check", "Check for Updates in Background", "", "arrow.clockwise"),
    Command("client.update.status", "Report Update Status", "", "info.circle"),
    Command(
      "client.update.install", "Install Update and Relaunch", "", "arrow.triangle.2.circlepath"),
    Command("client.update.set_automation", "Set Update Automation", "", "switch.2"),
    Command(
      "client.update.set_channel", "Set Update Channel", "", "point.3.connected.trianglepath.dotted"
    ),
  ]

  @Published private(set) var phase = UpdatePhase.idle
  @Published private(set) var message = ""
  @Published private(set) var version = ""
  @Published private(set) var build = ""
  @Published private(set) var progress: Double?
  @Published private(set) var channel: ReleaseChannel
  @Published private(set) var automation: UpdateAutomation
  @Published private(set) var frequency: CheckFrequency
  @Published private(set) var checked: Date?
  @Published private(set) var intent = UpdateIntent.offer
  private let defaults: UserDefaults
  private var timer: Timer?
  private var hiddenSince: Date?
  private var address: String?
  private var local: LocalUpdateFeed?
  private var expected: UInt64 = 0
  private var received: UInt64 = 0
  @Published private var cancel: (() -> Void)?
  var canCancel: Bool { cancel != nil && (phase == .checking || phase == .downloading) }
  func cancelTransfer() {
    guard canCancel, let stop = cancel else { return }
    cancel = nil
    stop()
  }
  private var choose: ((SPUUserUpdateChoice) -> Void)?
  private var callbacks = [(Object) -> Void]()
  private var engine: SPUUpdater?
  private var reminder = false
  var installed: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
  }
  var installedBuild: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "" }
  var remoteFeed: String? { Bundle.main.infoDictionary?["SUFeedURL"] as? String }
  var folder: URL {
    if let path = defaults.string(forKey: "updateFolder") {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    return Bundle.main.bundleURL.deletingLastPathComponent()
  }
  var headline: String {
    switch phase {
    case .current: "Saurus is up to date"
    case .available: "Saurus \(version) is available"
    case .checking: "Checking for updates…"
    case .downloading: "Downloading Saurus \(version)…"
    case .preparing: "Preparing Saurus \(version)…"
    case .installing: "Installing Saurus \(version)…"
    case .ready: intent == .whenIdle ? "Will relaunch when idle" : "Saurus \(version) is ready"
    case .failed: "Update unavailable"
    case .idle: "Saurus \(installed)"
    }
  }
  var status: Object {
    var s: Object = [
      "version": installed, "build": installedBuild, "state": phase.rawValue,
      "channel": channel.rawValue, "automation": automation.rawValue,
      "check_frequency": frequency.rawValue, "automatic_checks": frequency != .manual,
      "automatic_downloads": automation != .notify, "automatic_install": automation == .install,
      "feed": remoteFeed ?? folder.appendingPathComponent("appcast.xml").absoluteString,
      "relaunch_when_idle": intent == .whenIdle
        && [.ready, .preparing, .downloading].contains(phase),
    ]
    if let checked { s["last_checked"] = ISO8601DateFormatter().string(from: checked) }
    if let progress { s["progress"] = progress }
    if !version.isEmpty { s["update"] = ["version": version, "build": build] }
    if !message.isEmpty { s["error"] = message }
    return s
  }
  init(_ prefs: UserDefaults = .standard) {
    defaults = prefs
    let release = Bundle.main.infoDictionary?["SaurusReleaseChannel"] as? String
    channel =
      ReleaseChannel(rawValue: prefs.string(forKey: "updateChannel") ?? release ?? "") ?? .stable
    automation =
      UpdateAutomation(rawValue: prefs.string(forKey: "updateAutomation") ?? "") ?? .notify
    frequency = CheckFrequency(rawValue: prefs.string(forKey: "updateFrequency") ?? "") ?? .hour
    checked = prefs.object(forKey: "updateChecked") as? Date
    super.init()
  }
  func launch() {
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.schedule() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.schedule() }
  }
  private func schedule() {
    guard phase.canChangeChannel, phase != .available, frequency.due(last: checked, now: Date())
    else { return }
    guard
      remoteFeed != nil
        || FileManager.default.fileExists(atPath: folder.appendingPathComponent("appcast.xml").path)
    else { return }
    start(.init(automation), notify: true)
  }
  func setFrequency(_ value: CheckFrequency) {
    frequency = value
    defaults.set(value.rawValue, forKey: "updateFrequency")
  }
  func setAutomation(_ value: UpdateAutomation) {
    automation = value
    defaults.set(value.rawValue, forKey: "updateAutomation")
    if phase == .ready || phase == .available || phase == .downloading || phase == .preparing {
      if intent != .now { advance(.init(value)) }
    }
  }
  private func resetFeed() {
    let callback = choose
    choose = nil
    callback?(.dismiss)
    local?.close()
    local = nil
    address = nil
    version = ""
    build = ""
    message = ""
    checked = nil
    defaults.removeObject(forKey: "updateChecked")
    phase = .idle
  }
  @discardableResult func setChannel(_ value: ReleaseChannel) -> Bool {
    if value == channel { return true }
    guard phase.canChangeChannel else { return false }
    resetFeed()
    channel = value
    defaults.set(value.rawValue, forKey: "updateChannel")
    return true
  }
  func selectFolder() {
    guard phase.canChangeChannel, remoteFeed == nil else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.prompt = "Choose Update Folder"
    panel.directoryURL = folder
    guard panel.runModal() == .OK, let dir = panel.url else { return }
    resetFeed()
    defaults.set(dir.path, forKey: "updateFolder")
  }
  func accept() {
    switch phase {
    case .ready: advance(.now)
    case .available: advance(.download)
    default: start(.offer)
    }
  }
  func install(whenIdle: Bool) {
    let goal: UpdateIntent = whenIdle ? .whenIdle : .now
    if phase == .failed || phase == .idle || phase == .current {
      start(goal)
    } else if phase != .installing {
      advance(goal)
    }
  }
  func stopWaiting() {
    if intent == .whenIdle {
      intent = .download
      hiddenSince = nil
    }
  }
  func check(reply: ((Object) -> Void)? = nil) {
    if let reply {
      if phase == .checking || phase.canChangeChannel && phase != .available {
        callbacks.append(reply)
      } else {
        reply(status)
        return
      }
    }
    start(.init(automation))
  }
  private func finishCheck() {
    let answers = callbacks
    callbacks = []
    let data = status
    for answer in answers { answer(data) }
  }
  private func start(_ goal: UpdateIntent, notify: Bool = false) {
    guard phase.canChangeChannel, phase != .available else { return }
    reminder = notify
    message = ""
    version = ""
    build = ""
    progress = nil
    intent = goal
    phase = .checking
    checked = Date()
    defaults.set(checked, forKey: "updateChecked")
    Task {
      do {
        if let remoteFeed {
          address = remoteFeed
        } else {
          let source = LocalUpdateFeed()
          local = source
          address = try await source.open(
            folder,
            executable: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/saurus"))
        }
        if engine == nil {
          let updater = SPUUpdater(
            hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
          try updater.start()
          engine = updater
        }
        guard let engine, engine.canCheckForUpdates, !engine.sessionInProgress else {
          throw NSError(
            domain: "Saurus", code: 2,
            userInfo: [
              NSLocalizedDescriptionKey: "A previous check is finishing. Try again in a moment."
            ])
        }
        engine.checkForUpdates()
      } catch { fail(error) }
    }
  }
  private func fail(_ error: Error) {
    phase = .failed
    message = error.localizedDescription
    if let cause = (error as NSError).localizedFailureReason, !message.contains(cause) {
      message += " " + cause
    }
    endSession()
    finishCheck()
  }
  private func endSession() {
    choose = nil
    cancel = nil
    progress = nil
    local?.close()
    local = nil
  }
  private func advance(_ next: UpdateIntent) {
    intent = next
    if phase == .ready && next == .whenIdle {
      hiddenSince = nil
      monitorVisibility()
      return
    }
    guard let reply = choose else { return }
    if phase == .available && next != .offer {
      choose = nil
      phase = .downloading
      reply(.install)
    } else if phase == .ready && next == .now {
      choose = nil
      phase = .installing
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { reply(.install) }
    }
  }
  private var monitoring = false
  private func monitorVisibility() {
    guard phase == .ready, intent == .whenIdle, !monitoring else { return }
    let visible =
      !NSApp.isHidden
      && NSApp.windows.contains {
        $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
          && ($0.canBecomeMain || $0.canBecomeKey)
      }
    let now = Date()
    hiddenSince = visible ? nil : hiddenSince ?? now
    if intent.shouldInstall(visible: visible, hiddenSince: hiddenSince, now: now) {
      advance(.now)
      return
    }
    monitoring = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      self?.monitoring = false
      self?.monitorVisibility()
    }
  }
}

extension Updates: SPUUpdaterDelegate, SPUUserDriver {
  func feedURLString(for updater: SPUUpdater) -> String? { address }
  func allowedChannels(for updater: SPUUpdater) -> Set<String> { channel.allowed }
  func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem)
    -> Bool
  { false }
  func show(
    _ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void
  ) {
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
  }
  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { cancel = cancellation }
  func showUpdateFound(
    with item: SUAppcastItem, state: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    cancel = nil
    guard !item.isInformationOnlyUpdate else {
      reply(.dismiss)
      fail(
        NSError(
          domain: "Saurus", code: 3,
          userInfo: [
            NSLocalizedDescriptionKey: "This release does not include an installable archive."
          ]))
      return
    }
    version = item.displayVersionString
    build = item.versionString
    phase = .available
    choose = reply
    finishCheck()
    if reminder && intent == .offer { AppPresence.shared.updateNotice(headline) }
    advance(intent)
  }
  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
  func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
    phase = .current
    endSession()
    finishCheck()
    acknowledgement()
  }
  func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    fail(error)
    acknowledgement()
  }
  func showDownloadInitiated(cancellation: @escaping () -> Void) {
    cancel = cancellation
    expected = 0
    received = 0
    phase = .downloading
    progress = nil
  }
  func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { expected = length }
  func showDownloadDidReceiveData(ofLength length: UInt64) {
    received &+= length
    if expected > 0 { progress = min(1, Double(received) / Double(expected)) }
  }
  func showDownloadDidStartExtractingUpdate() {
    cancel = nil
    phase = .preparing
    progress = 0
  }
  func showExtractionReceivedProgress(_ n: Double) { progress = min(1, max(0, n)) }
  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    endSession()
    phase = .ready
    choose = reply
    if reminder && intent == .download { AppPresence.shared.updateNotice(headline) }
    advance(intent)
  }
  func showInstallingUpdate(
    withApplicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void
  ) {
    phase = .installing
  }
  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
    endSession()
    acknowledgement()
  }
  func dismissUpdateInstallation() {
    if phase == .checking || phase == .downloading || phase == .preparing {
      phase = .idle
      endSession()
      finishCheck()
    }
  }
}
