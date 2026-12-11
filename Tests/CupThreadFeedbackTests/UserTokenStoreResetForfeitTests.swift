import Foundation
import Testing
@testable import CupThreadFeedback

/// Regression coverage for issue #648: a confirmed `reset()` on a scoped
/// `UserTokenStore(appKey:)` must forfeit legacy adoption, not just delete the
/// scoped token. Left unmarked, a pre-first-read reset lets the next
/// ``UserTokenStore/token`` read re-adopt the global legacy identity, and —
/// after an app uninstall/reinstall on iOS, visionOS, or tvOS (where
/// `UserDefaults.standard` is wiped but Keychain items survive) — silently
/// resurrects an erased, server-revoked token.
@Suite("UserTokenStore Reset Forfeits Legacy Adoption (issue #648)")
struct UserTokenStoreResetForfeitTests {

    /// An app-key-scoped install with the Keychain/UserDefaults split made
    /// explicit: everything that lives in `UserDefaults.standard` (scoped
    /// token, adoption flag, legacy plaintext mirror) sits in a wipeable
    /// domain, everything the Keychain persists (the global legacy item and
    /// the adoption-forfeit tombstone) sits in a domain that survives the
    /// simulated reinstall.
    private struct ScopedInstall {
        /// The stand-in account for the global legacy Keychain item, constant
        /// across installs.
        static let globalLegacyKey = "test.fix648.global.legacy"

        let appKey: String
        let defaults: UserDefaults
        let defaultsSuite: String
        let keychainStandIn: UserDefaults
        let keychainSuite: String
        let store: UserTokenStore

        /// Wipes the `UserDefaults` side and returns a fresh install-shaped
        /// store over the *same* persistent Keychain stand-in, mirroring an
        /// app uninstall/reinstall on iOS/visionOS/tvOS.
        func reinstall() -> ScopedInstall {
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
        ) -> ScopedInstall {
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
            return ScopedInstall(
                appKey: appKey,
                defaults: defaults,
                defaultsSuite: defaultsSuite,
                keychainStandIn: keychainStandIn,
                keychainSuite: keychainSuite,
                store: store
            )
        }
    }

    private func makeInstall(legacyGlobalToken: String? = nil) -> ScopedInstall {
        let appKey = "app_\(UUID().uuidString)"
        let defaultsSuite = "test.fix648.defaults.\(UUID().uuidString)"
        let keychainSuite = "test.fix648.keychain.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        let keychainStandIn = UserDefaults(suiteName: keychainSuite)!
        let globalLegacyKey = ScopedInstall.globalLegacyKey
        if let legacyGlobalToken {
            keychainStandIn.set(legacyGlobalToken, forKey: globalLegacyKey)
        }
        return ScopedInstall.makeStore(
            appKey: appKey,
            defaults: defaults,
            defaultsSuite: defaultsSuite,
            keychainStandIn: keychainStandIn,
            keychainSuite: keychainSuite
        )
    }

    @Test func confirmedResetBeforeFirstReadForfeitsScopedLegacyAdoption() {
        let legacy = UUID().uuidString.lowercased()
        let install = makeInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // The scoped store was never read, so its backing item is absent and
        // the deletion confirms trivially — yet the legacy identity must not
        // be adopted afterwards.
        #expect(install.store.reset())
        #expect(install.keychainStandIn.string(forKey: ScopedInstall.globalLegacyKey) == legacy)

        let fresh = install.store.token
        #expect(UUID(uuidString: fresh) != nil)
        #expect(fresh != legacy)
        #expect(install.keychainStandIn.string(forKey: ScopedInstall.globalLegacyKey) == legacy)
        #expect(install.defaults.bool(forKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey)))
    }

    @Test func erasedLegacyTokenDoesNotResurrectAfterReinstall() {
        let legacy = UUID().uuidString.lowercased()
        let install = makeInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // First launch adopts the legacy identity, mirroring an upgraded user.
        #expect(install.store.token == legacy)

        // eraseMyData → confirmed reset: the server revoked the token and the
        // scoped item is gone.
        #expect(install.store.reset())

        // Uninstall/reinstall: UserDefaults.standard is wiped, the Keychain
        // (global legacy item + forfeit tombstone) survives.
        let reinstalled = install.reinstall()
        defer { reinstalled.defaults.removePersistentDomain(forName: reinstalled.defaultsSuite) }

        let fresh = reinstalled.store.token
        #expect(UUID(uuidString: fresh) != nil)
        #expect(fresh != legacy)
        // The (server-revoked) global legacy item is left untouched for
        // sibling app keys; only this store's adoption is forfeited.
        #expect(reinstalled.keychainStandIn.string(forKey: ScopedInstall.globalLegacyKey) == legacy)
    }

