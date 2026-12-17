import Foundation

typealias Object = [String: Any]
extension Dictionary where Key == String, Value == Any {
  func text(_ key: String) -> String { self[key] as? String ?? "" }
  func object(_ key: String) -> Object { self[key] as? Object ?? [:] }
  func rows(_ key: String) -> [Object] { self[key] as? [Object] ?? [] }
}
extension String {
  var nonempty: String? { isEmpty ? nil : self }
  var shortPath: String { (self as NSString).abbreviatingWithTildeInPath }
}
