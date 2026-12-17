import AppKit
import GhosttyTerminal
import SwiftUI
import TerminalStream

// A logical width shared by the preview, the display layer and scripted adjustments.
// Older builds stored a 0...8 integer offset in this preference.
enum CursorStroke {
  static let key = "terminal.cursor.thickness"
  static let limits = 0.5...3.0
  static let step = 0.25
  static let standard = 1.0

  static func width(_ raw: String?) -> Double {
    guard let raw, let value = Double(raw), value.isFinite else { return standard }
    return (max(limits.lowerBound, min(limits.upperBound, value)) / step).rounded() * step
  }

  static func text(_ value: Double) -> String {
    value.rounded() == value ? String(Int(value)) : String(value)
  }
}

extension Workspace {
  var cursorThickness: Double { CursorStroke.width(prefs[CursorStroke.key]) }
  var customCursor: Bool {
    cursorThickness != CursorStroke.standard || enabled("terminal.cursor.smooth")
      || enabled("terminal.cursor.corners")
  }
}

enum CursorTiming {
  static let key = "terminal.cursor.interval"
  static let limits = 0...2000
  static let step = 50
  static let presets = ["off": 0, "slow": 750, "normal": 500, "fast": 250]

  static func milliseconds(_ value: Double) -> Int {
    guard value.isFinite else { return 500 }
    return Int(max(Double(limits.lowerBound), min(Double(limits.upperBound), value)).rounded())
  }

  static func delay(_ speed: String, _ interval: Double) -> Double {
    let ms = speed == "custom" ? milliseconds(interval) : presets[speed] ?? 0
    return Double(ms) / 1000
  }
}

@MainActor
final class TerminalDisplay {
  private var stream = DisplayStream()
  var alternateScreen: Bool { stream.alternateScreen }
  var reportsFocus: Bool { stream.serverFocus && stream.focusReporting && !exited }
  private var hidden = false
  private var tick: DispatchWorkItem?
  private var delay = 0.0
  private weak var surface: Surface?
  private var pendingStyle = false
  private var style = ""
  private var previous: CGRect?
  private var sampling = false
  private var rounded = false
  private var smooth = false
  private var thickness: CGFloat = 1
  private var defaultShape = 2
  private(set) var exited = false
  let cursor = CALayer()
  private var wide = false
  private var themeColor = NSColor.textColor.cgColor
  private var color = NSColor.textColor.cgColor
  var blinking: Bool { tick != nil }
  private var custom = false
  private var active: AppTerminalView? {
    guard let view = surface?.state.attachedPlatformView,
      let window = view.window, window.isKeyWindow, window.firstResponder === view,
      !view.isHiddenOrHasHiddenAncestor
    else { return nil }
    return view
  }

  func moved(to window: NSWindow?) {
    let center = NotificationCenter.default
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      center.removeObserver(self, name: name, object: nil)
      if let window {
        center.addObserver(self, selector: #selector(focusChanged), name: name, object: window)
      }
    }
    focusChanged()
  }

  @objc func focusChanged(_ notification: Notification? = nil) {
    tick?.cancel()
    tick = nil
    reveal()
    previous = nil
    cursor.removeAnimation(forKey: "cursorGlide")
    // AppKit updates firstResponder only after the responder callbacks.
    DispatchQueue.main.async { [weak self] in
      self?.scheduleBlink()
      self?.sampleAfterOutput()
    }
  }

