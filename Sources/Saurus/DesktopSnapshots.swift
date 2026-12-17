import Foundation

// Keep the server's rows separate from the window's optimistic selection,
// pane history and pending layout edits. Session is a value type, so updating
// a local tab cannot change the next frame's reference to that session.
struct DesktopSnapshots {
  private var revision = 0
  private var previous = [String: Session]()
  private var config = Object()

  mutating func read(_ message: Object) -> (sessions: [Session], config: Object)? {
    let state = message.object("state")
    guard message["state_revision"] != nil else {
      // Older servers and explicit saurus.state replies always send full
      // rows. A manual refresh does not advance the subscription's base.
      return (state.rows("sessions").map(Session.init), message.object("config"))
    }
    guard let current = message["state_revision"] as? Int, current > 0,
      let rows = state["sessions"] as? [Any]
    else { return nil }
    let full = message["state_base"] == nil
    if full {
      guard current == 1, message["config"] != nil else { return nil }
    } else {
      guard revision > 0, message["state_base"] as? Int == revision,
        current - 1 == revision else { return nil }
    }
    var ordered = [Session]()
    var next = [String: Session]()
    for item in rows {
      let session: Session
      if let row = item as? Object {
        session = Session(row)
      } else if !full, let id = item as? String, let cached = previous[id] {
        session = cached
      } else {
        return nil
      }
      guard !session.id.isEmpty, next[session.id] == nil else { return nil }
      next[session.id] = session
      ordered.append(session)
    }
    if message["config"] != nil { config = message.object("config") }
    revision = current
    previous = next
    return (ordered, config)
  }
}
