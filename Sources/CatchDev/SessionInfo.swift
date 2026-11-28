import Foundation

/// A per-launch ("session") identifier, minted at first use and stable until the process ends
/// or ``CatchDev/reset()`` starts a new one. Attached to every report as the
/// `catchdev.sessionId` diagnostic so multiple reports from one app run can be correlated in
/// the dashboard. Foundation-only, so it works on every platform and is trivial to test.
enum SessionInfo {
    private static let lock = NSLock()
    private static var current = makeId()

    /// Format `ses_<16 lowercase hex>`, e.g. `ses_2f9100ab4c7d1e88`.
    static var sessionId: String {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// Start a new session. `reset()` calls it at sign-out, so the reports sent before and
    /// after can't be linked by their session id.
    static func rotate() {
        lock.lock(); defer { lock.unlock() }
        current = makeId()
    }

    private static func makeId() -> String {
        let hex = UUID().uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()
            .prefix(16)
        return "ses_\(hex)"
    }
}
