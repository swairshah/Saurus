import CoreImage
import Testing

@testable import Saurus

@Test @MainActor func pairCodeRoundTrip() throws {
  let detector = try #require(
    CIDetector(
      ofType: CIDetectorTypeQRCode, context: nil,
      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
  for value in [
    "https://mac.tail.ts.net", "https://saurus-workstation.example-tailnet.ts.net",
    "saurus://pair?a=https%3A%2F%2Fsaurus.example.ts.net&n=Work+Mac&t="
      + String(repeating: "aca3_", count: 10),
    "https://apps.apple.com/us/app/rex/id1234567890",
  ] {
    for scale in [1, 2] {
      let code = try #require(PairCode.image(value, scale: scale))
      #expect(code.width == 230 * scale && code.height == code.width)
      let scanned = detector.features(in: CIImage(cgImage: code)).compactMap {
        ($0 as? CIQRCodeFeature)?.messageString
      }
      #expect(scanned == [value], "Scale \(scale), \(value.utf8.count) bytes")
    }
  }
  #expect(PairCode.image("", scale: 1) == nil)
  #expect(PairCode.image(String(repeating: "a", count: 1300), scale: 2) == nil)
}
