import Foundation

struct Layer: Identifiable {
  let id: String
  let floating, minimized: Bool
  let bounds: [CGFloat]
  let layout: Object
  let blocks: [Block]
  init(_ o: Object) {
    id = o.text("layer_id")
    floating = o.text("kind") == "floating"
    minimized = o["minimized"] as? Bool ?? false
    bounds = (o["bounds"] as? [Double] ?? [0, 0, 1, 1]).map { CGFloat($0) }
    layout = o.object("layout")
    blocks = o.rows("blocks").map(Block.init)
  }
}
