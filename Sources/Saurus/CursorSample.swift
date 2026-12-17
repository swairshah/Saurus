import AppKit
import SwiftUI
import TerminalStream

struct CursorStyles: View {
  @Binding var selection: String
  let thickness: CGFloat
  var body: some View {
    HStack(spacing: 0) {
      ForEach(["block", "bar", "underline"], id: \.self) { style in
        let selected = selection == style
        Button {
          selection = style
        } label: {
          HStack(spacing: 5) {
            Rectangle()
              .frame(width: style == "bar" ? thickness : 8, height: style == "underline" ? thickness : 14)
              .frame(width: 8, height: 14, alignment: .bottom)
            Text(style.capitalized)
          }.padding(.horizontal, 11).frame(height: 24)
            .background {
              if selected {
                Capsule().fill(Color(nsColor: .controlBackgroundColor))
                  .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
              }
            }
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
  var showTrail = false
  @State private var column = 0
  @State private var row = 0
  @State private var moved = Date()

  static func column(at x: CGFloat, width: CGFloat, cell: CGFloat) -> Int {
    guard cell > 0, width > 0 else { return 0 }
    return max(0, min(Int(x / cell), Int(width / cell) - 1))
  }

  static func row(at y: CGFloat, height: CGFloat) -> Int {
    height > 0 && y >= height ? 1 : 0
  }

  var body: some View {
    let theme = ws.definition(dark: ws.dark)
    let delay = CursorTiming.delay(
      ws.option("terminal.cursor.blink"), ws.metric("terminal.cursor.interval"))
    let size = min(ws.size, 36)
    let font = ws.typeface.preview(size: size)
    let width = max(
      1, ("0" as NSString).size(withAttributes: [.font: font]).width + ws.previewCharacterSpacing)
    let height = max(1, ceil(
      (font.ascender - font.descender + font.leading)
        * (1 + ws.metric("terminal.typography.line_height") / 100)))
    let gridHeight = height * (showTrail ? 2 : 1)
    let color = Color(terminalHex: theme.cursorColor ?? theme.foreground, wide: ws.wideGamut)
    let foreground = Color(terminalHex: theme.foreground, wide: ws.wideGamut)
    let help = showTrail
      ? "Click in the editor to move the cursor and see the shader."
      : "Click after the prompt to move the cursor."
    HStack(spacing: 0) {
      if !showTrail {
        Text("~/saurus ").foregroundStyle(
          Color(terminalHex: theme.palette[4] ?? theme.foreground, wide: ws.wideGamut))
        Text("$ ").foregroundStyle(foreground)
      }
      GeometryReader { grid in
        let offset = min(
          column, Self.column(at: grid.size.width, width: grid.size.width, cell: width))
        ZStack(alignment: .topLeading) {
          if showTrail {
            VStack(alignment: .leading, spacing: 0) {
              Text("# Cursor trails").bold().frame(height: height)
                .foregroundStyle(Color(terminalHex: theme.palette[5] ?? theme.foreground, wide: ws.wideGamut))
              Text("Click anywhere to move the cursor.").frame(height: height)
                .foregroundStyle(foreground)
            }
          }
          TimelineView(.periodic(from: moved, by: delay > 0 ? delay : 1)) { tick in
            PreviewCaret(
              cell: CGRect(x: CGFloat(offset) * width, y: CGFloat(row) * height, width: width, height: height),
              gridHeight: gridHeight,
              shape: DisplayStream.shape(ws.style), color: NSColor(color).cgColor,
              thickness: ws.cursorThickness,
              rounded: ws.enabled("terminal.cursor.corners"),
              smooth: ws.enabled("terminal.cursor.smooth"),
              trail: showTrail ? ws.option(CursorShader.effect.id) : "",
              visible: delay == 0 || Int(tick.date.timeIntervalSince(moved) / delay) % 2 == 0)
              .frame(width: grid.size.width, height: gridHeight)
          }
        }
        .contentShape(Rectangle())
        .onTapGesture { point in
          column = Self.column(at: point.x, width: grid.size.width, cell: width)
          row = showTrail ? Self.row(at: point.y, height: height) : 0
          moved = Date()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showTrail ? "Cursor shader preview" : "Cursor preview")
        .accessibilityHint(help)
        .accessibilityValue(showTrail ? "Line \(row + 1), column \(offset + 1)" : "Column \(offset + 1)")
        .accessibilityAdjustableAction { direction in
          let target = CGFloat(offset + (direction == .increment ? 1 : -1)) * width
          column = Self.column(at: target, width: grid.size.width, cell: width)
          moved = Date()
        }
      }.frame(height: gridHeight)
    }.font(Font(font)).tracking(ws.previewCharacterSpacing).lineLimit(1)
      .padding(.horizontal, 11).padding(.vertical, 7)
      .background(ws.background, in: RoundedRectangle(cornerRadius: 9))
      .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.09), lineWidth: 0.5))
      .padding(.horizontal, -4).padding(.top, showTrail ? 0 : 6)
      .help(help)
  }
}

private struct PreviewCaret: NSViewRepresentable {
  let cell: CGRect
  let gridHeight: CGFloat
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
    // SwiftUI taps start at the top left. AppKit's backing layer may start at the bottom.
    var cell = self.cell
    if !layer.isGeometryFlipped { cell.origin.y = gridHeight - cell.maxY }
    let old = view.previous
    let movement =
      old?.origin != cell.origin && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let frame = TerminalDisplay.cursorFrame(
      cell, shape: shape, width: thickness, flipped: layer.isGeometryFlipped)
    TerminalDisplay.place(
      view.cursor, on: layer, frame: frame,
      rounded: rounded, glide: movement && old != nil && smooth,
      opacity: shape <= 2 && (smooth || rounded || thickness != CursorStroke.standard) ? 0.65 : 1,
      visible: visible, color: color)
    if movement, let old, !trail.isEmpty {
      TerminalDisplay.trail(from: old, to: cell, on: layer, style: trail)
    }
    view.previous = cell
  }
}
