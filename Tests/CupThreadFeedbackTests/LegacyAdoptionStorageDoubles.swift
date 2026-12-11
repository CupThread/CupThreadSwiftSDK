import Foundation
import Security
@testable import CupThreadFeedback

// MARK: - Storage doubles for the legacy-adoption erasure regressions

// Internal (module-wide) so the combined #656/#648 erasure suite stays under
// the file-length limit. Names are prefixed to stay clear of the file-private
// doubles in the neighbouring reset/forfeit and inaccessible-identity suites.

/// Storage double whose deletions never confirm, standing in for a Keychain
/// whose `SecItemDelete` keeps failing (e.g. `errSecInteractionNotAllowed`).
final class ErasureRefusingDeleteStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func save(_ token: String) {
        _ = saveConfirmed(token)
    }

    @discardableResult
    func saveConfirmed(_ token: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        stored = token
        return true
    }

    func delete() {
        lock.lock()
        defer { lock.unlock() }
        stored = nil
    }

    @discardableResult
    func deleteConfirmed() -> Bool { false }
}

/// Storage double whose reads never confirm, standing in for an item that is
/// present but unreadable (SEC-7).
final class ErasureInaccessibleReadStorage: TokenStorage, @unchecked Sendable {
    func load() -> String? { nil }

    func loadResult() -> TokenLoadResult { .inaccessible(errSecInteractionNotAllowed) }

    func save(_ token: String) {
        _ = saveConfirmed(token)
    }

    @discardableResult
    func saveConfirmed(_ token: String) -> Bool { true }

    func delete() {}

    @discardableResult
    func deleteConfirmed() -> Bool { true }
}

/// Storage double that refuses every write until `acceptsWrites` is set,
/// standing in for a Keychain that cannot confirm the forfeit tombstone
/// (locked before first unlock).
final class ErasureRefusingSaveStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var accepting = false
    private var storedValue: String?

    /// The persisted value, for assertions.
    var stored: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    var acceptsWrites: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return accepting
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            accepting = newValue
        }
    }

    func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func save(_ token: String) {
        _ = saveConfirmed(token)
    }

    @discardableResult
    func saveConfirmed(_ token: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard accepting else { return false }
        storedValue = token
        return true
    }

    func delete() {
        lock.lock()
        defer { lock.unlock() }
        storedValue = nil
    }

    @discardableResult
    func deleteConfirmed() -> Bool {
        delete()
        return true
    }
}

/// Storage double that refuses its first write and accepts the rest,
/// standing in for a tombstone write that fails once and then succeeds.
final class ErasureRefuseFirstSaveStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts = 0
    private var storedValue: String?

    var stored: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func save(_ token: String) {
        _ = saveConfirmed(token)
    }

    @discardableResult
    func saveConfirmed(_ token: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        attempts += 1
        guard attempts > 1 else { return false }
        storedValue = token
        return true
    }

    func delete() {
        lock.lock()
        defer { lock.unlock() }
        storedValue = nil
    }

    @discardableResult
    func deleteConfirmed() -> Bool {
        delete()
        return true
    }
}
