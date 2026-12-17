import Foundation

// The renderer's default background is fully transparent so SwiftUI can
// paint and fade the pane behind it (see Workspace.updateAppearance).
// Ghostty measures minimum contrast against that transparent background,
// which reads as black. On a dark theme black is close to the real
// background. On a light theme the comparison is backwards: dark text on a
// default background fails against black and is replaced with white.
//
// So the renderer's check stays on only when the theme background is dark.
// The theme's colors are never changed here, because a visible pane answers
// a program's color queries from them.
enum ThemeContrast {
  // WCAG relative luminance of an sRGB hex color, as Ghostty computes it.
  static func luminance(_ hex: String) -> Double? {
    guard let rgb = ThemeFile.rgb(hex), let value = UInt32(rgb, radix: 16) else { return nil }
    func linear(_ channel: UInt32) -> Double {
      let c = Double(channel & 0xFF) / 255
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(value >> 16) + 0.7152 * linear(value >> 8) + 0.0722 * linear(value)
  }

  static func ratio(_ a: Double, _ b: Double) -> Double {
    (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  // True when black contrasts with the background at least as well as
  // white does. Ghostty would pick black for such a background, so
  // measuring against black gives it the wrong answer.
  static func isLight(_ background: String) -> Bool {
    guard let bg = luminance(background) else { return false }
    return ratio(0, bg) >= ratio(1, bg)
  }

  // The minimum-contrast value to give the renderer for this background.
  static func rendererMinimum(_ requested: Double, background: String) -> Double {
    isLight(background) ? 1 : requested
  }
}
