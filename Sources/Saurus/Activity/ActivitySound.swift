import AppKit

@MainActor
enum ActivitySound {
  static let success = Bundle.module.url(forResource: "Success", withExtension: "wav")
    .flatMap { NSSound(contentsOf: $0, byReference: false) }

  static func play(_ name: String, volume: Float) {
    let bundled = name == "success" ? success : nil
    guard volume > 0,
      let sound = bundled ?? NSSound(named: NSSound.Name(statusSounds[name] ?? "Pop"))
    else { return }
    if sound.isPlaying { sound.stop() }
    sound.volume = min(1, volume)
    sound.play()
  }
}

extension Workspace {
  func playStatusSound(_ state: String) {
    playActivitySound(
      statusOption(state, "sound_name"), Float(metric("notifications.activity.sound_volume") / 100))
  }
}
