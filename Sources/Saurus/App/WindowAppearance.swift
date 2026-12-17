import SwiftUI

enum AppearanceMode: String, CaseIterable {
  // Keep the existing preference and action value for Rex clients and scripts.
  case system = "auto", light, dark
  static let key = "interface.appearance.scheme"
  var title: String { self == .system ? "System" : rawValue.capitalized }
  var windowAppearance: NSAppearance? {
    switch self {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
  }
  func isDark(in appearance: NSAppearance?) -> Bool {
    self == .dark || self == .system && appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }
}

extension Workspace {
  var appearanceMode: AppearanceMode {
    AppearanceMode(rawValue: option(AppearanceMode.key)) ?? .system
  }

  func applyAppearanceMode() {
    window?.appearance = appearanceMode.windowAppearance
    refreshAppearanceMode()
  }

  func refreshAppearanceMode() {
    let resolved = appearanceMode.isDark(in: window?.effectiveAppearance ?? NSApp?.effectiveAppearance)
    guard dark != resolved else { return }
    dark = resolved
    updateAppearance()
  }
}

struct BackdropStyle: Equatable {
  let transparency, blur, saturation, brightness: Double
  let followsFocus, highlights: Bool

  init(
    transparency: Double, blur: Double, saturation: Double, brightness: Double,
    followsFocus: Bool, highlights: Bool
  ) {
    self.transparency = min(1, max(0, transparency / 100))
    self.blur = min(2, max(0, blur / 100))
    self.saturation = min(2, max(0, saturation / 100))
    self.brightness = min(1, max(-1, brightness / 100))
    self.followsFocus = followsFocus
    self.highlights = highlights
  }
  var opacity: Double { 1 - transparency }
  var veil: Color { (brightness > 0 ? Color.white : .black).opacity(abs(brightness) * 0.67) }
}

extension Workspace {
  var customBackdrop: BackdropStyle? {
    guard enabled("interface.advanced_customization.enabled"),
      !(isQuick && quick("style") == "custom")
    else { return nil }
    return BackdropStyle(
      transparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        ? 0 : metric("interface.window_appearance.transparency"),
      blur: metric("interface.window_appearance.blur"),
      saturation: metric("interface.window_appearance.saturation"),
      brightness: metric("interface.window_appearance.brightness"),
      followsFocus: enabled("interface.window_appearance.inactive"),
      highlights: enabled("interface.appearance_effects.specular"))
  }

  @ViewBuilder var workspaceBackdrop: some View {
    if let style = customBackdrop {
      DesktopBackdrop(style: style, chrome: chrome)
    } else if quickOpacity < 1 {
      Rectangle().fill(.ultraThinMaterial).overlay(chrome.opacity(quickOpacity * 0.5))
        .ignoresSafeArea()
    } else if option("interface.appearance.style") == "glass" {
      Rectangle().fill(.ultraThinMaterial).overlay(chrome.opacity(0.45)).ignoresSafeArea()
    } else {
      // One continuous surface behind both sidebar edges, the rounded
      // pane corners and the gaps between splits, even during a swipe.
      (isQuick ? chrome : compactPanes ? background : tabStrip).ignoresSafeArea()
    }
  }

  var surfaceOpacity: Double { customBackdrop?.opacity ?? quickOpacity }

  func applyWindowOpacity() {
    guard let window else { return }
    let opaque = surfaceOpacity >= 1
    if window.isOpaque != opaque { window.isOpaque = opaque }
    window.backgroundColor = opaque ? .windowBackgroundColor : .clear
  }

  static func affectsBackdrop(_ key: String) -> Bool {
    key == "interface.advanced_customization.enabled"
      || key == "interface.window_appearance.transparency"
  }
}

// AppKit chooses the exact blur radius for each material. Blend in a sharp
// view of the desktop at the low end, and switch to denser materials above 1.
private struct BehindWindow: NSViewRepresentable {
  let style: BackdropStyle
  final class Background: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  func makeNSView(context: Context) -> Background {
    let view = Background()
    view.blendingMode = .behindWindow
    return view
  }
  func updateNSView(_ view: Background, context: Context) {
    view.state = style.followsFocus ? .followsWindowActiveState : .active
    view.material =
      style.blur < 1.12 ? .underWindowBackground : style.blur < 1.62 ? .sidebar : .hudWindow
    view.alphaValue = min(1, style.blur)
  }
}

struct DesktopBackdrop: View {
  let style: BackdropStyle
  let chrome: Color
  @Environment(\.controlActiveState) var activity
  var body: some View {
    ZStack {
      if style.opacity < 1 {
        if style.blur > 0 { BehindWindow(style: style).saturation(style.saturation) }
        style.veil
        if style.saturation < 1 { Color.gray.opacity((1 - style.saturation) * 0.4) }
        if style.followsFocus && activity == .inactive {
          Color(nsColor: .windowBackgroundColor).opacity(0.27)
        }
      }
      chrome.opacity(pow(style.opacity, 2))
    }.allowsHitTesting(false).ignoresSafeArea()
  }
}

struct EdgeHighlight: View {
  let radius: CGFloat
  var body: some View {
    RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(
      LinearGradient(
        stops: [
          .init(color: .white.opacity(0.35), location: 0),
          .init(color: .white.opacity(0.03), location: 0.3),
          .init(color: .clear, location: 0.62),
          .init(color: .white.opacity(0.16), location: 1),
        ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75
    ).allowsHitTesting(false).accessibilityHidden(true)
  }
}

extension Preferences {
  var advancedAppearance: some View {
    let active = ws.enabled("interface.advanced_customization.enabled")
    return scroll {
      card("Advanced Customization") { row("interface.advanced_customization.enabled") }
      card("Override Window Appearance") {
        rows("interface.window_appearance")
      }.disabled(!active).opacity(active ? 1 : 0.55)
      card("Appearance Effects") {
        row("interface.appearance_effects.specular")
      }.disabled(!active).opacity(active ? 1 : 0.55)
    }
  }
}
