import Foundation

struct Tab: Identifiable {
  let id, label: String
  var focus, zoom, tiledZoom: String
  let layers: [Layer]
  var blocks: [Block] { layers.flatMap(\.blocks) }
  private(set) var recentPanes: [String] = []
  private(set) var hiddenWindows = [String]()
  private(set) var focusAfterMinimize: String?
  mutating func inheritPaneOrder(from prior: Tab?) {
    let live = Set(blocks.map(\.id))
    recentPanes = (prior?.recentPanes ?? []).filter { live.contains($0) && $0 != focus }
    if live.contains(focus) { recentPanes.insert(focus, at: 0) }

    // Raising the next focused window can change stacking order. Remember
    // which window was actually minimized last, scoped to this tab.
    let hidden = layers.filter(\.minimized)
    guard !hidden.isEmpty else {
      hiddenWindows = []
      focusAfterMinimize = nil
      return
    }
    let ids = Set(hidden.map(\.id))
    hiddenWindows = (prior?.hiddenWindows ?? []).filter(ids.contains)
    let existing = Set(hiddenWindows)
    let added = hidden.filter { !existing.contains($0.id) }
    hiddenWindows += added.map(\.id)
    if let prior, prior.focus != focus {
      focusAfterMinimize = added.contains { layer in
        layer.blocks.contains { $0.id == prior.focus }
      } ? focus : nil
    } else {
      focusAfterMinimize = prior?.hiddenWindows.last == hiddenWindows.last
        ? prior?.focusAfterMinimize : nil
    }
  }
  var iconBlocks: [Block] {
    let all = blocks
    var byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let ordered = ([focus] + recentPanes).compactMap { byID.removeValue(forKey: $0) }
    return ordered + all.filter { byID[$0.id] != nil }
  }
  var focused: Block? { blocks.first { $0.id == focus } ?? blocks.first }
  var name: String { label.nonempty ?? focused?.tabLabel ?? focused?.automaticName ?? "Terminal" }
  var path: String {
    guard label.isEmpty, let block = focused, block.tabLabel == nil else { return "" }
    let path = block.cwd.shortPath
    return block.automaticName.contains(path) ? "" : path
  }
  var alert: Block? {
    blocks.first { ["blocked", "error"].contains($0.state) } ?? blocks.first { !$0.state.isEmpty }
  }
  init(_ o: Object) {
    id = o.text("window_id")
    let rawLabel = o.text("label")
    label = rawLabel == "Window \(id.suffix(8))" ? "" : rawLabel
    focus = o.text("focused_block_id")
    zoom = o.text("zoomed_block_id")
    tiledZoom = o.text("tiled_zoomed_block_id")
    layers = o.rows("layers").map(Layer.init)
    // Older servers expose only the active zoom.
    if tiledZoom.isEmpty, !zoom.isEmpty,
      layers.contains(where: { !$0.floating && $0.blocks.contains { $0.id == zoom } })
    {
      tiledZoom = zoom
    }
  }

  func zoomedPane(in layer: Layer) -> String? {
    let id = layer.floating ? zoom : tiledZoom
    return !id.isEmpty && layer.blocks.contains(where: { $0.id == id }) ? id : nil
  }

  func displayedPanes(in layer: Layer) -> [Block] {
    guard !layer.minimized else { return [] }
    guard let selected = zoomedPane(in: layer) else { return layer.blocks }
    return layer.blocks.filter { $0.id == selected }
  }

  // Match session.focus_block before its reply arrives. Floating windows
  // can take focus without changing the tiled pane underneath them.
  mutating func focusPane(_ id: String, restoringZoom: Bool? = nil) {
    guard let layer = layers.first(where: { $0.blocks.contains { $0.id == id } }) else { return }
    focus = id
    let maximized = restoringZoom ?? (zoomedPane(in: layer) == id)
    zoom = maximized ? id : ""
    if !layer.floating { tiledZoom = zoom }
  }
}
