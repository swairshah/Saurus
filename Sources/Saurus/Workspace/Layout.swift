import GhosttyTerminal
import SwiftUI

struct LayoutView: View {
  @ObservedObject var ws: Workspace
  let tab: Tab
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .topLeading) {
        ForEach(tab.layers) { layer in
          if !layer.minimized {
            LayerView(ws: ws, tab: tab, layer: layer, total: g.size)
              .zIndex(layer.floating && tab.zoomedPane(in: layer) != nil ? 1 : 0)
          }
        }
        let hidden = tab.layers.filter(\.minimized)
        if !hidden.isEmpty {
          MinimizedPanes(ws: ws, layers: hidden, size: g.size)
        }
      }.coordinateSpace(name: "saurusPaneArea")
        .onChange(of: g.size, initial: true) { _, size in
          if size.width > 0, size.height > 0 { ws.paneAreaSize = size }
        }
    }
  }
}
struct LayerView: View {
  @ObservedObject var ws: Workspace
  let tab: Tab
  let layer: Layer
  let total: CGSize
  @State private var delta = CGSize.zero
  @State private var resize = CGSize.zero
  var floating: Bool { layer.floating && tab.zoomedPane(in: layer) == nil }
  var area: CGRect {
    if !floating { return CGRect(origin: .zero, size: total) }
    let bounds = ws.host.pendingLayerBounds[layer.id]?.bounds ?? layer.bounds
    return FloatingPlacement(size: total).frame(bounds, move: delta, resize: resize)
  }
  func finishMove() {
    defer {
      delta = .zero
      resize = .zero
    }
    guard let bounds = FloatingPlacement(size: total).normalized(area) else { return }
    ws.host.placeLayer(layer.id, at: bounds)
  }
  var body: some View {
    let size = area.size
    let tree: Object = tab.zoomedPane(in: layer).map { ["block_id": $0] } ?? layer.layout
    let parts = LayoutPart.collect(
      tree, size: size, gap: ws.paneGap, pending: ws.host.dividerMoves.ratios)
    ZStack(alignment: .topLeading) {
      ForEach(parts) { part in
        let r = part.rect
        if part.split {
          Border(ws: ws, part: part, layer: layer, r: r)
        } else if let block = layer.blocks.first(where: { $0.id == part.id }), block.onboarding {
          Welcome(ws: ws, block: block)
            .frame(width: max(1, r.width - 6), height: max(1, r.height - 6))
            .offset(x: r.minX + 3, y: r.minY + 3)
        } else if let block = layer.blocks.first(where: { $0.id == part.id }),
          block.plugin || ws.host.surfaces[part.id] != nil
        {
          Pane(
            ws: ws, block: block, surface: ws.host.surfaces[part.id], focused: tab.focus == part.id,
            layer: layer,
            move: { delta = $0 }, finish: finishMove,
            topRow: !floating && r.minY == 0,
            topLeading: !floating && r.minX == 0 && r.minY == 0,
            topTrailing: !floating && r.maxX == size.width && r.minY == 0
          )
          .frame(width: max(1, r.width), height: max(1, r.height))
          .offset(x: r.minX, y: r.minY)
        }
      }
      if floating {
        Image(systemName: "arrow.down.right").font(.caption).foregroundStyle(.secondary)
          .frame(width: 18, height: 18).contentShape(Rectangle())
          .gesture(
            DragGesture(coordinateSpace: .global).onChanged { resize = $0.translation }.onEnded {
              _ in finishMove()
            }
          )
          .offset(x: size.width - 22, y: size.height - 22)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .shadow(color: .black.opacity(floating ? 0.52 : 0), radius: floating ? 16 : 0, y: 6)
    .offset(x: area.minX, y: area.minY)
  }
}
// Use points, so the center target feels the same on a narrow pane and a
// wide display. Give the pointer a little more space to leave the target.
struct DividerDrag {
  private var initial: Double?
  private var snapped = false
  private var previous: Double?

  mutating func update(
    ratio: Double, translation: Double, extent: Double, limits: ClosedRange<Double> = 0.08...0.92
  )
    -> (ratio: Double, alignment: Bool)?
  {
    guard extent > 0, extent.isFinite, translation.isFinite, ratio.isFinite else { return nil }
    if initial == nil {
      initial = ratio
      previous = ratio
      snapped = ratio == 0.5
    }
    let proposed = (initial ?? ratio) + translation / extent
    let wasSnapped = snapped
    snapped = limits.contains(0.5) && abs(proposed - 0.5) * extent <= (wasSnapped ? 9 : 6)
    let result = snapped ? 0.5 : min(limits.upperBound, max(limits.lowerBound, proposed))
    guard previous != result else { return nil }
    previous = result
    return (result, snapped && !wasSnapped)
  }
}

struct Border: View {
  @ObservedObject var ws: Workspace
  let part: LayoutPart
  let layer: Layer
  let r: CGRect
  @State private var drag = DividerDrag()
  @State private var hovered = false
  var body: some View {
    let x = part.horizontal
    let ratio = part.ratio
    Rectangle().fill(hovered ? Color.accentColor.opacity(0.6) : .clear)
      .frame(width: x ? 6 : r.width, height: x ? r.height : 6).contentShape(Rectangle())
      .onHover { on in
        hovered = on
        if on {
          (x ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
        } else {
          NSCursor.pop()
        }
      }
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { v in
          guard let change = drag.update(
            ratio: ratio, translation: x ? v.translation.width : v.translation.height,
            extent: part.extent, limits: part.limits
          ) else { return }
          if change.alignment {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
          }
          adjust(change.ratio)
        }.onEnded { _ in drag = DividerDrag() }
      )
      .onTapGesture(count: 2) { adjust(min(part.limits.upperBound, max(part.limits.lowerBound, 0.5))) }
      .offset(x: x ? part.center - 3 : r.minX, y: x ? r.minY : part.center - 3)
  }
  func adjust(_ n: Double) {
    guard let b = layer.blocks.first else { return }
    ws.host.resizeDivider(part.id, block: b.id, ratio: n)
  }
}
struct Pane: View {
  @ObservedObject var ws: Workspace
  let block: Block
  let surface: Surface?
  let focused: Bool
  let layer: Layer
  var move: (CGSize) -> Void
  var finish: () -> Void
  var topRow = true
  var topLeading = true
  var topTrailing = true
  @State var hover = false
  @State var programColor: Color?
  @State var paneSize = CGSize.zero
  @State var metrics: TerminalGridMetrics?
  @Environment(\.displayScale) var displayScale
  var cornerRadius: CGFloat { ws.compactPanes && !layer.floating ? 0 : 10 }
  var paddingBackground: Color {
    programColor ?? ws.background
  }
  var hasHeader: Bool { ws.headers || layer.floating || ws.revealHeaders }
  var contentOpacity: Double {
    focused ? 1 : ws.metric(InactivePaneOpacity.content.rawValue) / 100
  }
  var defaultOpacity: Double {
    focused ? 1 : ws.metric(InactivePaneOpacity.surface.rawValue) / 100
  }
  static let headerHeight: CGFloat = 36
  var paneBackground: some View {
    // An explicit OSC 11 background belongs to the program. Only the
    // default surface fades when another pane gets focus.
    let opacity = programColor == nil ? defaultOpacity : 1
    return VStack(spacing: 0) {
      if hasHeader {
        let tint = ws.enabled("interface.pane_padding.program_background")
          && ws.option("interface.pane_padding.color") != "off"
        (tint ? paddingBackground : ws.background).frame(height: Self.headerHeight)
          .opacity(tint ? opacity : defaultOpacity)
      }
      paddingBackground.opacity(opacity)
    }
    .opacity(ws.surfaceOpacity)
    .background {
      // Compact panes meet edge to edge over the terminal background.
      // Keep the small contrast of the window behind the faded surface.
      if !focused && ws.compactPanes && !layer.floating && ws.surfaceOpacity == 1 {
        ws.ink.opacity(0.025)
      }
    }
  }
  func activate() {
    if !focused, let tab = ws.tab {
      ws.select(ws.host, tab, block: block.id)
    } else if layer.floating, layer.id != ws.tab?.layers.last?.id {
      ws.host.call("session.raise_layer", ["layer_id": layer.id])
    }
  }
  var body: some View {
    VStack(spacing: 0) {
      if hasHeader { header }
      if block.plugin {
        PluginPane(ws: ws, block: block)
          .id(block.id)
          .simultaneousGesture(TapGesture().onEnded { activate() })
          .onGeometryChange(for: CGSize.self) {
            $0.size
          } action: {
            paneSize = $0
          }
      } else if let surface {
        let grid = ws.panePadding.layout(
          metrics, scale: displayScale,
          bottomAnchor: ws.option("developer.experimental.terminal_anchor") == "bottom")
        TerminalSurfaceView(context: surface.state)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(grid.insets)
          .clipShape(grid)
          .contentShape(Rectangle())
          .onReceive(surface.state.$backgroundColor) { color in
            if color == surface.state.controller.backgroundColor {
              programColor = nil
              return
            }
            programColor = Color(
              ws.wideGamut ? .displayP3 : .sRGB, red: Double(color.red) / 255,
              green: Double(color.green) / 255, blue: Double(color.blue) / 255)
          }
          .onReceive(surface.state.$lastDesktopNotificationAt.dropFirst().compactMap { $0 }) { _ in
            // Older helpers have no live event stream. Never resubmit the
            // last published value when SwiftUI mounts the pane again.
            guard !ws.host.supportsTerminalNotifications, ws.host.surfaces[block.id] === surface
            else { return }
            ws.terminalNotification(
              surface.state.lastDesktopNotificationTitle ?? "",
              surface.state.lastDesktopNotificationBody ?? "", for: block, on: ws.host)
          }
          .onReceive(surface.state.$surfaceSize.compactMap { $0 }) { size in
            if size.columns > 1 && size.rows > 1 {
              if ws.host.fontOverrides[block.id] == nil, size.cellWidthPixels > 0, size.cellHeightPixels > 0 {
                ws.launchCell = TerminalLaunch.Cell(
                  width: Int(size.cellWidthPixels), height: Int(size.cellHeightPixels),
                  scale: displayScale, font: ws.font, points: ws.size)
              }
              if metrics != size { metrics = size }
              if focused, var copy = ws.copyBuffer,
                copy.page != Int(size.rows) || copy.columns != Int(size.columns)
              {
                copy.resize(columns: Int(size.columns), rows: Int(size.rows))
                ws.copyBuffer = copy
              }
              ws.host.attached(block.id, surface, measured: size)
            }
          }
          .onReceive(surface.state.$isFocused) { v in if v && !focused { activate() } }
          .onAppear { if focused { ws.focus() } }
          .accessibilityLabel("Terminal")
          .overlay {
            if focused, let buffer = ws.copyBuffer {
              CopyOverlay(ws: ws, buffer: buffer, slack: grid.slack)
            }
          }
          .background {
            if focused && ws.search {
              Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                ws.findPanel?.reposition()
              }
            }
          }
          .padding(.trailing, ws.scrollerStyle == .legacy ? TerminalScroller.width : 0)
          .overlay(alignment: .trailing) {
            PaneScrollbar(ws: ws, surface: surface, focused: focused)
              .frame(width: TerminalScroller.width)
          }
      }
      if block.exited {
        HStack {
          Text("Process exited with status \(block.exitCode)").font(.caption).foregroundStyle(
            .secondary)
          Spacer()
          Button("Close") { ws.perform("pane.close", ["block_id": block.id]) }
        }.padding(9)
      }
    }
    .opacity(contentOpacity)
    .background { paneBackground }
    .closeAnchor(ws, ws.host, .pane(block.id))
    .simultaneousGesture(
      MagnifyGesture(minimumScaleDelta: 0.05).onEnded { event in
        guard ws.enabled("interface.keyboard_trackpad.use_gestures"), let tab = ws.tab,
          ws.palette == nil, !ws.canvas, tab.blocks.count > 1
        else { return }
        let zoom = tab.zoomedPane(in: layer)
        if (zoom == nil && event.magnification > 1.14)
          || (zoom == block.id && event.magnification < 0.87)
        {
          ws.perform("pane.zoom", ["block_id": block.id])
        }
      }
    )
    .overlay(alignment: .top) {
      if hover && !ws.headers && !ws.revealHeaders && !layer.floating
        && ws.option("interface.panes.headers") == "on_hover"
      {
        header.opacity(contentOpacity).padding(.trailing, ws.host.uploads[block.id] == nil ? 0 : 28)
          .background(.regularMaterial)
      }
    }
    .overlay(alignment: .topTrailing) {
      // Keep the target in place as the hover-only toolbar appears and
      // disappears, including when the pointer enters the popover.
      if !ws.headers && !ws.revealHeaders && !layer.floating,
        let uploads = ws.host.uploads[block.id]
      {
        UploadsButton(uploads: uploads).background(.regularMaterial, in: Circle())
          .padding(.top, ws.compactPanes ? 2 : 5).padding(.trailing, 7)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    .overlay { if ws.customBackdrop?.highlights == true { EdgeHighlight(radius: cornerRadius) } }
    .overlay(
      RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(
        focused && ws.enabled("interface.active_panes.active_border")
          ? ws.borderColor.opacity(ws.metric("interface.active_panes.active_border_opacity") / 100)
          : ws.ink.opacity(focused ? 0.19 : 0.075), lineWidth: cornerRadius == 0 ? 0.5 : 0.85
      ).allowsHitTesting(false)
    )
    .animation(
      ws.option("interface.active_panes.active_border_animation") == "off"
        ? nil : ws.layoutAnimation, value: focused
    )
    .onHover {
      hover = $0
      if $0 && !focused && ws.palette == nil
        && ws.enabled("interface.splits_focus.focus_follows_mouse")
      {
        activate()
      }
    }
    .dropDestination(for: String.self) { items, location in
      guard let source = items.first, source != block.id, source.hasPrefix("block:") else {
        return false
      }
      let bounds =
        surface?.state.attachedPlatformView?.bounds ?? CGRect(origin: .zero, size: paneSize)
      let x = location.x / max(1, bounds.width)
      let y = location.y / max(1, bounds.height)
      let vertical = abs(y - 0.5) > abs(x - 0.5)
      if max(abs(x - 0.5), abs(y - 0.5)) < 0.23 {
        ws.host.call("session.swap_blocks", ["block_id": source, "other_block_id": block.id])
      } else {
        ws.host.call(
          "session.move_block",
          [
            "block_id": source, "anchor_block_id": block.id,
            "direction": vertical ? "vertical" : "horizontal",
            "side": (vertical ? y : x) < 0.5 ? "before" : "after",
          ])
      }
      return true
    }
  }
  private var headerOffset: CGFloat {
    // Align with the window buttons when the pane doubles as the title bar.
    // Keep the terminal grid and the draggable header bounds unchanged.
    if topRow && ws.usesPaneTitleBar { return ws.compactPanes ? 2 : -1 }
    return ws.compactPanes && !layer.floating ? -1 : 0
  }
  var header: some View {
    HStack(spacing: 3) {
      if topLeading && ws.inlineSidebarToggle && ws.sidebarExtent < WorkspaceChrome.toggleX + 6 {
        IconButton("sidebar.left", ws.shortcutHelp("Show Sidebar", "client.sidebar.toggle")) {
          ws.showSidebar(true)
        }
          .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
          .modifier(NavigationOpacity())
          .padding(.trailing, 9)
          .frame(
            width: max(0, WorkspaceChrome.toggleX + 6 - ws.sidebarExtent), alignment: .trailing
          )
          .clipped().contentShape(Rectangle())
          .allowsHitTesting(!ws.sidebar).accessibilityHidden(ws.sidebar)
        if ws.showsHistoryButtons && !ws.sidebar {
          HistoryButtons(ws: ws).modifier(NavigationOpacity())
        }
      }
      ProgramIcon(ws: ws, block: block, selected: true, focused: focused, header: true)
        .frame(width: 16)
        .overlay(alignment: .topTrailing) {
          if ws.paneIndicator(ws.host, block) == .program("done") {
            ProgramIndicator(reason: .program("done"), dark: ws.dark, background: ws.chrome)
          }
        }
        .padding(.leading, ws.compactPanes && !layer.floating ? 6 : 4)
      let title = ws.displayTitle(block)
      let name = Text(title.name).font(.system(size: 13)).lineLimit(1)
      if layer.floating {
        name
      } else {
        name.draggable(block.id)
      }
      if !title.path.isEmpty {
        Text(title.path).font(.system(size: 13)).opacity(0.6).lineLimit(1)
          .truncationMode(.middle)
      }
      Status(block: block)
      Spacer(minLength: 0)
      if ws.headers || ws.revealHeaders || layer.floating, let uploads = ws.host.uploads[block.id] {
        UploadsButton(uploads: uploads)
      }
      HStack(spacing: 0) {
        IconButton("rectangle.split.2x1", ws.shortcutHelp("Split Right", "pane.split.right")) {
          ws.perform("pane.split.right", ["block_id": block.id])
        }
        IconButton("rectangle.split.1x2", ws.shortcutHelp("Split Down", "pane.split.down")) {
          ws.perform("pane.split.down", ["block_id": block.id])
        }
        if layer.floating {
          IconButton("minus", ws.shortcutHelp("Minimize Floating Pane", "pane.minimize_floating")) {
            ws.perform("pane.minimize_floating", ["block_id": block.id])
          }
        } else {
          IconButton("rectangle.on.rectangle", ws.shortcutHelp("Float Pane", "pane.float")) {
            ws.perform("pane.float", ["block_id": block.id])
          }.disabled(layer.blocks.count < 2 || ws.tab?.zoomedPane(in: layer) != nil)
        }
        IconButton(
          ws.tab?.zoomedPane(in: layer) == block.id
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
          ws.shortcutHelp("Zoom Pane", "pane.zoom")
        ) { ws.perform("pane.zoom", ["block_id": block.id]) }.disabled(ws.tab?.blocks.count == 1)
        IconButton("xmark", ws.shortcutHelp("Close Pane", "pane.close")) {
          ws.perform("pane.close", ["block_id": block.id])
        }
          .disabled(ws.tab?.blocks.count == 1)
      }.controlSize(.small)
        .opacity(hover ? 1 : focused ? 0.53 : 0)
        .allowsHitTesting(focused || hover)
        .accessibilityHidden(!focused && !hover)
      if topTrailing && ws.usesPaneTitleBar && ws.sidebarOnRight && !ws.sidebar {
        IconButton("sidebar.right", ws.shortcutHelp("Show Sidebar", "client.sidebar.toggle")) {
          ws.showSidebar(true)
        }
        .overlay(alignment: .topTrailing) { SidebarUnreadIndicator(ws: ws) }
        .modifier(NavigationOpacity())
      }
    }
    .foregroundStyle(ws.ink).padding(.leading, 7).padding(.trailing, 6)
    .padding(.leading, topLeading && ws.usesPaneTitleBar && ws.sidebarOnRight ? 80 : 0)
    .padding(.leading, ws.isQuick && !layer.floating && block.id == layer.blocks.first?.id ? 67 : 0)
    .offset(y: headerOffset)
    .frame(height: Self.headerHeight)
    .contentShape(Rectangle())
    .background { if !layer.floating { WindowDragArea() } }
    .onTapGesture(count: 2) { ws.perform("pane.zoom", ["block_id": block.id]) }
    .onTapGesture {
      activate()
      surface?.state.requestFocus()
    }
    .simultaneousGesture(
      DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { v in
        if layer.floating { move(v.translation) }
      }.onEnded { _ in if layer.floating { finish() } }
    )
    .contextMenu {
      Button("Rename Pane…") {
        ws.rename(.pane(block.id), on: ws.host)
      }
      Button("Copy Pane ID") { ws.perform("pane.copy_id", ["block_id": block.id]) }
      CopySessionLink(
        ws: ws, link: SessionLink(session: block.session, window: block.window, block: block.id))
      Button("Move Pane to New Tab") { ws.perform("pane.move_to_new_tab", ["block_id": block.id]) }
      Button("Move Pane to Tab…") { ws.perform("pane.move_to_tab", ["block_id": block.id]) }
      Button("New Floating Pane") { ws.perform("pane.new_floating", ["block_id": block.id]) }
      Button(ws.paneUnread(ws.host, block) ? "Mark as Read" : "Mark as Unread") {
        ws.markPane(ws.host, block.id)
      }
      Button("Close Pane") { ws.perform("pane.close", ["block_id": block.id]) }
    }
  }
}
extension Layer {
  func shifted(toward direction: String, from prior: [CGFloat]? = nil) -> [CGFloat]? {
    var next = prior ?? bounds
    guard floating, !minimized, next.count == 4 else { return nil }
    switch direction {
    case "left": next[0] -= 0.1
    case "right": next[0] += 0.1
    case "up": next[1] -= 0.1
    case "down": next[1] += 0.1
    default: return nil
    }
    for i in 0...1 {
      let limit = max(0, 1 - next[i + 2])
      if next[i] < 1e-9 { next[i] = 0 }
      if next[i] > limit - 1e-9 { next[i] = limit }
    }
    return next == (prior ?? bounds) ? nil : next
  }
}

extension Workspace {
  func movePane(_ id: String, on h: Host, toward direction: String) -> Bool {
    guard h.connected, h.bridge != nil, !h.closingBlocks.contains(id),
      let tab = h.tabContaining(id),
      let layer = tab.layers.first(where: { $0.blocks.contains { $0.id == id } }),
      tab.zoomedPane(in: layer) == nil
    else { return false }
    guard layer.floating else {
      let parts = LayoutPart.collect(layer.layout)
      guard LayoutPart.divider(in: parts, block: id, toward: direction, fallback: false) != nil
      else { return false }
      h.call("session.swap_blocks", ["block_id": id, "toward": direction])
      return true
    }
    // Repeated key presses may arrive before the previous layout round trip.
    let key = layer.id
    guard let next = layer.shifted(toward: direction, from: h.pendingLayerBounds[key]?.bounds)
    else { return false }
    h.placeLayer(key, at: next)
    return true
  }
}
