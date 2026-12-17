import Foundation
import os

// Unified logging for failures that are otherwise silent. Log the kind of
// failure and the error only. Never pass terminal contents, typed input,
// credentials or other user data to these loggers.
enum Log {
  static let fallbackSubsystem = "local.saurus.terminal"
  static let subsystem = Bundle.main.bundleIdentifier ?? fallbackSubsystem

  static let transport = Logger(subsystem: subsystem, category: "transport")
  static let hosts = Logger(subsystem: subsystem, category: "hosts")
  static let shortcuts = Logger(subsystem: subsystem, category: "shortcuts")
  static let canvas = Logger(subsystem: subsystem, category: "canvas")
  static let actions = Logger(subsystem: subsystem, category: "actions")
  static let paths = Logger(subsystem: subsystem, category: "paths")

  // Equivalent to `try? JSONDecoder().decode(...)`, with the failure recorded.
  // `what` names the stored value. It must be a literal, never user data.
  static func decode<T: Decodable>(
    _ type: T.Type, from data: Data, _ what: StaticString, _ log: Logger
  ) -> T? {
    do {
      return try JSONDecoder().decode(type, from: data)
    } catch {
      log.error(
        "Could not decode \(what.description, privacy: .public) (\(data.count) bytes): \(Self.kind(error), privacy: .public)"
      )
      return nil
    }
  }

  // Equivalent to `try? JSONEncoder().encode(...)`, with the failure recorded.
  static func encode<T: Encodable>(_ value: T, _ what: StaticString, _ log: Logger) -> Data? {
    do {
      return try JSONEncoder().encode(value)
    } catch {
      log.error(
        "Could not encode \(what.description, privacy: .public): \(Self.kind(error), privacy: .public)"
      )
      return nil
    }
  }

  // The type and case of an error without its payload. A decoding error's
  // description can quote the stored value, so it stays out of the log.
  static func kind(_ error: Error) -> String {
    switch error {
    case DecodingError.dataCorrupted: return "DecodingError.dataCorrupted"
    case DecodingError.keyNotFound: return "DecodingError.keyNotFound"
    case DecodingError.typeMismatch: return "DecodingError.typeMismatch"
    case DecodingError.valueNotFound: return "DecodingError.valueNotFound"
    case EncodingError.invalidValue: return "EncodingError.invalidValue"
    default:
      let error = error as NSError
      return "\(error.domain) \(error.code)"
    }
  }
}
