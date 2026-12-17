import Foundation
import TerminalStream

// One local request may require several pages of the same immutable blob.
// The owner checks the view/snapshot generation before each continuation.
@MainActor
final class VTRead {
  nonisolated static let limit = 512 * 1024
  private static let suffix = 64 * 1024
  private weak var host: Host?
  private let block: String
  private let region: VTRegion
  private let current: () -> Bool
  private let finish: (String?, History?) -> Void
  private var remaining = 10
  // Keep at most one prefix and one suffix for this frozen copy. Only
  // return a History when we saw rows outside the requested area.
  struct History {
    let blob: Int?
    let total: Int
    var head: String
    var tail = ""
  }
  private var history = History(blob: nil, total: 0, head: "")
  private var backwards = false
  private var prefix = ""

  init(
    host: Host, block: String, region: VTRegion, current: @escaping () -> Bool,
    finish: @escaping (String?, History?) -> Void
  ) {
    self.host = host
    self.block = block
    self.region = region
    self.current = current
    self.finish = finish
  }

  func start(_ args: Object, key: String = UUID().uuidString, reusing cached: History? = nil) {
    if let cached {
      history = cached
      return locate()
    }
    request("format", args, key: key) { [self] reply in
      guard let content = reply["content"] as? String,
        content.utf8.count <= Self.limit
      else { return finish(nil, nil) }
      let count = content.utf8.count
      let total = reply["total"] as? Int ?? count
      let id = reply["id"] as? Int
      if total == count {
        guard reply["id"] == nil, reply["eof"] as? Bool != false else { return finish(nil, nil) }
      } else {
        guard total > count, let id, id > 0 else { return finish(nil, nil) }
      }
      history = History(blob: id, total: total, head: content)
      locate()
    }
  }

  private func locate() {
    if history.head.utf8.count == history.total {
      let rows = region.extract(history.head)
      let extra = (rows?.utf8.count ?? history.total) < history.total
      return finish(rows, extra ? history : nil)
    }
    backwards = region.readFromEnd(after: history.head)
    if !backwards, let rows = region.extract(history.head, part: .prefix) {
      return finish(rows, history)
    }
    if backwards, !history.tail.isEmpty,
      let rows = region.extract(history.tail, part: .suffix)
    {
      return finish(rows, history)
    }
    // One 64 KiB suffix fits even after JSON escaping. Only expand
    // the read if the suffix cuts into the requested rows.
    if backwards && history.total > Self.suffix && history.tail.isEmpty {
      page(history.total - Self.suffix, probe: true)
    } else {
      expand()
    }
  }

  private func request(
    _ method: String, _ args: Object, key: String = UUID().uuidString,
    reply: @escaping (Object) -> Void
  ) {
    guard let host, let bridge = host.bridge else { return finish(nil, nil) }
    host.routes[key] = { [self] message in
      guard current() else { return }
      reply(message.object("payload"))
    }
    bridge.send("block.method", ["block_id": block, "method": method, "args": args], id: key)
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak host] in
      host?.routes.removeValue(forKey: key)?([:])
    }
  }

  private func expand() {
    let skip = backwards ? max(0, history.total - Self.limit) : 0
    prefix = skip == 0 ? history.head : ""
    page(skip + prefix.utf8.count)
  }

  private func page(_ offset: Int, probe: Bool = false) {
    guard let blob = history.blob else { return finish(nil, nil) }
    let total = history.total
    let budget = Self.limit - prefix.utf8.count
    guard remaining > 0, budget > 0 else { return finish(nil, nil) }
    remaining -= 1
    // max_bytes counts escaped JSON. Once the raw remainder fits, let
    // the server use a full message even for the last few control bytes.
    let encoded = total - offset <= budget ? Self.limit : budget
    request("blob_read", ["id": blob, "offset": offset, "max_bytes": encoded]) { [self] reply in
      let data = reply["data"] as? String
      if data != nil && (reply["id"] as? Int != blob || reply["total"] as? Int != total) {
        return finish(nil, nil)
      }
      // Offsets count unescaped UTF-8 bytes. A suffix can start inside
      // a character. Rex replaces invalid bytes and Saurus rejects them.
      if probe {
        if reply["eof"] as? Bool == true, let data, data.utf8.count <= budget,
          let text = region.extract(data, part: .suffix)
        {
          history.tail = data
          return finish(text, history)
        }
        return expand()
      }
      if offset > 0, prefix.isEmpty, offset < total - Self.limit + 3,
        data == nil || data?.hasPrefix("\u{FFFD}") == true
      {
        return page(offset + 1)
      }
      guard let data, !data.isEmpty, data.utf8.count <= min(budget, total - offset)
      else { return finish(nil, nil) }
      let next = offset + data.utf8.count
      prefix.append(data)
      if next == total {
        if next == prefix.utf8.count {
          history.head = prefix
          history.tail = ""
          locate()
        } else {
          history.tail = prefix
          finish(region.extract(prefix, part: .suffix), history)
        }
      } else if !backwards, let rows = region.extract(prefix, part: .prefix) {
        history.head = prefix
        finish(rows, history)
      } else {
        page(next)
      }
    }
  }
}
