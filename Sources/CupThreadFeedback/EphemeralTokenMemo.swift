import Foundation

/// Process-wide, thread-safe memo of the last ephemeral token served per
/// backing store (issue #567). Without the memo, every read during such a
/// window mints a different UUID, so one logical operation that resolves
/// the identity more than once — an upload session and the submission
/// finalizing it — would present two different end-user identities to the
/// server.
///
/// Keyed by the backing store's identity (service + account for
/// Keychain-backed stores, object identity otherwise), so ``UserTokenStore/shared``
/// and every scoped store each stay self-consistent for the process lifetime
/// without ever sharing an identity across app keys. Entries are dropped
/// when a read resolves a stored identity, when a write is confirmed
/// durable, and when ``UserTokenStore/reset()`` confirms an erasure — a
/// durable or stored identity must never be shadowed by a stale memo.
final class EphemeralTokenMemo: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    /// The memoized token for `key`, minting and recording a fresh one
    /// when the memo holds none for this backing store yet.
    func serve(forKey key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let memoized = tokens[key] {
            return memoized
        }
        let fresh = UUID().uuidString.lowercased()
        tokens[key] = fresh
        return fresh
    }

    /// Forgets the ephemeral token for `key`.
    func drop(forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        tokens.removeValue(forKey: key)
    }
}
