import SwiftUI

enum PaneCorner: String, CaseIterable {
  case topLeft = "top_left"
  case topRight = "top_right"
  case bottomLeft = "bottom_left"
  case bottomRight = "bottom_right"

  var alignment: Alignment {
    switch self {
    case .topLeft: return .topLeading
    case .topRight: return .topTrailing
    case .bottomLeft: return .bottomLeading
    case .bottomRight: return .bottomTrailing
    }
  }

  static func nearest(to point: CGPoint, size: CGSize) -> Self {
    if point.x < size.width / 2 { return point.y < size.height / 2 ? .topLeft : .bottomLeft }
    return point.y < size.height / 2 ? .topRight : .bottomRight
  }
}

struct MinimizedPanes: View {
  @ObservedObject var ws: Workspace
  let layers: [Layer]
  let size: CGSize
  @GestureState private var dragging: CGSize = .zero
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let setting = "interface.floating_windows.minimized"

  private var corner: PaneCorner {
    PaneCorner(rawValue: ws.option(setting)) ?? .bottomRight
  }

  private func pin(_ value: PaneCorner) {
    if let item = preferences.first(where: { $0.id == setting }) {
      ws.setPreference(item, value.rawValue)
    }
  }

  private var movement: Animation? {
    guard !reduceMotion else { return nil }
    switch ws.option("interface.animation.style") {
    case "off": return nil
    case "snappy": return .snappy(duration: 0.18)
    default: return .smooth(duration: 0.26)
    }
  }

  private func restore(_ layer: Layer) {
    ws.host.call(
      "session.set_layer_state", ["layer_id": layer.id, "state": "normal", "focus": true])
  }

  var body: some View {
    let spacing: CGFloat = 5
    let width = min(148, (size.width - 32) / CGFloat(max(1, layers.count)) - spacing)
    HStack(spacing: spacing) {
      ForEach(layers) { layer in
        let block = layer.blocks.first
        let title = block?.name.nonempty ?? "Terminal"
        Button {
          restore(layer)
        } label: {
          HStack(spacing: 6) {
            if let block {
              ProgramIcon(ws: ws, block: block, selected: true, focused: false)
                .frame(width: 16, height: 16)
            }
            if width >= 78 {
              Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                .truncationMode(.middle)
            }
          }
          .padding(.horizontal, 10).frame(maxWidth: max(36, width), minHeight: 30)
          .background(.regularMaterial, in: Capsule())
          .overlay(Capsule().strokeBorder(.primary.opacity(0.13), lineWidth: 0.6))
          .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
          .contentShape(Capsule())
        }.buttonStyle(.plain)
          .accessibilityLabel("Restore \(title)")
          .help("Restore \(title) or drag to a corner")
          .contextMenu {
            Button("Restore") { restore(layer) }
            Divider()
            ForEach(PaneCorner.allCases, id: \.rawValue) { target in
              Button {
                pin(target)
              } label: {
                if target == corner {
                  Label(settingTitle(target.rawValue), systemImage: "checkmark")
                } else {
                  Text(settingTitle(target.rawValue))
                }
              }
            }
          }
      }
    }
    .padding(12)
    .offset(dragging)
    .simultaneousGesture(
      DragGesture(minimumDistance: 5, coordinateSpace: .named("saurusPaneArea"))
        .updating($dragging) { v, delta, _ in delta = v.translation }
        .onEnded { v in pin(.nearest(to: v.location, size: size)) }
    )
    .frame(width: size.width, height: size.height, alignment: corner.alignment)
    .animation(movement, value: corner)
    .animation(movement, value: layers.map(\.id))
  }
}
