import Foundation

extension Workspace {
  var remoteServers: [Host] {
    var labels = Set<String>()
    return hosts.filter {
      $0 !== local && $0.connected && !$0.label.isEmpty && labels.insert($0.label).inserted
    }
  }

  func actionContext(_ params: inout Object, session: String?, block: String?) {
    let peers = remoteServers
    params["servers"] = peers.map { ["name": $0.label, "id": $0.id] }
    if host !== local {
      guard peers.contains(where: { $0 === host }) else { return }
      params["server"] = host.label
    }
    params["session_id"] = session?.nonempty
    if params["session_id"] != nil { params["block_id"] = block?.nonempty }
  }

  func routeRequest(_ payload: Object, from source: Host) {
    let call = payload.text("call_id")
    guard let original = source.bridge, !call.isEmpty else { return }
    func answer(_ response: Object) {
      guard source.bridge === original else { return }
      var reply: Object = ["call_id": call]
      if let error = response["error"] as? Object {
        reply["error"] = [
          "code": error.text("code").nonempty ?? "internal",
          "message": error.text("message").nonempty ?? "Request failed",
        ]
      } else {
        reply["result"] = response["payload"] ?? NSNull()
      }
      source.call("client.reply", reply)
    }
    let method = payload.text("method")
    // Only our local configuration can direct calls to an already-connected
    // server. A remote peer must never be able to use this Mac as a relay.
    guard source === local,
      let target = remoteServers.first(where: { $0.id == payload.text("server") }),
      let bridge = target.bridge,
      [
        "session.", "block.", "com.superlogical.", "server.", "target.", "block_creator.",
        "client.",
      ].contains(where: { method.hasPrefix($0) })
    else {
      answer([
        "error": [
          "code": "refused", "message": "The host is unavailable or the call cannot be forwarded.",
        ]
      ])
      return
    }
    let token = UUID().uuidString
    target.routes[token] = answer
    bridge.send(method, payload.object("args"), id: token)
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak target] in
      target?.routes.removeValue(forKey: token)
    }
  }
}
extension Host {
  func cancelRoutes() {
    let work = routes
    routes.removeAll()
    for answer in work.values {
      answer(["error": ["code": "client_unavailable", "message": "The other host disconnected."]])
    }
  }
}
