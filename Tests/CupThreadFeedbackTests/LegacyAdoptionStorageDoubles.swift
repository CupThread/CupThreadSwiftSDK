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

/// An app-key-scoped install with the Keychain/UserDefaults split made
/// explicit, mirroring ``UserTokenStoreResetForfeitTests``: everything in
/// `UserDefaults.standard` (scoped token, adoption flag, legacy plaintext
/// mirror) is wipeable, everything the Keychain persists (the global
/// legacy item and the forfeit tombstone) survives a reinstall.
struct LegacyAdoptionInstall {
    static let globalLegacyKey = "test.fix656.global.legacy"

    let appKey: String
    let defaults: UserDefaults
    let defaultsSuite: String
    let keychainStandIn: UserDefaults
    let keychainSuite: String
    let store: UserTokenStore

    /// Wipes the `UserDefaults` side and returns a fresh install-shaped
    /// store over the *same* persistent Keychain stand-in, mirroring an
    /// app uninstall/reinstall on iOS/visionOS/tvOS.
    func reinstall() -> LegacyAdoptionInstall {
        defaults.removePersistentDomain(forName: defaultsSuite)
        let freshDefaults = UserDefaults(suiteName: defaultsSuite)!
        return Self.makeStore(
            appKey: appKey,
            defaults: freshDefaults,
            defaultsSuite: defaultsSuite,
            keychainStandIn: keychainStandIn,
            keychainSuite: keychainSuite
        )
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: defaultsSuite)
        keychainStandIn.removePersistentDomain(forName: keychainSuite)
    }

    static func makeStore(
        appKey: String,
        defaults: UserDefaults,
        defaultsSuite: String,
        keychainStandIn: UserDefaults,
        keychainSuite: String
    ) -> LegacyAdoptionInstall {
        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: defaults,
                key: UserTokenStore.scopedKey(for: appKey)
            ),
            legacyUserDefaults: defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: keychainStandIn,
                key: globalLegacyKey
            ),
            adoptionDefaults: defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: appKey),
            legacyAdoptionForfeitStore: UserDefaultsTokenStorage(
                userDefaults: keychainStandIn,
                key: UserTokenStore.legacyForfeitAccount(for: appKey)
            )
        )
        return LegacyAdoptionInstall(
            appKey: appKey,
            defaults: defaults,
            defaultsSuite: defaultsSuite,
            keychainStandIn: keychainStandIn,
            keychainSuite: keychainSuite,
            store: store
        )
    }

    var globalLegacyToken: String? {
        keychainStandIn.string(forKey: Self.globalLegacyKey)
    }

    var adoptionFlag: Bool {
        defaults.bool(forKey: UserTokenStore.legacyAdoptionFlagKey(for: appKey))
    }

    var forfeitTombstone: String? {
        keychainStandIn.string(forKey: UserTokenStore.legacyForfeitAccount(for: appKey))
    }
}

func makeLegacyAdoptionInstall(legacyGlobalToken: String? = nil) -> LegacyAdoptionInstall {
    let appKey = "app_\(UUID().uuidString)"
    let defaultsSuite = "test.fix656.defaults.\(UUID().uuidString)"
    let keychainSuite = "test.fix656.keychain.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: defaultsSuite)!
    let keychainStandIn = UserDefaults(suiteName: keychainSuite)!
    if let legacyGlobalToken {
        keychainStandIn.set(legacyGlobalToken, forKey: LegacyAdoptionInstall.globalLegacyKey)
    }
    return LegacyAdoptionInstall.makeStore(
        appKey: appKey,
        defaults: defaults,
        defaultsSuite: defaultsSuite,
        keychainStandIn: keychainStandIn,
        keychainSuite: keychainSuite
    )
}
