import Foundation
import Security
import Testing
@testable import CupThreadFeedback

// MARK: - eraseMyData(store:) refuses to guess the identity (issue #656)

/// Regression coverage for issue #656: when the identity backing store (or a
/// legacy adoption source) cannot be read, `eraseMyData(store:)` must throw
/// instead of erasing a freshly minted ephemeral UUID — which either silently
/// reports a success that erased nothing, or lets the follow-up local cleanup
/// destroy a stored-but-unreadable identity whose server data can then never
/// be erased. When no identity exists at all, nothing may be minted as a
/// side effect.
@Suite("DataErasureInaccessibleIdentity", .serialized)
struct DataErasureInaccessibleIdentityTests {
    static let apiHost = "erase-inaccessible.example.com"

    func makeTestClient(
        tokenStore: UserTokenStore? = nil,
        authenticationProvider: (@Sendable () async -> String?)? = nil
    ) -> FeedbackClient {
        makeClient(
            baseURL: URL(string: "https://\(Self.apiHost)")!,
            tokenStore: tokenStore,
            authenticationProvider: authenticationProvider
        )
    }
    /// Fails the test if any request reaches the network.
    func makeNoDispatchHandler(capture: CaptureBox<URLRequest>) {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            Issue.record("eraseMyData dispatched a request while it must not")
            return (makeHTTPResponse(), try encodeJSON(["erased": false]))
        }
    }

    @Test func inaccessibleBackingStoreThrowsBeforeAnyDispatchOrDeletion() async throws {
        let capture = CaptureBox<URLRequest>()
        makeNoDispatchHandler(capture: capture)

        let storage = LockedThenUnlockableStorage()
        storage.stored = "T_real_stored_token"
        let store = UserTokenStore(storage: storage)

        let client = makeTestClient(tokenStore: store)
        do {
            _ = try await client.eraseMyData(store: store, subscriptionStore: nil)
            Issue.record("Expected identityStorageInaccessible to be thrown")
        } catch let error as FeedbackClientError {
            guard case .identityStorageInaccessible(let status) = error else {
                Issue.record("Expected .identityStorageInaccessible, got \(error)")
                return
            }
            #expect(status == errSecInteractionNotAllowed)
        }

        // Nothing was dispatched and the real stored identity was not
        // destroyed by the aborted cleanup.
        #expect(capture.value == nil)
        #expect(storage.stored == "T_real_stored_token")
    }

    @Test func inaccessibleLegacyGlobalStoreThrowsBeforeAnyDispatch() async throws {
        let capture = CaptureBox<URLRequest>()
        makeNoDispatchHandler(capture: capture)

        // Upgrade install: the scoped item is empty but the legacy global
        // identity exists behind a locked Keychain — the erasure target is
        // unknown, so guessing is forbidden.
        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: UserDefaults(suiteName: "test.656.\(UUID().uuidString)")!,
                key: UserTokenStore.scopedKey(for: "app_656_locked_legacy")
            ),
            legacyUserDefaults: nil,
            legacyKey: nil,
            legacyGlobalStore: LockedThenUnlockableStorage()
        )

        let client = makeTestClient(tokenStore: store)
        do {
            _ = try await client.eraseMyData(store: store, subscriptionStore: nil)
            Issue.record("Expected identityStorageInaccessible to be thrown")
        } catch let error as FeedbackClientError {
            guard case .identityStorageInaccessible = error else {
                Issue.record("Expected .identityStorageInaccessible, got \(error)")
                return
            }
        }
        #expect(capture.value == nil)
    }

    @Test func signedInLockedReadSucceedingDeleteNeverDestroysTheRealToken() async throws {
        let capture = CaptureBox<URLRequest>()
        makeNoDispatchHandler(capture: capture)

        // Apple's data-protection Keychain answers `SecItemDelete` with
        // success on attribute-only matches even while `SecItemCopyMatching`
        // cannot return data (`errSecInteractionNotAllowed`): exactly the
        // condition under which the old flow destroyed the real token.
        let storage = LockedThenUnlockableStorage()
        storage.stored = "T_real_stored_token"
        let store = UserTokenStore(storage: storage)

        let client = makeClient(
            tokenStore: store,
            authenticationProvider: { "bearer-session" }
        )
        do {
            _ = try await client.eraseMyData(store: store, subscriptionStore: nil)
            Issue.record("Expected identityStorageInaccessible to be thrown")
        } catch FeedbackClientError.identityStorageInaccessible {
            // expected
        }
        #expect(capture.value == nil)
        #expect(storage.stored == "T_real_stored_token")
    }

    @Test func emptyAnonymousStoreWithoutBearerSkipsNetworkAndMintsNothing() async throws {
        let capture = CaptureBox<URLRequest>()
        makeNoDispatchHandler(capture: capture)

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }

        let client = makeTestClient(tokenStore: isolated.store)
        let result = try await client.eraseMyData(store: isolated.store, subscriptionStore: nil)

        #expect(result.erased == false)
        #expect(result.endUserId == nil)
        #expect(result.localCleanupPending == false)
        #expect(capture.value == nil)
        // Nothing was minted or persisted as a side effect.
        #expect(isolated.defaults.string(forKey: isolated.tokenKey) == nil)
        #expect(!isolated.store.token.isEmpty)
    }

    @Test func signedInEmptyStoreStillCoversLinkedRowsWithoutPersistingAnIdentity() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }

        let client = makeTestClient(
            tokenStore: isolated.store,
            authenticationProvider: { "bearer-session" }
        )
        let result = try await client.eraseMyData(store: isolated.store, subscriptionStore: nil)

        // The bearer-covered rows were erased; the ephemeral identity that
        // rode along was never persisted into the store.
        let request = try #require(capture.value)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-session")
        let sentToken = try #require(request.value(forHTTPHeaderField: "X-User-Token"))
        #expect(UUID(uuidString: sentToken) != nil)
        #expect(result.erased == true)
        #expect(isolated.defaults.string(forKey: isolated.tokenKey) == nil)
    }

    @Test func pendingLocalCleanupRetriesWithoutNetworkWhenNoIdentityIsStored() async throws {
        let capture = CaptureBox<URLRequest>()
        makeNoDispatchHandler(capture: capture)

        let suiteName = "test.656.pending.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let cleanupState = DataErasureCleanupState(appKey: "app_656_pending", defaults: defaults)
        cleanupState.setPending(true)

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }

        let client = makeTestClient(tokenStore: isolated.store)
        let result = try await client.eraseMyData(
            store: isolated.store,
            subscriptionStore: nil,
            cleanupState: cleanupState
        )

        // The outstanding cleanup was retried (the empty store's reset
        // confirms), and no request was minted or dispatched.
        #expect(result.erased == false)
        #expect(result.localCleanupPending == false)
        #expect(cleanupState.isPending == false)
        #expect(capture.value == nil)
    }

    @Test func erasureRecoversOnceTheKeychainBecomesReadable() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let storage = LockedThenUnlockableStorage()
        storage.stored = "T_real_stored_token"
        let store = UserTokenStore(storage: storage)

        let client = makeTestClient(tokenStore: store)
        do {
            _ = try await client.eraseMyData(store: store, subscriptionStore: nil)
            Issue.record("Expected identityStorageInaccessible while locked")
        } catch FeedbackClientError.identityStorageInaccessible {
            // expected
        }
        #expect(capture.value == nil)

        // The Keychain becomes readable: the retry addresses the *real*
        // stored identity, the erasure confirms, and the local reset drops
        // the revoked token.
        storage.unlocked = true
        let result = try await client.eraseMyData(store: store, subscriptionStore: nil)
        let request = try #require(capture.value)
        #expect(request.value(forHTTPHeaderField: "X-User-Token") == "T_real_stored_token")
        #expect(result.erased == true)
        #expect(result.localCleanupPending == false)
        #expect(storage.stored == nil)
    }
}

/// Storage double modelling a data-protection Keychain item that exists but
/// cannot be read while "locked": reads answer `.inaccessible`, confirmed
/// writes and deletes still confirm (SecItemDelete matches unencrypted
/// attributes), and setting `unlocked` reveals the stored token.
private final class LockedThenUnlockableStorage: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    var unlocked = false
    var stored: String?

    var storedValue: String? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func load() -> String? { nil }

    func loadResult() -> TokenLoadResult {
        lock.lock()
        defer { lock.unlock() }
        if unlocked {
            return stored.map(TokenLoadResult.found) ?? .notFound
        }
        return .inaccessible(errSecInteractionNotAllowed)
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
        _ = deleteConfirmed()
    }

    @discardableResult
    func deleteConfirmed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        stored = nil
        return true
    }
}
