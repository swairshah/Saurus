import Foundation
import Testing

@testable import Saurus

@Test func scheduleAndReleaseChannels() {
  #expect(ReleaseChannel.stable.allowed.isEmpty)
  #expect(ReleaseChannel.preview.allowed == ["preview"])
  #expect(ReleaseChannel.snapshot.allowed == ["preview", "snapshot"])
  let now = Date(timeIntervalSince1970: 1_000_000)
  #expect(!CheckFrequency.manual.due(last: nil, now: now))
  for (period, seconds) in [(CheckFrequency.hour, 3600.0), (.day, 86400), (.week, 604800)] {
    #expect(period.due(last: nil, now: now))
    #expect(period.due(last: now.addingTimeInterval(-seconds), now: now))
    #expect(!period.due(last: now.addingTimeInterval(1 - seconds), now: now))
    #expect(period.due(last: now.addingTimeInterval(10), now: now))
  }
}

@Test func idleUpdateRequiresContinuousInvisibility() {
  let now = Date()
  #expect(UpdateIntent(.notify) == .offer)
  #expect(UpdateIntent(.download) == .download)
  #expect(UpdateIntent(.install) == .whenIdle)
  let hidden = now.addingTimeInterval(-4)
  #expect(!UpdateIntent.whenIdle.shouldInstall(visible: true, hiddenSince: hidden, now: now))
  #expect(!UpdateIntent.whenIdle.shouldInstall(visible: false, hiddenSince: now, now: now))
  #expect(!UpdateIntent.whenIdle.shouldInstall(visible: false, hiddenSince: nil, now: now))
  #expect(UpdateIntent.whenIdle.shouldInstall(visible: false, hiddenSince: hidden, now: now))
  #expect(!UpdateIntent.download.shouldInstall(visible: false, hiddenSince: hidden, now: now))
  #expect(UpdateIntent.now.shouldInstall(visible: true, hiddenSince: nil, now: now))
  for phase in [UpdatePhase.checking, .downloading, .preparing, .ready, .installing] {
    #expect(!phase.canChangeChannel)
  }
}

@Test @MainActor func updateSettingsAndDiscovery() throws {
  let suite = "local.saurus.update-test." + UUID().uuidString
  let prefs = try #require(UserDefaults(suiteName: suite))
  defer { prefs.removePersistentDomain(forName: suite) }
  prefs.set(Date(), forKey: "updateChecked")
  let model = Updates(prefs)
  #expect(model.checked != nil)
  #expect(model.setChannel(.snapshot))
  #expect(model.checked == nil)
  model.setAutomation(.install)
  model.setFrequency(.manual)
  let snapshot = Updates(prefs).status
  #expect(snapshot.text("channel") == "snapshot")
  #expect(snapshot.text("check_frequency") == "manual")
  #expect(snapshot["automatic_checks"] as? Bool == false)
  #expect(snapshot["automatic_install"] as? Bool == true)
  #expect(snapshot["automatic_downloads"] as? Bool == true)
  let ids = Workspace.offeredActions.compactMap { $0["name"] }.filter {
    $0.hasPrefix("client.update.")
  }
  #expect(ids.count == 7)
  #expect(ClientActions.accepts("client.update.set_channel", ["channel": "stable"]))
  #expect(ClientActions.accepts("client.update.set_automation", ["level": "download"]))
  #expect(!ClientActions.accepts("client.update.set_channel", [:]))
  #expect(!ClientActions.accepts("client.update.set_automation", ["level": "unknown"]))
}
