import Foundation

enum PairingStep: Equatable {
  case offline, checking, disabled, starting, approval, https
  case signIn(URL?)
  case problem(String)
  case ready(String)

  init(connected: Bool, status: Object) {
    guard connected else {
      self = .offline
      return
    }
    let tail = status.object("tailscale")
    let state = tail.text("state")
    if state.isEmpty {
      self = .checking
      return
    }
    if state == "disabled" {
      self = .disabled
      return
    }
    if state == "needs_machine_approval" {
      self = .approval
      return
    }
    let login = Self.httpsURL(tail.text("auth_url"))
    if state == "needs_login" || (login != nil && state != "running") {
      self = .signIn(login)
      return
    }
    if let message = tail.text("error").nonempty {
      self = .problem(message)
      return
    }
    guard state == "running" else {
      self = .starting
      return
    }
    let https = tail.object("https")
    guard https.text("state") == "available",
      let url = Self.httpsURL(https.text("url")),
      ["", "/"].contains(url.path), url.query == nil, url.fragment == nil
    else {
      self = .https
      return
    }
    self = .ready(url.absoluteString)
  }

  private static func httpsURL(_ text: String) -> URL? {
    guard let url = URL(string: text), url.scheme == "https", url.host?.isEmpty == false,
      url.user == nil, url.password == nil
    else { return nil }
    return url
  }
}

// The one-time link is returned only by pairing.open. A status refresh from
// another window may refer to an entirely different invitation.
struct PairingInvitation {
  let link: String
  let instance: String
  let until: String
  let endpoint: String
  let expiry: Date

  init?(result: Object, instance: String) {
    let link = result.text("link")
    let until = result.object("pairing").text("open_until")
    guard !instance.isEmpty, let parts = URLComponents(string: link),
      parts.scheme == "saurus", parts.host == "pair",
      let endpoint = parts.queryItems?.first(where: { $0.name == "a" })?.value,
      parts.queryItems?.first(where: { $0.name == "t" })?.value?.isEmpty == false,
      let expiry = serverDate(until)
    else { return nil }
    self.link = link
    self.instance = instance
    self.until = until
    self.endpoint = endpoint
    self.expiry = expiry
  }

  func isCurrent(_ status: Object, now: Date = .now) -> Bool {
    now < expiry && instance == status.text("instance_id")
      && until == status.object("pairing").text("open_until")
      && PairingStep(connected: true, status: status) == .ready(endpoint)
  }
}
