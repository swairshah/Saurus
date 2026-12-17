import Foundation

// API 31 returns the entire terminal even when an area was requested.
// A Ghostty VT capture resets style at row boundaries. Keep blank rows and
// count physical lines (including soft wraps) before decoding the styles.
struct VTRegion {
  let rows: Int
  var above: Int?
  var below = 0

  // For Copy Mode we know the distance to either end of the frozen buffer.
  // An active-screen request is always relative to the end of scrollback.
  var fromEnd: Bool { above.map { below < $0 } ?? true }

  enum Part { case complete, prefix, suffix }

  func extract(_ source: String, part: Part = .complete) -> String? {
    guard rows > 0 else { return nil }
    var text = source
    let backwards = fromEnd
    let skip = backwards ? below : (above ?? 0)
    return text.withUTF8 { bytes in
      var start = 0
      var end = bytes.count
      var breaks = 0
      // A seek may start inside a scalar or escape sequence. Only use
      // complete rows, bounded by LF or a known end of the original capture.
      for n in bytes.indices {
        let i = backwards ? bytes.count - n - 1 : n
        guard bytes[i] == 10 else { continue }
        breaks += 1
        if breaks == skip {
          if backwards { end = i } else { start = i + 1 }
        }
        if breaks == skip + rows {
          if backwards { start = i + 1 } else { end = i }
          break
        }
      }
      if part == .complete {
        // A server with area support already returned exactly our region.
        if breaks < rows { return source }
        guard breaks >= skip + rows - 1 else { return nil }
      } else {
        guard (part == .suffix) == backwards, breaks == skip + rows else { return nil }
      }
      return String(decoding: bytes[start..<end], as: UTF8.self)
    }
  }
}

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
  private let finish: (String?) -> Void
  private var remaining = 10
  private var blob = 0
  private var total = 0
  private var first = ""
  private var prefix = ""

  init(
    host: Host, block: String, region: VTRegion, current: @escaping () -> Bool,
    finish: @escaping (String?) -> Void
  ) {
    self.host = host
    self.block = block
    self.region = region
    self.current = current
    self.finish = finish
  }

  func start(_ args: Object, key: String = UUID().uuidString) {
    request("format", args, key: key) { [self] reply in
      guard let content = reply["content"] as? String,
        content.utf8.count <= Self.limit
      else { return finish(nil) }
      let count = content.utf8.count
      total = reply["total"] as? Int ?? count
      if total == count, reply["id"] == nil, reply["eof"] as? Bool != false {
        return finish(region.extract(content))
      }
      guard let id = reply["id"] as? Int, total > count else { return finish(nil) }
      first = content
      blob = id
      if !region.fromEnd, let rows = region.extract(content, part: .prefix) {
        return finish(rows)
      }
      // One 64 KiB suffix fits even after JSON escaping. Only expand
      // the read if the suffix cuts into the requested rows.
      if region.fromEnd && total > Self.suffix {
        page(total - Self.suffix, probe: true)
      } else {
        expand()
      }
    }
  }

  private func request(
    _ method: String, _ args: Object, key: String = UUID().uuidString,
    reply: @escaping (Object) -> Void
  ) {
    guard let host, let bridge = host.bridge else { return finish(nil) }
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
    let skip = region.fromEnd ? max(0, total - Self.limit) : 0
    prefix = skip == 0 ? first : ""
    page(skip + prefix.utf8.count)
  }

  private func page(_ offset: Int, probe: Bool = false) {
    let budget = Self.limit - prefix.utf8.count
    guard remaining > 0, budget > 0 else { return finish(nil) }
    remaining -= 1
    // max_bytes counts escaped JSON. Once the raw remainder fits, let
    // the server use a full message even for the last few control bytes.
    let encoded = total - offset <= budget ? Self.limit : budget
    request("blob_read", ["id": blob, "offset": offset, "max_bytes": encoded]) { [self] reply in
      let data = reply["data"] as? String
      // Offsets count unescaped UTF-8 bytes. A suffix can start inside
      // a character. Rex replaces invalid bytes and Saurus rejects them.
      if probe {
        if reply["id"] as? Int == blob, reply["total"] as? Int == total,
          reply["eof"] as? Bool == true, let data, data.utf8.count <= budget,
          let text = region.extract(data, part: .suffix)
        {
          return finish(text)
        }
        return expand()
      }
      if offset > 0, prefix.isEmpty, offset < total - Self.limit + 3,
        data == nil || data?.hasPrefix("\u{FFFD}") == true
      {
        return page(offset + 1)
      }
      guard reply["id"] as? Int == blob, reply["total"] as? Int == total,
        let data, !data.isEmpty, data.utf8.count <= min(budget, total - offset)
      else { return finish(nil) }
      let next = offset + data.utf8.count
      prefix.append(data)
      if next == total {
        finish(region.extract(prefix, part: next > prefix.utf8.count ? .suffix : .complete))
      } else if !region.fromEnd, let rows = region.extract(prefix, part: .prefix) {
        finish(rows)
      } else {
        page(next)
      }
    }
  }
}
