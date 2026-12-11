import Foundation
import Security
import Testing
@testable import CupThreadFeedback

// MARK: - eraseMyData(store:) x legacy adoption forfeit (#656 + #648)

/// Combined regression coverage for the two fixes this branch carries:
/// issue #656 resolves the erasure identity read-only, and issue #648
/// forfeits legacy adoption on a confirmed reset. Neither behavior is
/// sufficient alone:
///
/// - The read-only erasure probe must honour #648's forfeit tombstone. A
///   probe that only consults the adoption flag and the legacy sources
///   addresses the global legacy token again after a confirmed reset, and
///   erases an identity the server already revoked (or, worse, resurrects
///   it on the next read).
/// - A first-touch erasure of an adoptable legacy identity must commit the
///   forfeit itself. The read-only probe performs no adoption, so nothing
///   has marked the store as done with the legacy identity; a `reset()` that
///   only deletes the (empty) scoped item leaves the global legacy identity
///   adoptable and the next ``UserTokenStore/token`` read resurrects the
///   erased, server-revoked token.
@Suite("DataErasure Legacy Adoption (issue #656 with #648)", .serialized)
struct DataErasureLegacyAdoptionTests {
    static let apiHost = "erase-legacy-integration.example.com"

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

    // MARK: - Forfeited store must not address the legacy identity

