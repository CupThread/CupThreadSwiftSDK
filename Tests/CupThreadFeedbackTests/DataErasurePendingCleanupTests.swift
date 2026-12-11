import Foundation
import Security
import Testing
@testable import CupThreadFeedback

// MARK: - Pending local cleanup: retry semantics and concurrent-mint safety

/// Coverage for the local-cleanup retry that follows a confirmed erasure
/// (SEC-29) once the identity is gone (issue #656 with #648). The pending
/// marker represents two obligations — retry the forfeit tombstone and clear
/// the remembered subscription — and never an identity deletion: the
/// authentication await can span a concurrent `token` read that mints a fresh
/// identity, which this cleanup must not destroy.
@Suite("DataErasure Pending Cleanup (issue #656 with #648)", .serialized)
struct DataErasurePendingCleanupTests {
    static let apiHost = "erase-legacy-cleanup.example.com"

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
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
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
        // ...the retry really was the signed-in erasure (not a silent skip to
        // the unsigned branch, which would also clear the marker)...
        let request = try #require(capture.value)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-session")
        #expect(result.erased == true)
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

    /// A failed forfeit write must keep the cleanup pending. Both `.notFound`
    /// retry paths skip `reset()`, so "no reset needed" must not be mistaken
    /// for proof that the forfeit is durable — otherwise the marker is
    /// cleared, the tombstone is never retried, and after a reinstall wipes
    /// the adoption flag the retained legacy identity becomes adoptable again.
    @Test func failedForfeitRetryKeepsTheCleanupPending() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            Issue.record("an unsigned pending cleanup must not dispatch a request")
            return (makeHTTPResponse(), try encodeJSON(["erased": false]))
        }

        let install = makeLegacyAdoptionInstall()
        defer { install.cleanup() }

        let suiteName = "test.fix656.forfeitfail.\(UUID().uuidString)"
        let cleanupDefaults = UserDefaults(suiteName: suiteName)!
        defer { cleanupDefaults.removePersistentDomain(forName: suiteName) }
        let cleanupState = DataErasureCleanupState(appKey: install.appKey, defaults: cleanupDefaults)
        cleanupState.setPending(true)

        // The tombstone write keeps failing (locked Keychain).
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
            legacyAdoptionForfeitStore: ErasureRefusingSaveStorage()
        )

        let client = makeTestClient(
            tokenStore: store,
            authenticationProvider: { nil }
        )
        let result = try await client.eraseMyData(
            store: store,
            subscriptionStore: nil,
            cleanupState: cleanupState
        )

        #expect(result.localCleanupPending == true)
        #expect(cleanupState.isPending)
    }

    /// The pending marker must be read after the authentication await, not
    /// before it: an overlapping erasure can record a failed forfeit while
    /// this call waits, and a stale `false` snapshot would clear that marker
    /// without retrying the tombstone.
    @Test func signedInRetryReadsThePendingMarkerAfterTheAwait() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let install = makeLegacyAdoptionInstall()
        defer { install.cleanup() }

        let suiteName = "test.fix656.stale.\(UUID().uuidString)"
        let cleanupDefaults = UserDefaults(suiteName: suiteName)!
        defer { cleanupDefaults.removePersistentDomain(forName: suiteName) }
        let appKey = install.appKey
        // Nothing pending when the call starts; an overlapping erasure records
        // a failed forfeit while this one awaits the provider.
        let cleanupState = DataErasureCleanupState(appKey: appKey, defaults: cleanupDefaults)
        #expect(!cleanupState.isPending)

        let store = UserTokenStore(
            storage: UserDefaultsTokenStorage(
                userDefaults: install.defaults,
                key: UserTokenStore.scopedKey(for: appKey)
            ),
            legacyUserDefaults: install.defaults,
            legacyKey: UserTokenStore.defaultKey,
            legacyGlobalStore: UserDefaultsTokenStorage(
                userDefaults: install.keychainStandIn,
                key: LegacyAdoptionInstall.globalLegacyKey
            ),
            adoptionDefaults: install.defaults,
            adoptionFlagKey: UserTokenStore.legacyAdoptionFlagKey(for: appKey),
            legacyAdoptionForfeitStore: ErasureRefusingSaveStorage()
        )

        let client = makeTestClient(
            tokenStore: store,
            authenticationProvider: {
                // The overlapping call's failed forfeit, observed mid-await.
                DataErasureCleanupState(
                    appKey: appKey,
                    defaults: UserDefaults(suiteName: suiteName)!
                ).setPending(true)
                return "bearer-session"
            }
        )
        let result = try await client.eraseMyData(
            store: store,
            subscriptionStore: nil,
            cleanupState: cleanupState
        )

        // The marker recorded during the await was honoured: its tombstone
        // retry failed again, so cleanup stays pending.
        #expect(result.localCleanupPending == true)
        #expect(cleanupState.isPending)
    }

    /// The unsigned half of the same stale-snapshot race: if an overlapping
    /// call already finished the cleanup and the user subscribed again, a
    /// stale `true` snapshot must not clear that fresh local subscription.
    @Test func unsignedRetryDoesNotClearASubscriptionRecordedDuringTheAwait() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            Issue.record("an unsigned pending cleanup must not dispatch a request")
            return (makeHTTPResponse(), try encodeJSON(["erased": false]))
        }

        let install = makeLegacyAdoptionInstall()
        defer { install.cleanup() }

        let suiteName = "test.fix656.stalesub.\(UUID().uuidString)"
        let cleanupDefaults = UserDefaults(suiteName: suiteName)!
        defer { cleanupDefaults.removePersistentDomain(forName: suiteName) }
        let appKey = install.appKey
        let cleanupState = DataErasureCleanupState(appKey: appKey, defaults: cleanupDefaults)
        cleanupState.setPending(true)

        let subscription = ChangelogSubscriptionStore(
            appKey: appKey,
            storage: InMemorySubscriptionStorage(),
            legacyUserDefaults: nil
        )
        subscription.persist(
            record: ChangelogSubscriptionRecord(email: "resubscribed@example.com", state: .confirmed)
        )

        let client = makeTestClient(
            tokenStore: install.store,
            authenticationProvider: {
                // The overlapping call finished the cleanup before this one
                // reached its decision point.
                DataErasureCleanupState(
                    appKey: appKey,
                    defaults: UserDefaults(suiteName: suiteName)!
                ).setPending(false)
                return nil
            }
        )
        let result = try await client.eraseMyData(
            store: install.store,
            subscriptionStore: subscription,
            cleanupState: cleanupState
        )

        #expect(result.erased == false)
        #expect(result.localCleanupPending == false)
        // The freshly recorded subscription survived.
        #expect(subscription.subscribedEmail() == "resubscribed@example.com")
    }
}
