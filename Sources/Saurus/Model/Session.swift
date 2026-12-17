import Foundation

struct Session: Identifiable {
  let id, label: String
  let revision: Int
  var active: String
  var tabs: [Tab]
  init(_ o: Object) {
    id = o.text("session_id")
    revision = o["revision"] as? Int ?? 0
    label = o.text("label")
    active = o.text("active_window_id")
    tabs = o.rows("windows").map(Tab.init)
  }
  var tab: Tab? { tabs.first { $0.id == active } ?? tabs.first }
  mutating func keepSelection(_ prior: Session?) {
    if let prior, prior.id == id, tabs.contains(where: { $0.id == prior.active }) {
      active = prior.active
    }
  }
}