    @Test func tombstoneAloneBlocksAdoptionWithoutTheUserDefaultsFlag() {
        let legacy = UUID().uuidString.lowercased()
        let install = makeInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // Simulate an install where only the tombstone survived (flag never
        // committed): adoption is forfeited by the tombstone alone.
        install.keychainStandIn.set(
            "forfeited",
            forKey: UserTokenStore.legacyForfeitAccount(for: install.appKey)
        )
        #expect(!install.defaults.bool(forKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey)))

        let fresh = install.store.token
        #expect(UUID(uuidString: fresh) != nil)
        #expect(fresh != legacy)
    }

    @Test func unconfirmedResetKeepsAdoptionRetryable() {
        let legacy = UUID().uuidString.lowercased()
        let install = makeInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // Swap in a backing store whose deletions never confirm (locked
        // Keychain): the reset fails and must not forfeit anything.
        let refusing = RefusingDeleteStorageDouble()
        let store = UserTokenStore(
            storage: refusing,
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: ScopedInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey),
            legacyAdoptionForfeitStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: UserTokenStore.legacyForfeitAccount(for: install.appKey)
            )
        )

        #expect(!store.reset())
        // The failed reset lost nothing: the legacy identity still resolves.
        #expect(store.token == legacy)
        #expect(
            install.keychainStandIn.string(
                forKey: UserTokenStore.legacyForfeitAccount(for: install.appKey)
            ) == nil
        )
    }

    @Test func unreadableForfeitTombstoneSuspendsAdoption() {
        let legacy = UUID().uuidString.lowercased()
        let install = makeInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // A tombstone that cannot be read (locked Keychain) cannot prove the
        // forfeiture did not happen, so adoption is suspended for the read
        // instead of risking a resurrection.
        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: install.defaults,
                key: UserTokenStore.scopedKey(for: install.appKey)
            ),
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: ScopedInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey),
            legacyAdoptionForfeitStore: InaccessibleReadStorageDouble()
        )

        let first = store.token
        #expect(first != legacy)
        // Nothing was minted or persisted behind the unreadable tombstone;
        // every read serves the same process-stable ephemeral token.
        #expect(store.token == first)
        #expect(
            install.defaults.string(forKey: UserTokenStore.scopedKey(for: install.appKey)) == nil
        )
    }

    @Test func forfeitTombstonesLiveInTheirOwnServiceAndTrimLikeScopedKeys() {
        // Tombstones must never share an account with a scoped token: app
        // keys may contain dots, so `app_x`'s tombstone would otherwise equal
        // `app_x.legacyAdopted`'s token account (CodeRabbit finding on #664).
        // A dedicated service makes the two namespaces disjoint by
        // construction, and the account still trims like
        // ``UserTokenStore/scopedKey(for:)`` (SEC-22).
        #expect(
            UserTokenStore.legacyForfeitService != KeychainTokenStorage.defaultService,
            "tombstones must not share the token service"
        )
        #expect(
            UserTokenStore.legacyForfeitAccount(for: "app_x")
                == UserTokenStore.scopedKey(for: "app_x")
        )
        // Even though the account matches a scoped account's shape, the
        // service differs, so a dotted app key cannot alias a tombstone.
        #expect(
            UserTokenStore.legacyForfeitAccount(for: "  app_x ")
                == UserTokenStore.legacyForfeitAccount(for: "app_x")
        )
    }

    @Test func unconfirmedForfeitTombstoneMakesResetReportFailure() {
        // The scoped deletion confirms, but the tombstone write does not:
        // the reset is not durable across a reinstall, so it must report
        // failure (the caller keeps its cleanup pending) while the
        // UserDefaults flag still blocks adoption for this install.
        let legacy = UUID().uuidString.lowercased()
        let install = makeInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        let refusingTombstone = RefusingSaveStorageDouble()
        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: install.defaults,
                key: UserTokenStore.scopedKey(for: install.appKey)
            ),
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: ScopedInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey),
            legacyAdoptionForfeitStore: refusingTombstone
        )

        #expect(!store.reset(), "a reset without a durable tombstone must report failure")
        #expect(install.defaults.bool(forKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey)))

        // This install is still protected: the committed flag blocks adoption.
        let fresh = store.token
        #expect(fresh != legacy)
        // Retrying once the Keychain accepts the tombstone makes the reset
        // durable and reports success.
        refusingTombstone.acceptsWrites = true
        #expect(store.reset())
        #expect(refusingTombstone.storedValue == "forfeited")
    }
}

/// Storage double whose deletions never confirm, standing in for a Keychain
/// whose `SecItemDelete` keeps failing (e.g. `errSecInteractionNotAllowed`).
private final class RefusingDeleteStorageDouble: TokenStorage, @unchecked Sendable {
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

/// Storage double that refuses every write until `acceptsWrites` is set,
/// standing in for a Keychain that cannot confirm the forfeit tombstone
/// (locked before first unlock).
private final class RefusingSaveStorageDouble: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var accepting = false
    private(set) var storedValue: String?

    /// Lets subsequent writes succeed (e.g. the device unlocked).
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

/// Storage double whose reads never confirm, standing in for an item that is
/// present but unreadable (SEC-7).
private final class InaccessibleReadStorageDouble: TokenStorage, @unchecked Sendable {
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
