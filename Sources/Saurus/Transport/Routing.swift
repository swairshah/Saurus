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
      target.bridge != nil,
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
    target.request(
      method, payload.object("args"), timeout: RequestTimeout.call, reply: answer)
  }
}
// How long a routed request waits before its route is dropped.
enum RequestTimeout {
  // One page of terminal text or a canvas sample.
  static let terminalRead: TimeInterval = 6
  // A single settings change on the local server.
  static let settingsChange: TimeInterval = 8
  // A forwarded call, a status probe or a host record.
  static let call: TimeInterval = 10
  // A server operation that may restart listeners or reload configuration.
  static let serverOperation: TimeInterval = 15
  // An automation command, which may launch a program first.
  static let automation: TimeInterval = 45
}

extension Host {
  // Send a request and deliver the server's whole response message to
  // `reply` at most once. Returns false without registering anything when
  // there is no bridge.
  //
  // Each route has a unique ID. `cancelRoutes` answers and removes every
  // route when the connection ends, so a late timer or a reply addressed to
  // an earlier connection finds nothing to call. With `sameConnection`, a
  // reply is also dropped unless this host is still on the connection that
  // sent the request. That includes the answer from `cancelRoutes`.
  //
  // At `deadline` the route is removed. `expired`, when given, is then
  // delivered to `reply` in place of a response.
  @discardableResult
  func request(
    _ method: String, _ args: Object?, id: String = UUID().uuidString,
    deadline: DispatchTime? = nil, expired: Object? = nil, sameConnection: Bool = false,
    reply: @escaping (Object) -> Void
  ) -> Bool {
    guard let bridge else { return false }
    if sameConnection {
      let generation = connectionGeneration
      routes[id] = { [weak self] message in
        guard let self, connected, connectionGeneration == generation else { return }
        reply(message)
      }
    } else {
      routes[id] = reply
    }
    bridge.send(method, args, id: id)
    if let deadline {
      DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
        let reply = self?.routes.removeValue(forKey: id)
        if let expired { reply?(expired) }
      }
    }
    return true
  }

  @discardableResult
  func request(
    _ method: String, _ args: Object?, id: String = UUID().uuidString,
    timeout: TimeInterval, expired: Object? = nil, reply: @escaping (Object) -> Void
  ) -> Bool {
    request(method, args, id: id, deadline: .now() + timeout, expired: expired, reply: reply)
  }

  func cancelRoutes() {
    let work = routes
    routes.removeAll()
    for answer in work.values {
      answer(["error": ["code": "client_unavailable", "message": "The other host disconnected."]])
    }
  }
}
