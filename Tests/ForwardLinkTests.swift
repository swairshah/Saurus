import AppKit
import Testing

@testable import Saurus

@Test func forwardInputAndURLRewriting() throws {
  let bare = try #require(ForwardDestination(" 3200 "))
  #expect(bare.loopback && bare.address == "localhost:3200" && bare.local == 0)
  #expect(ForwardDestination("9080:3000") == ForwardDestination("3000", local: 9080))
  #expect(ForwardDestination("SERVER.test:8000")?.address == "server.test:8000")
  #expect(ForwardDestination("[::1]:8081")?.address == "[::1]:8081")
  #expect(ForwardDestination("http://server.test")?.port == 80)
  let link = try #require(ForwardDestination("https://[::1]/dir%2Fname/?k=a%20b&k=2#frag"))
  #expect(link.port == 443 && link.loopback)
  #expect(
    OpenDestination.parse(link.url.absoluteString, remote: true, policy: "never")
      == .forward(link.url, 443))
  #expect(
    ForwardDestination.localURL(link.url, port: 9200)?.absoluteString
      == "https://localhost:9200/dir%2Fname/?k=a%20b&k=2#frag")
  for raw in [
    "", "0", "65536", "-50", "0:3000", "80:70000", "invalid", "http://localhost:",
    "host:port", "one..two:443", "file:///tmp", "ssh://user@host:22", "http://user:pwd@host:80",
    "http://localhost:3000\n--bind", "http://:3000", "host:80:90", "a b:5000",
  ] {
    #expect(ForwardDestination(raw) == nil, "Unexpected target \(raw)")
  }
}
