import AppKit
import SwiftUI

struct CursorStyles: View {
  @Binding var selection: String
  var body: some View {
    HStack(spacing: 0) {
      ForEach(["block", "bar", "underline"], id: \.self) { style in
        let selected = selection == style
        Button {
          selection = style
        } label: {
          HStack(spacing: 5) {
            Rectangle().frame(width: style == "bar" ? 2 : 8, height: style == "underline" ? 2 : 12)
              .frame(width: 8, height: 12, alignment: .bottomLeading)
            Text(style.capitalized)
          }.padding(.horizontal, 11).frame(height: 24)
            .background(selected ? Color(nsColor: .controlBackgroundColor) : .clear, in: Capsule())
            .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
      }
    }.font(.system(size: 12.5)).padding(2)
      .background(.primary.opacity(0.07), in: Capsule())
      .accessibilityElement(children: .contain).accessibilityLabel("Cursor style")
  }
}

struct CursorSample: View {
  @ObservedObject var ws: Workspace
  @Environment(\.displayScale) private var scale
  @State private var column = 0
  @State private var moved = Date()

  static func column(at x: CGFloat, width: CGFloat, cell: CGFloat) -> Int {
    guard cell > 0, width > 0 else { return 0 }
    return max(0, min(Int(x / cell), Int(width / cell) - 1))
  }

  var body: some View {
    let theme = ws.definition(dark: ws.dark)
    let delay = CursorTiming.delay(
      ws.option("terminal.cursor.blink"), ws.metric("terminal.cursor.interval"))
    let size = min(ws.size, 36)
    let font =
      NSFont(name: ws.previewFace, size: size)
      ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    let width = max(
      1, ("0" as NSString).size(withAttributes: [.font: font]).width + ws.previewCharacterSpacing)
    let height = ceil(
      (font.ascender - font.descender + font.leading)
        * (1 + ws.metric("terminal.typography.line_height") / 100))
    let color = Color(terminalHex: theme.cursorColor ?? theme.foreground, wide: ws.wideGamut)
    HStack(spacing: 0) {
      Text("~/saurus ").foregroundStyle(
        Color(terminalHex: theme.palette[4] ?? theme.foreground, wide: ws.wideGamut))
      Text("$ ").foregroundStyle(Color(terminalHex: theme.foreground, wide: ws.wideGamut))
      GeometryReader { grid in
        let offset = min(
          column, Self.column(at: grid.size.width, width: grid.size.width, cell: width))
        TimelineView(.periodic(from: moved, by: delay > 0 ? delay : 1)) { tick in
          PreviewCaret(
            cell: CGRect(x: CGFloat(offset) * width, y: 0, width: width, height: height),
            shape: DisplayStream.shape(ws.style), color: NSColor(color).cgColor,
            thickness: (1 + ws.metric("terminal.cursor.thickness")) / scale,
            rounded: ws.enabled("terminal.cursor.corners"),
            smooth: ws.enabled("terminal.cursor.smooth"),
            trail: ws.enabled("terminal.cursor.shaders") ? ws.option("terminal.cursor.shader") : "",
            visible: delay == 0 || Int(tick.date.timeIntervalSince(moved) / delay) % 2 == 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { point in
          column = Self.column(at: point.x, width: grid.size.width, cell: width)
          moved = Date()
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Cursor preview")
        .accessibilityValue("Column \(offset + 1)")
        .accessibilityAdjustableAction { direction in
          let target = CGFloat(offset + (direction == .increment ? 1 : -1)) * width
          column = Self.column(at: target, width: grid.size.width, cell: width)
          moved = Date()
        }
      }.frame(height: height)
    }.font(Font(font)).tracking(ws.previewCharacterSpacing).lineLimit(1).padding(12)
      .background(ws.background, in: RoundedRectangle(cornerRadius: 9))
      .padding(.horizontal, -4).padding(.top, 7)
      .help("Click after the prompt to move the cursor.")
  }
}

private struct PreviewCaret: NSViewRepresentable {
  let cell: CGRect
  let shape: Int
  let color: CGColor
  let thickness: CGFloat
  let rounded, smooth: Bool
  let trail: String
  let visible: Bool

  final class Sample: NSView {
    let cursor = CALayer()
    var previous: CGRect?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  func makeNSView(context: Context) -> Sample {
    let view = Sample()
    view.wantsLayer = true
    return view
  }

  func updateNSView(_ view: Sample, context: Context) {
    guard let layer = view.layer else { return }
    let old = view.previous
    let movement =
      old?.origin != cell.origin && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let frame = TerminalDisplay.cursorFrame(
      cell, shape: shape, width: thickness, flipped: layer.isGeometryFlipped)
    view.cursor.backgroundColor = color
    TerminalDisplay.place(
      view.cursor, on: layer, frame: frame,
      rounded: rounded, glide: movement && old != nil && smooth,
      opacity: shape <= 2 && (smooth || rounded) ? 0.65 : 1, visible: visible)
    if movement, let old, !trail.isEmpty {
      TerminalDisplay.trail(from: old, to: cell, on: layer, style: trail)
    }
    view.previous = cell
  }
}
