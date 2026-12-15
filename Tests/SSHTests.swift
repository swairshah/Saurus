import Foundation
import Testing

@testable import Saurus

@Test func agentEnvironments() throws {
  let original = ["SSH_AUTH_SOCK": "/original", "PATH": "/bin"]
  let system = SSHAgent([:])
  #expect(try system.environment(for: "host", base: original)?["SSH_AUTH_SOCK"] == "/original")
  for provider in SSHAgent.choices {
    let selected = SSHAgent(
      ["remote_hosts.ssh.agent": provider, "remote_hosts.ssh.custom_path": "~/with spaces/test"],
      home: "/example", exists: { _ in false })
    #expect(try selected.environment(for: "", base: original) == nil)
    #expect(try selected.environment(for: "unix:///private/socket", base: original) == nil)
    #expect(try selected.environment(for: "https://example", base: original) == nil)
    let env = try #require(try selected.environment(for: "ssh://test", base: original))
    #expect(env["PATH"] == "/bin")
    #expect(env["SAURUS_SSH_BATCH"] == "1")
    #expect(env["SAURUS_SSH_AGENT_SOCKET"] == selected.path)
    if provider != "system" { #expect(env["SSH_AUTH_SOCK"] == selected.path) }
    if provider == "custom" { #expect(selected.path == "/example/with spaces/test") }
  }
  let custom = SSHAgent(["remote_hosts.ssh.custom_path": "~/custom"], home: "/example")
  #expect(custom.name == "custom")
  #expect(custom.path == "/example/custom")
  let invalid = SSHAgent(["remote_hosts.ssh.agent": "custom"])
  #expect(throws: SSHAgent.InvalidPath.self) {
    try invalid.environment(for: "example", base: original)
  }
}
