// Generate a development signing seed without touching the login keychain.
// Only the public half is printed. The seed is never copied into a release.
import CryptoKit
import Darwin
import Foundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let file = FileManager.default
if !file.fileExists(atPath: url.path) {
  guard CommandLine.arguments.contains("--generate") else {
    fputs("The specified update signing key is missing.\n", stderr)
    exit(1)
  }
  try file.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
    attributes: [.posixPermissions: 0o700])
  let bytes = Curve25519.Signing.PrivateKey().rawRepresentation
  let prior = umask(0o077)
  try bytes.base64EncodedData().write(to: url, options: [.withoutOverwriting])
  umask(prior)
}
let attrs = try file.attributesOfItem(atPath: url.path)
guard attrs[.type] as? FileAttributeType == .typeRegular,
  let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
  let raw = Data(base64Encoded: try String(contentsOf: url, encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 32
else {
  fputs("Use a private, owner-only file containing a base64 Ed25519 seed.\n", stderr)
  exit(1)
}
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
print(key.publicKey.rawRepresentation.base64EncodedString())
