import Foundation

/// Polls `ready` until it holds, the way every desktop and unit test waits
/// for asynchronous state.
///
/// The condition is checked up to `attempts` times with one `interval` sleep
/// after each failed check, so the budget is `attempts × interval` plus the
/// time the checks take. After the last sleep the condition is not checked
/// again: `failure` is evaluated (only then, so it can describe the state
/// at the moment of the timeout) and thrown as the domain of an `NSError`
/// with code 1.
///
/// The helper runs on the caller's actor, so a `@MainActor` test can read
/// its own state in both closures.
func poll(
  attempts: Int, every interval: Duration,
  isolation: isolated (any Actor)? = #isolation,
  until ready: () -> Bool, failure: () -> String
) async throws {
  for _ in 0..<attempts {
    if ready() { return }
    try await Task.sleep(for: interval)
  }
  throw NSError(domain: failure(), code: 1)
}