  func configure(_ ws: Workspace, _ target: Surface) {
    surface = target
    rounded = ws.enabled("terminal.cursor.corners")
    smooth = ws.enabled("terminal.cursor.smooth")
    thickness = ws.cursorThickness
    custom = ws.customCursor
    let shape = DisplayStream.shape(ws.style)
    if defaultShape != shape {
      defaultShape = shape
      pendingStyle = true
    }
    let colors = ws.definition(dark: ws.dark)
    wide = ws.wideGamut
    themeColor = NSColor(Color(terminalHex: colors.cursorColor ?? colors.foreground, wide: wide))
      .cgColor
    updateColor()
    if !custom { cursor.removeFromSuperlayer() }
    stream.palette =
      ws.enabled("terminal.colors.palette")
      ? TextPalette(ws.definition(dark: ws.dark).palette) : nil
    let newDelay = CursorTiming.delay(
      ws.option("terminal.cursor.blink"), ws.metric("terminal.cursor.interval"))
    let force = ws.enabled("terminal.cursor.force") ? DisplayStream.shape(ws.style) : nil
    stream.customBlink = true
    if newDelay != delay || stream.forcedStyle != force {
      tick?.cancel()
      tick = nil
      reveal()
      delay = newDelay
      stream.forcedStyle = force
      pendingStyle = true
      applyStyle()
      scheduleBlink()
    }
    style = ws.enabled("terminal.cursor.shaders") ? ws.option("terminal.cursor.shader") : ""
    applyStyle()
    if style.isEmpty && !custom { previous = nil } else { sampleAfterOutput() }
  }
  private func updateColor() {
    color = stream.cursorColor.map { NSColor(Color(terminalHex: $0, wide: wide)).cgColor } ?? themeColor
  }
  func setExited(_ value: Bool) {
    guard exited != value else { return }
    exited = value
    if value {
      tick?.cancel()
      tick = nil
      previous = nil
      cursor.removeAllAnimations()
      cursor.isHidden = true
      hideAfterExit()
    } else {
      focusChanged()
    }
  }
  private func hideAfterExit() {
    guard exited && !hidden && stream.visible && stream.atBoundary else { return }
    surface?.session.receiveReplay(Data("\u{1b}[?25l".utf8))
    hidden = true
  }
  func receive(_ data: Data, replay: Bool, serverReplies: Bool = false) {
    guard let session = surface?.session else { return }
    let priorColor = stream.cursorColor
    if replay {
      if !stream.atBoundary { session.receiveReplay(Data([0x18])) }
      stream.beginReplay()
      hidden = false
      pendingStyle = true
      previous = nil
    }
    reveal()
    // Portable servers can accept block.event even when the display must
    // still answer VT queries. A standalone surface uses Ghostty as usual.
    stream.serverFocus = surface?.reportFocus != nil
    let output = stream.render(data)
    if stream.cursorColor != priorColor { updateColor() }
    // When the server answers terminal queries, use Ghostty's
    // reply-suppressed write without resetting live cursor or stream state.
    if replay || serverReplies {
      session.receiveReplay(output)
    } else if !output.isEmpty {
      session.receive(output)
    }
    applyStyle()
    // The final PTY bytes and a replacement snapshot can arrive after the
    // process exit notification and can themselves contain a show-cursor.
    if exited {
      hidden = false
      hideAfterExit()
      return
    }
    if delay > 0 { scheduleBlink(reset: true) }
    if !style.isEmpty || custom { sampleAfterOutput() }
  }
  // The PTY never receives these display-only control sequences. Insert only at
  // a full character boundary outside control strings. Respect hidden cursors.
  private func reveal() {
    if hidden && !exited && stream.atBoundary {
      surface?.session.receiveReplay(Data("\u{1b}[?25h".utf8))
      hidden = false
    }
  }
  private func applyStyle() {
    if pendingStyle && stream.atBoundary {
      let sequence =
        stream.effectiveStyle == 0 ? Data("\u{1b}[\(defaultShape) q".utf8) : stream.styleSequence
      surface?.session.receiveReplay(sequence)
      pendingStyle = false
    }
  }
  // A silent program (password prompt, TUI, or remote shell) may never
  // echo this key. Restart the local blink without overriding DECTCEM or
  // inserting a display escape in the middle of a program's output.
  func restartBlink() {
    guard delay > 0, !exited, stream.visible, stream.wantsBlink else { return }
    if hidden {
      reveal()
      if custom { sampleAfterOutput() }
    }
    scheduleBlink(reset: true)
  }
  private func scheduleBlink(reset: Bool = false) {
    if reset {
      tick?.cancel()
      tick = nil
    }
    guard delay > 0, tick == nil, !exited, stream.wantsBlink, stream.visible,
      stream.atBoundary, active != nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.tick = nil
      guard !self.exited, self.stream.wantsBlink, self.stream.visible, self.stream.atBoundary else { return }
      if self.hidden {
        self.reveal()
      } else if self.active != nil {
        self.surface?.session.receiveReplay(Data("\u{1b}[?25l".utf8))
        self.hidden = true
      }
      if self.custom { self.sampleAfterOutput() }
      self.scheduleBlink()
    }
    tick = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }
  func sampleAfterOutput() {
    guard custom || !style.isEmpty, !sampling else { return }
    sampling = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
      guard let self else { return }
      self.sampling = false
      let scroll = self.surface?.state.scrollbar
      let scrolled = scroll.map { $0.offset + $0.len < $0.total } ?? false
      guard let view = self.surface?.state.attachedPlatformView, let window = view.window,
        let layer = view.layer, !self.exited, self.stream.visible, !self.hidden, !scrolled,
        !view.isHiddenOrHasHiddenAncestor
      else {
        self.cursor.isHidden = true
        self.previous = nil
        return
      }
      let screen = view.firstRect(
        forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
      var cell = view.convert(window.convertFromScreen(screen), from: nil)
      if let grid = self.surface?.state.surfaceSize {
        cell.size = CGSize(
          width: CGFloat(grid.cellWidthPixels) / window.backingScaleFactor,
          height: CGFloat(grid.cellHeightPixels) / window.backingScaleFactor)
        // The IME point marks the center of the current column. Use its
        // leading edge for the bar, outline and motion trail.
        if cell.width > 0 {
          let left = grid.centeredFrame(scale: window.backingScaleFactor).minX
          cell.origin.x = left + floor((cell.minX - left) / cell.width) * cell.width
        }
      }
      if layer.isGeometryFlipped { cell.origin.y = view.bounds.height - cell.maxY }
      guard
        cell.width > 0 && cell.height > 0
          && view.bounds.contains(CGPoint(x: cell.midX, y: cell.midY))
      else {
        self.cursor.isHidden = true
        self.previous = nil
        return
      }
      let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      let focused = self.active != nil
      if self.custom {
        let shape = self.stream.effectiveStyle == 0 ? self.defaultShape : self.stream.effectiveStyle
        let frame = focused ? Self.cursorFrame(
          cell, shape: shape, width: self.thickness, flipped: layer.isGeometryFlipped) : cell
        let glide = focused && motion && self.smooth && self.previous != nil && !self.cursor.isHidden
        Self.place(
          self.cursor, on: layer, frame: frame, rounded: self.rounded,
          glide: glide && self.previous?.origin != cell.origin,
          opacity: focused && shape <= 2 ? 0.65 : 1, visible: true,
          color: self.color, outlineWidth: focused ? 0 : self.thickness)
      }
      defer { self.previous = focused ? cell : nil }
      guard motion, focused, !self.style.isEmpty else { return }
      guard let start = self.previous, start.origin != cell.origin else { return }
      Self.trail(from: start, to: cell, on: layer, style: self.style)
    }
  }
  static func place(
    _ cursor: CALayer, on layer: CALayer, frame: CGRect, rounded: Bool, glide: Bool,
    opacity: Float, visible: Bool, color: CGColor? = nil, outlineWidth: CGFloat = 0
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if cursor.superlayer !== layer {
      cursor.removeFromSuperlayer()
      layer.addSublayer(cursor)
    }
    cursor.isHidden = !visible
    cursor.borderWidth = outlineWidth
    cursor.borderColor = outlineWidth > 0 ? color : nil
    cursor.backgroundColor = outlineWidth > 0 ? nil : color
    cursor.zPosition = 5
    cursor.opacity = opacity
    cursor.cornerRadius = rounded ? min(frame.width / 2, frame.height / 2, 3) : 0
    let from = cursor.presentation()?.position ?? cursor.position
    cursor.frame = frame
    if glide {
      let movement = CABasicAnimation(keyPath: "position")
      movement.fromValue = from
      movement.toValue = cursor.position
      movement.duration = 0.088
      movement.timingFunction = CAMediaTimingFunction(name: .easeOut)
      cursor.add(movement, forKey: "cursorGlide")
    }
    CATransaction.commit()
  }
  static func cursorFrame(_ cell: CGRect, shape: Int, width: CGFloat, flipped: Bool) -> CGRect {
    var result = cell
    if shape == 5 || shape == 6 { result.size.width = min(width, cell.width) }
    if shape == 3 || shape == 4 {
      result.size.height = min(width, cell.height)
      if flipped { result.origin.y = cell.maxY - result.height }
    }
    return result
  }
  // Geometry in the platform view's backing layer. No per-frame work when idle.
  static func trail(from: CGRect, to: CGRect, on parent: CALayer, style: String) {
    let dx = to.midX - from.midX
    let dy = to.midY - from.midY
    let d = hypot(dx, dy)
    guard d > 0 else { return }
    let hot: [NSColor] = [.systemRed, .systemOrange, .systemYellow]
    let colors: [NSColor]
    switch style {
    case "rainbow":
      colors = [
        .systemPink, .systemPurple, .systemBlue, .systemTeal, .systemGreen, .systemYellow,
        .systemOrange,
      ]
    case "blaze", "blaze_tapered", "blaze_no_trail": colors = hot
    case "frozen": colors = [.systemBlue, .systemTeal, .white]
    case "comet": colors = [.systemPurple, .systemIndigo, .white]
    case "gradient": colors = [.systemPink, .systemCyan]
    case "sweep": colors = [.systemMint, .systemGreen]
    default: colors = [.controlAccentColor, .white]
    }
    let length = style == "blaze_no_trail" ? to.width : min(d, to.height * 18)
    let height = style == "sweep" ? max(2, to.height * 0.14) : to.height * 0.83
    let shape = CAGradientLayer()
    shape.bounds = CGRect(x: 0, y: 0, width: length, height: height)
    shape.anchorPoint = CGPoint(x: 1, y: 0.5)
    shape.position = CGPoint(x: to.midX, y: to.midY)
    shape.setAffineTransform(CGAffineTransform(rotationAngle: atan2(dy, dx)))
    shape.startPoint = CGPoint(x: 0, y: 0.5)
    shape.endPoint = CGPoint(x: 1, y: 0.5)
    shape.colors = [colors[0].withAlphaComponent(0).cgColor] + colors.map { $0.cgColor }
    shape.cornerRadius = min(length / 2, height / 2)
    if ["comet", "blaze_tapered", "warp"].contains(style) {
      let mask = CAShapeLayer()
      let path = CGMutablePath()
      path.move(to: CGPoint(x: 0, y: height / 2))
      path.addLine(to: CGPoint(x: length, y: height))
      path.addLine(to: CGPoint(x: length, y: 0))
      path.closeSubpath()
      mask.frame = shape.bounds
      mask.path = path
      shape.mask = mask
    }
    let duration = style == "frozen" ? 0.50 : style == "warp" ? 0.14 : 0.24
    let decay = CABasicAnimation(keyPath: "opacity")
    decay.fromValue = 0.63
    decay.toValue = 0
    decay.duration = duration
    let taper = CABasicAnimation(keyPath: "bounds.size.width")
    taper.fromValue = length
    taper.toValue = style == "frozen" ? length : 0
    taper.duration = duration
    taper.timingFunction = CAMediaTimingFunction(name: .easeOut)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shape.opacity = 0
    parent.addSublayer(shape)
    shape.add(decay, forKey: "fade")
    shape.add(taper, forKey: "collapse")
    // Keep the glow centered on the destination, even for a one-cell move.
    // The directional trail collapses independently behind it.
    let glow: CAGradientLayer? = style == "comet" ? CAGradientLayer() : nil
    if let glow {
      glow.type = .radial
      glow.frame = to.insetBy(dx: -to.height * 0.65, dy: -to.height * 0.5)
      glow.startPoint = CGPoint(x: 0.5, y: 0.5)
      glow.endPoint = CGPoint(x: 1, y: 1)
      glow.colors = [
        NSColor.white.withAlphaComponent(0.85).cgColor,
        NSColor.systemIndigo.withAlphaComponent(0.55).cgColor,
        NSColor.systemPurple.withAlphaComponent(0).cgColor,
      ]
      glow.opacity = 0
      parent.addSublayer(glow)
      glow.add(decay, forKey: "fade")
    }
    CATransaction.commit()
    DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) {
      shape.removeFromSuperlayer()
      glow?.removeFromSuperlayer()
    }
  }
}