    /// A store whose legacy adoption was forfeited by an earlier confirmed
    /// reset (tombstone present, adoption flag lost to a reinstall) has no
    /// identity left to erase. The read-only probe must report "nothing
    /// stored" — not "adoptable legacy identity" — so the erasure neither
    /// dispatches a request nor touches the global legacy item that
    /// ``UserTokenStore/shared`` and sibling app keys still use.
    @Test func forfeitedStoreErasureDoesNotAddressTheLegacyToken() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            Issue.record("eraseMyData addressed the legacy token of a forfeited store")
            return (makeHTTPResponse(), try encodeJSON(["erased": true]))
        }

        let legacy = UUID().uuidString.lowercased()
        let install = makeLegacyAdoptionInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // A confirmed reset already ran, and the reinstall wiped the
        // UserDefaults adoption flag: only the Keychain tombstone survives.
        install.keychainStandIn.set(
            "forfeited",
            forKey: UserTokenStore.legacyForfeitAccount(for: install.appKey)
        )
        #expect(!install.adoptionFlag)

        let client = makeTestClient(tokenStore: install.store)
        let result = try await client.eraseMyData(store: install.store, subscriptionStore: nil)

        // Nothing was addressed, nothing was reported as erased, and the
        // legacy item is untouched (it may still be live for other stores).
        #expect(capture.value == nil)
        #expect(result.erased == false)
        #expect(result.endUserId == nil)
        #expect(install.globalLegacyToken == legacy)
    }

    /// An unreadable tombstone cannot prove the forfeiture did not happen, so
    /// the erasure must refuse to guess (``StoredIdentityState/inaccessible``)
    /// exactly as it does for an unreadable stored item.
    @Test func unreadableForfeitTombstoneMakesErasureThrowWithoutDispatch() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            Issue.record("eraseMyData dispatched while the forfeit tombstone was unreadable")
            return (makeHTTPResponse(), try encodeJSON(["erased": false]))
        }

        let legacy = UUID().uuidString.lowercased()
        let install = makeLegacyAdoptionInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: install.defaults,
                key: UserTokenStore.scopedKey(for: install.appKey)
            ),
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: LegacyAdoptionInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey),
            legacyAdoptionForfeitStore: ErasureInaccessibleReadStorage()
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
        #expect(install.globalLegacyToken == legacy)
    }

    // MARK: - First-touch erasure of an adoptable legacy identity

    /// The regression this branch exists for: an upgraded install erases
    /// before its first ``UserTokenStore/token`` read. The erasure addresses
    /// the adoptable legacy identity (correctly), and afterwards the store
    /// must have forfeited adoption — otherwise the next read re-adopts the
    /// erased, server-revoked token and replays it on every request, and an
    /// uninstall/reinstall keeps resurrecting it.
    @Test func firstTouchErasureOfAdoptableLegacyIdentityDoesNotResurrectIt() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let legacy = UUID().uuidString.lowercased()
        let install = makeLegacyAdoptionInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // Upgrade install, never read: the scoped item is absent, the global
        // legacy identity is adoptable, and nothing is flagged yet.
        #expect(!install.adoptionFlag)
        #expect(install.forfeitTombstone == nil)

        let client = makeTestClient(tokenStore: install.store)
        let result = try await client.eraseMyData(store: install.store, subscriptionStore: nil)

        // The erasure addressed the legacy identity the first read would have
        // adopted.
        let request = try #require(capture.value)
        #expect(request.value(forHTTPHeaderField: "X-User-Token") == legacy)
        #expect(result.erased == true)
        #expect(result.localCleanupPending == false)

        // Adoption is now forfeited for this install and across reinstalls.
        #expect(install.adoptionFlag)
        #expect(install.forfeitTombstone != nil)
        // The global legacy item survives for sibling app keys and `.shared`.
        #expect(install.globalLegacyToken == legacy)

        // The next read mints a fresh identity instead of resurrecting the
        // erased, server-revoked one.
        let fresh = install.store.token
        #expect(UUID(uuidString: fresh) != nil)
        #expect(fresh != legacy)

        // And it stays dead across an uninstall/reinstall, where the
        // UserDefaults flag is wiped but the Keychain tombstone survives.
        let reinstalled = install.reinstall()
        defer { reinstalled.defaults.removePersistentDomain(forName: reinstalled.defaultsSuite) }
        let afterReinstall = reinstalled.store.token
        #expect(UUID(uuidString: afterReinstall) != nil)
        #expect(afterReinstall != legacy)
    }

    /// The forfeit must not depend on the scoped deletion confirming: a
    /// locked Keychain makes `reset()` fail, but the server has already
    /// revoked the legacy token, so the forfeit is committed anyway and the
    /// unconfirmed step is reported as pending cleanup for a retry.
    @Test func firstTouchErasureForfeitsEvenWhenScopedDeletionCannotConfirm() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let legacy = UUID().uuidString.lowercased()
        let install = makeLegacyAdoptionInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        let store = UserTokenStore(
            storage: ErasureRefusingDeleteStorage(),
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: LegacyAdoptionInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey),
            legacyAdoptionForfeitStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: UserTokenStore.legacyForfeitAccount(for: install.appKey)
            )
        )

        let client = makeTestClient(tokenStore: store)
        let result = try await client.eraseMyData(store: store, subscriptionStore: nil)

        #expect(result.erased == true)
        // The reset could not confirm, so the caller is told to retry...
        #expect(result.localCleanupPending == true)
        // ...but the erased legacy identity is already unforgeable: the
        // adoption flag and tombstone were committed by the forfeit.
        #expect(install.adoptionFlag)
        #expect(install.forfeitTombstone != nil)
        #expect(store.token != legacy)
    }

    /// A successful reset already forfeits durably, so it satisfies the
    /// forfeit obligation when the explicit post-erasure forfeit could not
    /// confirm (its tombstone write failed). Reporting pending there would
    /// strand an unnecessary retry marker.
    @Test func successfulResetSatisfiesTheForfeitObligation() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let legacy = UUID().uuidString.lowercased()
        let install = makeLegacyAdoptionInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // The tombstone store refuses exactly the explicit post-erasure
        // write and accepts the one `reset()` makes right after it.
        let oneRefusal = ErasureRefuseFirstSaveStorage()
        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: install.defaults,
                key: UserTokenStore.scopedKey(for: install.appKey)
            ),
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: LegacyAdoptionInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey),
            legacyAdoptionForfeitStore: oneRefusal
        )

        let client = makeTestClient(tokenStore: store)
        let result = try await client.eraseMyData(store: store, subscriptionStore: nil)

        #expect(result.erased == true)
        #expect(result.localCleanupPending == false)
        #expect(oneRefusal.stored == "forfeited")
        #expect(store.token != legacy)
    }

    /// A signed-in retry of a pending cleanup must retry the forfeit
    /// tombstone, not just the marker. When the first-touch erasure could not
    /// write the tombstone, the adoption flag alone blocks adoption for this
    /// install; after a reinstall wipes `UserDefaults` the retained legacy
    /// identity would become adoptable again, so the tombstone obligation
    /// survives the `.notFound` resolution the committed flag produces.
    @Test func signedInPendingCleanupRetriesTheForfeitTombstone() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let legacy = UUID().uuidString.lowercased()
        let install = makeLegacyAdoptionInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        // The Keychain refuses the tombstone write (locked before first
        // unlock) while every other write and delete confirms.
        let refusingTombstone = ErasureRefusingSaveStorage()
        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: install.defaults,
                key: UserTokenStore.scopedKey(for: install.appKey)
            ),
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: LegacyAdoptionInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: install.appKey),
            legacyAdoptionForfeitStore: refusingTombstone
        )

        let suiteName = "test.fix656.pending.\(UUID().uuidString)"
        let cleanupDefaults = UserDefaults(suiteName: suiteName)!
        defer { cleanupDefaults.removePersistentDomain(forName: suiteName) }
        let cleanupState = DataErasureCleanupState(appKey: install.appKey, defaults: cleanupDefaults)

        let client = makeTestClient(
            tokenStore: store,
            authenticationProvider: { "bearer-session" }
        )

        let first = try await client.eraseMyData(
            store: store,
            subscriptionStore: nil,
            cleanupState: cleanupState
        )
        #expect(first.erased == true)
        #expect(first.localCleanupPending == true)
        #expect(cleanupState.isPending)
        #expect(install.adoptionFlag)
        #expect(refusingTombstone.stored == nil)

        // The device unlocks. The retry resolves `.notFound` (the committed
        // flag already forfeits adoption), yet the outstanding marker must
        // still drive a reset so the tombstone write is retried.
        refusingTombstone.acceptsWrites = true
        let retry = try await client.eraseMyData(
            store: store,
            subscriptionStore: nil,
            cleanupState: cleanupState
        )
        #expect(retry.localCleanupPending == false)
        #expect(!cleanupState.isPending)
        #expect(refusingTombstone.stored == "forfeited")
    }

    /// A pending cleanup retry must not delete an identity the erasure did not
    /// address. The signed-in `.notFound` retry resolves "nothing stored",
    /// awaits the authentication provider, and only then completes local
    /// cleanup — an await that can span a concurrent `token` read minting and
    /// persisting a fresh identity N. Deleting N there would leave its
    /// server-side data unerased with no local identity left to erase it, so
    /// the retry settles only the forfeit obligation.
    @Test func signedInPendingCleanupDoesNotDeleteAnIdentityMintedDuringTheAwait() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        // An ordinary install with no identity stored anywhere — no scoped
        // token and no legacy identity to adopt.
        let install = makeLegacyAdoptionInstall()
        defer { install.cleanup() }

        let store = install.store

        // A previous erasure confirmed server-side but left local cleanup
        // pending.
        let suiteName = "test.fix656.race.\(UUID().uuidString)"
        let cleanupDefaults = UserDefaults(suiteName: suiteName)!
        defer { cleanupDefaults.removePersistentDomain(forName: suiteName) }
        let cleanupState = DataErasureCleanupState(appKey: install.appKey, defaults: cleanupDefaults)
        cleanupState.setPending(true)

        // The provider stands in for a concurrent `token` read: by the time it
        // answers, the store holds a freshly minted identity the request never
        // addresses.
        let client = makeTestClient(
            tokenStore: store,
            authenticationProvider: {
                _ = store.token
                return "bearer-session"
            }
        )

        let result = try await client.eraseMyData(
            store: store,
            subscriptionStore: nil,
            cleanupState: cleanupState
        )

        // The cleanup completed (marker cleared, subscription cleared)...
        #expect(result.localCleanupPending == false)
        #expect(!cleanupState.isPending)
        // ...and the concurrently minted identity survived, so its server-side
        // data can still be erased by a later call.
        let stored = try #require(
            install.defaults.string(forKey: UserTokenStore.scopedKey(for: install.appKey))
        )
        #expect(UUID(uuidString: stored) != nil)
        #expect(store.token == stored)
    }

    /// The same race on the *unsigned* pending-cleanup path. The provider is
    /// consulted in every `.notFound` case, signed in or not, so an await that
    /// spans a concurrent `token` read mints identity N here too — and this
    /// branch used to run the full `reset()`, deleting N. It must settle only
    /// the outstanding obligations (forfeit retry and subscription clear).
    @Test func unsignedPendingCleanupDoesNotDeleteAnIdentityMintedDuringTheAwait() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            Issue.record("an unsigned pending cleanup must not dispatch a request")
            return (makeHTTPResponse(), try encodeJSON(["erased": false]))
        }

        // An ordinary install with no identity stored anywhere — no scoped
        // token and no legacy identity to adopt.
        let install = makeLegacyAdoptionInstall()
        defer { install.cleanup() }

        let store = install.store

        // A previous erasure confirmed server-side but left local cleanup
        // pending.
        let suiteName = "test.fix656.unsignedrace.\(UUID().uuidString)"
        let cleanupDefaults = UserDefaults(suiteName: suiteName)!
        defer { cleanupDefaults.removePersistentDomain(forName: suiteName) }
        let cleanupState = DataErasureCleanupState(appKey: install.appKey, defaults: cleanupDefaults)
        cleanupState.setPending(true)

        // The provider stands in for a concurrent `token` read during the
        // await and answers `nil` (no signed-in session), which is the
        // unsigned path.
        let client = makeTestClient(
            tokenStore: store,
            authenticationProvider: {
                _ = store.token
                return nil
            }
        )

        let result = try await client.eraseMyData(
            store: store,
            subscriptionStore: nil,
            cleanupState: cleanupState
        )

        // The cleanup completed (marker cleared)...
        #expect(result.erased == false)
        #expect(result.localCleanupPending == false)
        #expect(!cleanupState.isPending)
        // ...and the concurrently minted identity survived, so its server-side
        // data can still be erased by a later call.
        let stored = try #require(
            install.defaults.string(forKey: UserTokenStore.scopedKey(for: install.appKey))
        )
        #expect(UUID(uuidString: stored) != nil)
        #expect(store.token == stored)
    }

    /// A replay that matches no profile (`erased: false`) revoked nothing, so
    /// an adoptable legacy identity stays adoptable exactly as a stored token
    /// stays stored.
    @Test func noMatchReplayLeavesAnAdoptableLegacyIdentityAdoptable() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 404), try encodeJSON(["error": "Not found"]))
        }

        let legacy = UUID().uuidString.lowercased()
        let install = makeLegacyAdoptionInstall(legacyGlobalToken: legacy)
        defer { install.cleanup() }

        let client = makeTestClient(tokenStore: install.store)
        let result = try await client.eraseMyData(store: install.store, subscriptionStore: nil)

        #expect(result.erased == false)
        #expect(!install.adoptionFlag)
        #expect(install.forfeitTombstone == nil)
        #expect(install.store.token == legacy)
    }
}
