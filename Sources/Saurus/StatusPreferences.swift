import SwiftUI

let programStates = ["working", "blocked", "error", "done"]
let statusSounds = [
  "attention": "Pop", "warning": "Basso", "error": "Funk", "success": "Glass", "ready": "Hero",
  "loading": "Tink", "tap": "Morse",
]

extension Workspace {
  var keepsEmptySession: Bool { option("interface.tab_closing.last_tab") == "keep_session" }
  var layoutAnimation: Animation? {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return nil }
    switch option("interface.animation.style") {
    case "off": return nil
    case "snappy": return .snappy(duration: 0.15)
    default: return .easeInOut(duration: 0.20)
    }
  }
  func performSidebarToggle(_ name: String) -> Bool? {
    guard name == "client.sidebar.toggle" else { return nil }
    guard !horizontal, !isQuick else { return false }
    showSidebar(!sidebar)
    return true
  }
  func showSidebar(_ show: Bool) {
    if !show { cancelSidebarDrag?() }
    if !show && filtering { endTabFilter() }
    guard sidebar != show else {
      resetSidebarPreview()
      return
    }
    if !enabled("interface.window.window_width"), let window,
      let bounds = window.screen?.visibleFrame, !window.styleMask.contains(.fullScreen)
    {
      var frame = window.frame
      let delta =
        max(
          window.minSize.width, max(650, min(bounds.width, frame.width + (show ? width : -width))))
        - frame.width
      frame.size.width += delta
      frame.origin.x = min(
        bounds.maxX - frame.width, max(bounds.minX, frame.minX - (sidebarOnRight ? 0 : delta)))
      window.setFrame(frame, display: true, animate: layoutAnimation != nil)
    }
    withAnimation(layoutAnimation) {
      sidebarPreview = nil
      sidebar = show
    }
  }
  func statusOption(_ state: String, _ key: String) -> String {
    if let saved = prefs["status.\(state).\(key)"] { return saved }
    if key == "sound_name" {
      return ["error": "error", "working": "loading", "done": "success"][state] ?? "attention"
    }
    if key == "dock_badge" { return String(["error", "blocked", "done"].contains(state)) }
    if key == "sound" { return String(state == "done") }
    if key == "notifications" { return String(state != "working") }
    return "true"
  }
  func statusEnabled(_ state: String, _ key: String = "enabled") -> Bool {
    guard programStates.contains(state) else { return key == "tabs" }
    return statusOption(state, "enabled") == "true" && statusOption(state, key) == "true"
  }
  func setActivity(_ state: String, _ args: Object) {
    guard programStates.contains(state) else { return }
    let prefix = "status.\(state)."
    if args.isEmpty { prefs[prefix + "enabled"] = String(!statusEnabled(state)) }
    if let flag = args["value"] as? Bool { prefs[prefix + "enabled"] = String(flag) }
    for key in ["dock_badge", "notifications", "sound", "tabs"] {
      if let flag = args[key] as? Bool { prefs[prefix + key] = String(flag) }
    }
    if let sound = args["sound_name"] as? String, statusSounds[sound] != nil {
      prefs[prefix + "sound_name"] = sound
    }
    UserDefaults.standard.set(prefs, forKey: "preferences")
    // Any connected window can be chosen to present the next completion.
    AppPresence.shared.sync(self, key: "notifications.activity.status_" + state)
    updateBadge()
  }
}

struct StatusPreferences: View {
  @ObservedObject var ws: Workspace
  func flag(_ name: String, _ key: String) -> Binding<Bool> {
    Binding(
      get: { ws.statusOption(name, key) == "true" },
      set: { ws.setActivity(name, [key == "enabled" ? "value" : key: $0]) })
  }
  var body: some View {
    Section("Program activity") {
      ForEach(preferences.filter { $0.id.hasPrefix("notifications.activity.") }) { item in
        PreferenceRow(ws: ws, item: item)
        if item.id == "notifications.activity.idle_in_activity" {
          PreferenceRow(ws: ws, item: .animateBlocked)
        }
      }
      ForEach(programStates, id: \.self) { name in
        DisclosureGroup {
          Group {
            Toggle("Show in tabs", isOn: flag(name, "tabs"))
            Toggle("Count in Dock badge", isOn: flag(name, "dock_badge"))
            Toggle("System notification", isOn: flag(name, "notifications"))
            Toggle("Play sound", isOn: flag(name, "sound"))
            HStack {
              Picker(
                "Sound",
                selection: Binding(
                  get: { ws.statusOption(name, "sound_name") },
                  set: { ws.setActivity(name, ["sound_name": $0]) })
              ) {
                ForEach(statusSounds.keys.sorted(), id: \.self) { key in
                  Text(key.capitalized).tag(key)
                }
              }
              Button {
                ws.playStatusSound(name)
              } label: {
                Image(systemName: "speaker.wave.2")
              }.help("Preview sound").accessibilityLabel("Preview \(name) sound")
            }
          }.disabled(!ws.statusEnabled(name))
        } label: {
          Toggle(name.capitalized, isOn: flag(name, "enabled"))
        }
      }
    }
  }
}
