import Testing

@testable import Saurus

@Test func recognizeServerCapabilities() {
  let help: Object = [
    "methods": [
      ["name": "server.status"],
      [
        "name": "server.tailscale.enable",
        "input_schema": ["properties": ["outbound": ["type": "boolean"]]],
      ],
    ]
  ]
  #expect(TailnetPolicy.supports(help))
  #expect(!TailnetPolicy.supports(["methods": [["name": "server.tailscale.enable"]]]))
  let disabled = TailnetPolicy(
    status: [
      "instance_id": "local", "tailscale": ["state": "disabled", "allow_tailnet_members": false],
      "listeners": [
        ["transport": "https", "endpoint": "https://host.invalid"],
        ["transport": "unix", "endpoint": "unix:///tmp/sample.sock", "primary": true],
      ],
    ], supportsOutbound: true)
  #expect(disabled.endpoint == "unix:///tmp/sample.sock")
  #expect(disabled.change(.outbound, to: true) == nil)
  #expect(disabled.change(.members, to: true) == nil)
}

@Test func updateOnlySelectedTailnetPolicy() throws {
  var status: Object = [
    "instance_id": "local",
    "tailscale": ["state": "running", "allow_tailnet_members": false, "outbound": true],
  ]
  let old = TailnetPolicy(status: status, supportsOutbound: false)
  #expect(old.change(.outbound, to: true) == nil)
  let other = TailnetPolicy(status: status, supportsOutbound: true)
  let (method, args) = try #require(other.change(.members, to: true))
  #expect(method == "server.tailscale.enable")
  #expect(args["allow_tailnet_members"] as? Bool == true)
  #expect(args["outbound"] as? Bool == true)
  let (_, restricted) = try #require(other.change(.outbound, to: false))
  #expect(restricted["allow_tailnet_members"] as? Bool == false)
  #expect(restricted["outbound"] as? Bool == false)
  status["name"] = "saurus"
  let local = TailnetPolicy(status: status, supportsOutbound: true)
  let (name, switchValue) = try #require(local.change(.outbound, to: false))
  #expect(name == "saurus.tailnet.policy")
  #expect(switchValue.text("field") == "outbound")
  #expect(switchValue["value"] as? Bool == false)
  #expect(switchValue.text("instance_id") == "local")
  #expect(switchValue["allow_tailnet_members"] == nil)
}
