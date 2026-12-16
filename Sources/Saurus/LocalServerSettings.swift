import SwiftUI

struct TailnetPolicy {
  enum Field: String {
    case outbound
    case members = "allow_tailnet_members"
  }

  static let title = "Connect through this server’s Tailscale"
  let status: Object
  let supportsOutbound: Bool
  var tail: Object { status.object("tailscale") }
  var instance: String { status.text("instance_id") }
  var active: Bool {
    !instance.isEmpty && !["", "disabled"].contains(tail.text("state"))
      && tail["allow_tailnet_members"] is Bool
  }
  var members: Bool { tail[Field.members.rawValue] as? Bool == true }
  var outbound: Bool { tail[Field.outbound.rawValue] as? Bool == true }
  var endpoint: String {
    if let path = status.text("endpoint").nonempty, path.hasPrefix("unix://") { return path }
    let unix = status.rows("listeners").filter { $0.text("transport") == "unix" }
    return (unix.first { $0["primary"] as? Bool == true } ?? unix.first)?.text("endpoint") ?? ""
  }
  static func supports(_ help: Object) -> Bool {
    let enable = help.rows("methods").first { $0.text("name") == "server.tailscale.enable" }
    let fields = enable?.object("input_schema").object("properties")
    return fields?.object("outbound").text("type") == "boolean"
  }

  func change(_ field: Field, to value: Bool) -> (String, Object)? {
    guard active, field != .outbound || supportsOutbound else { return nil }
    if status.text("name") == "saurus" {
      return (
        "saurus.tailnet.policy",
        [
          "field": field.rawValue, "value": value, "instance_id": instance,
        ]
      )
    }
    // Rex applies both switches on every enable. Preserve the other switch.
    var args: Object = ["allow_tailnet_members": members]
    if supportsOutbound { args["outbound"] = outbound }
    args[field.rawValue] = value
    return ("server.tailscale.enable", args)
  }
}

@MainActor
final class LocalServerSettings: ObservableObject {
  @Published private(set) var status = Object()
  @Published private(set) var capable: Bool?
  @Published private(set) var changing = false
  @Published private(set) var issue = ""
  private var invitation: PairingInvitation?
  private var refreshID = 0
  private var receivedID = 0
  init(status: Object = [:]) { self.status = status }
  var pairingLink: String? {
    guard let invitation, invitation.isCurrent(status) else { return nil }
    return invitation.link
  }
  private weak var connection: Bridge?
  private var token = UUID()
  var policy: TailnetPolicy { TailnetPolicy(status: status, supportsOutbound: capable == true) }

  func refresh(_ host: Host) {
    if !host.connected || connection !== host.bridge {
      connection = host.bridge
      token = UUID()
      invitation = nil
      capable = nil
      changing = false
      status = [:]
      issue = ""
    }
    guard host.connected, !changing else { return }
    let requested = token
    refreshID += 1
    let id = refreshID
    let generation = host.connectionGeneration
    host.call(host.statusMethod) { [weak self, weak host] data in
      guard let self, requested == self.token, self.receivedID < id,
        host?.connectionGeneration == generation
      else { return }
      self.receivedID = id
      if self.invitation?.isCurrent(data) != true { self.invitation = nil }
      self.status = data
    }
    if capable == nil {
      host.call("help.all") { [weak self] data in
        guard let self, requested == self.token else { return }
        self.capable = TailnetPolicy.supports(data)
      }
    }
  }

  func watch(_ host: Host) async {
    while !Task.isCancelled {
      refresh(host)
      try? await Task.sleep(for: .seconds(2))
    }
  }

  private func request(
    _ host: Host, _ method: String, _ params: Object, _ receive: @escaping (Object) -> Void
  ) {
    guard let bridge = host.bridge else { return }
    let operation = token
    let id = UUID().uuidString
    host.routes[id] = { [weak self] message in
      guard let self, self.token == operation else { return }
      if let result = message["payload"] as? Object {
        receive(result)
      } else {
        self.issue =
          message.object("error").text("message").nonempty
          ?? "The server didn’t respond. Check its status and try again."
        self.changing = false
      }
    }
    bridge.send(method, params, id: id)
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak host] in
      host?.routes.removeValue(forKey: id)?([:])
    }
  }

  func send(_ op: String, _ args: Object = [:], on host: Host) {
    guard host.connected, host.bridge != nil, host.bridge === connection, !changing else { return }
    if op == "pairing.open" {
      guard case .ready = PairingStep(connected: true, status: status),
        status.object("pairing").text("open_until").isEmpty
      else { return }
    }
    changing = true
    issue = ""
    token = UUID()
    request(host, "server." + op, args) { [weak self, weak host] result in
      guard let self, let host else { return }
      if let tail = result["tailscale"] as? Object { self.status["tailscale"] = tail }
      if let pairing = result["pairing"] as? Object {
        if op == "pairing.open" {
          self.invitation = PairingInvitation(result: result, instance: self.policy.instance)
        }
        self.status["pairing"] = pairing
      }
      if self.invitation?.isCurrent(self.status) != true { self.invitation = nil }
      self.changing = false
      self.refresh(host)
    }
  }

  func change(_ field: TailnetPolicy.Field, to value: Bool, on host: Host) {
    guard host.connected, let bridge = host.bridge, bridge === connection,
      !changing, policy.change(field, to: value) != nil
    else { return }
    changing = true
    issue = ""
    let expected = policy
    token = UUID()
    request(host, host.statusMethod, [:]) { [weak self] current in
      guard let self else { return }
      self.status = current
      guard self.policy.instance == expected.instance, self.policy.members == expected.members,
        self.policy.outbound == expected.outbound, host.bridge === bridge,
        let (method, params) = self.policy.change(field, to: value)
      else {
        self.changing = false
        self.issue = "The server settings changed. Review them and try again."
        return
      }
      self.request(host, method, params) { [weak self] answer in
        guard let self else { return }
        self.status["tailscale"] = answer.object("tailscale")
        self.changing = false
        self.refresh(host)
      }
    }
  }
}
