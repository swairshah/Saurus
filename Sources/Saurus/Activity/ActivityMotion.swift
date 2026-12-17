import SwiftUI

extension Block {
  var needsAttention: Bool { state == "blocked" || state == "error" }
}

extension Preference {
  // The Mac client has this switch in Settings but does not offer it as
  // a remote action. Turning it off leaves the status badge in place.
  static let animateBlocked = Preference(
    "notifications.activity.animate_blocked_tabs", "Animate blocked tabs", "true")
}

extension Workspace {
  func animatedAttention(_ pane: Block?, on source: Host? = nil, reduceMotion: Bool) -> Bool {
    guard let pane, pane.needsAttention, !isMuted(pane.window, on: source ?? host),
      enabled("notifications.activity.tab_activity"), statusEnabled(pane.state, "tabs")
    else { return false }
    return enabled(Preference.animateBlocked.id) && !reduceMotion && option("interface.animation.style") != "off"
  }
}

// Only move the tile. Its hit target, unread indicator and neighboring rows
// must remain stationary during the two small hops.
struct AttentionBounce: ViewModifier {
  let enabled: Bool
  let scale: CGFloat

  func body(content: Content) -> some View {
    if enabled {
      content.keyframeAnimator(initialValue: CGFloat.zero, repeating: true) { tile, y in
        tile.offset(y: y * scale)
      } keyframes: { _ in
        CubicKeyframe(-3, duration: 0.16)
        CubicKeyframe(0, duration: 0.15)
        CubicKeyframe(-1.5, duration: 0.12)
        CubicKeyframe(0, duration: 0.13)
        LinearKeyframe(0, duration: 3.4)
      }
    } else {
      content
    }
  }
}

// Measure the shaped text so emoji, wide characters and proportional fonts
// move the right distance. Short messages never start an animation.
struct ActivityMessage: View {
  let text: String
  let animate: Bool
  @State private var width: CGFloat = 0

  var body: some View {
    let label = Text(verbatim: text).lineLimit(1)
    label.hidden().frame(maxWidth: .infinity, alignment: .leading).overlay {
      GeometryReader { proxy in
        let overflow = width - proxy.size.width
        let full = label.fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
          width = $0
        }
        Group {
          if animate && overflow > 1 && proxy.size.width > 0 {
            full.keyframeAnimator(initialValue: CGFloat.zero, repeating: true) { message, x in
              message.offset(x: x)
            } keyframes: { _ in
              LinearKeyframe(0, duration: 1.3)
              LinearKeyframe(-overflow, duration: max(1, Double(overflow) / 28))
              LinearKeyframe(-overflow, duration: 1.3)
              CubicKeyframe(0, duration: 0.5)
            }.id(overflow)
          } else if animate {
            full
          } else {
            label
          }
        }.frame(height: proxy.size.height)
      }.clipped()
    }.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: text))
  }
}
