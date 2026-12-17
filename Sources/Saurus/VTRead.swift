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
  // Keep at most one sliding window and one suffix for this frozen copy. Only
  // return a History when we saw rows outside the requested area.
  struct History {
    let blob: Int?
    let total: Int
    var head: String
    var tail = ""
    var firstRow = 0
    var offset = 0

    mutating func advance(to region: VTRegion) {
      region.advance(&head, firstRow: &firstRow, offset: &offset)
    }
  }
  private var history = History(blob: nil, total: 0, head: "")
  private var backwards = false
  private var suffixBytes = ""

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
    if !history.tail.isEmpty, let rows = region.extract(history.tail, part: .suffix) {
      return finish(rows, history)
    }
    if region.readFromEnd(after: history.head) {
      // The first 64 KiB from the end fits in one reply even with
      // maximum JSON escaping. Expand only for more distant or dense rows.
      if history.total > Self.suffix && history.tail.isEmpty {
        backwards = true
        page(history.total - Self.suffix, probe: true)
      } else {
        readTail()
      }
    } else {
      readForward()
    }
  }

  private func readForward() {
    backwards = false
    if let above = region.above, above < history.firstRow {
      history.head = ""
      history.firstRow = 0
      history.offset = 0
    }
    if let rows = region.extract(history.head, part: .prefix, firstRow: history.firstRow) {
      return finish(rows, history)
    }
    let next = history.offset + history.head.utf8.count
    guard next < history.total else { return finish(nil, nil) }
    if history.total > Self.limit {
      history.advance(to: region)
    }
    page(next)
  }

  private func readTail() {
    backwards = true
    let skip = max(0, history.total - Self.limit)
    suffixBytes = skip == 0 ? history.head : ""
    page(skip + suffixBytes.utf8.count)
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

  private func page(_ offset: Int, probe: Bool = false) {
    guard let blob = history.blob else { return finish(nil, nil) }
    let total = history.total
    let budget = Self.limit - (backwards ? suffixBytes : history.head).utf8.count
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
        return readTail()
      }
      if backwards, offset > 0, suffixBytes.isEmpty, offset < total - Self.limit + 3,
        data == nil || data?.hasPrefix("\u{FFFD}") == true
      {
        return page(offset + 1)
      }
      guard let data, !data.isEmpty, data.utf8.count <= min(budget, total - offset)
      else { return finish(nil, nil) }
      let next = offset + data.utf8.count
      if !backwards {
        history.head.append(data)
        if history.head.utf8.count == total { locate() } else { readForward() }
        return
      }
      suffixBytes.append(data)
      if next < total {
        page(next)
      } else if next == suffixBytes.utf8.count {
        history.head = suffixBytes
        history.tail = ""
        locate()
      } else {
        history.tail = suffixBytes
        if let rows = region.extract(suffixBytes, part: .suffix) {
          finish(rows, history)
        } else if region.above != nil {
          // The jump was too far back for a single suffix. Count from
          // the start rather than estimating offsets from row lengths.
          readForward()
        } else {
          finish(nil, nil)
        }
      }
    }
  }
}
