import Foundation
import Testing
@testable import CupThreadFeedback

// MARK: - End-user self-service endpoints

// MARK: - End-user self-service endpoints

@Suite("EndUserClient", .serialized)
struct EndUserClientTests {
    static let apiHost = "apisync-me.example.com"

    /// Creates a `ChangelogSubscriptionStore` backed by an in-memory double and
    /// an isolated `UserDefaults` suite so tests never touch `.standard` or system Keychain.
    func makeIsolatedSubscriptionStore(appKey: String = "app_\(UUID().uuidString)")
        -> (store: ChangelogSubscriptionStore, cleanup: () -> Void) {
        let suiteName = "test.changelogsubscription.erase.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let storage = InMemorySubscriptionStorage()
        let store = ChangelogSubscriptionStore(appKey: appKey, storage: storage, legacyUserDefaults: defaults)
        return (store, { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test func eraseSendsAppKeyBodyWithIdentityHeader() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": "enduser-1"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        let result = try await client.eraseMyData(userToken: "tok-1")

        let request = try #require(capture.value)
        #expect(request.url?.path == "/api/v1/me/erase")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-User-Token") == "tok-1")
        let rawBody = try #require(bodyData(from: request))
        let json = try #require(parseJSONDict(rawBody))
        #expect(json["appKey"] as? String == "app_testkey123456")

        #expect(result.erased == true)
        #expect(result.endUserId == "enduser-1")
    }

    @Test func eraseNormalizes404ToNotErased() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 404), try encodeJSON(["erased": false, "error": "No profile found"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        let result = try await client.eraseMyData(userToken: "tok-1")

        #expect(result.erased == false)
        #expect(result.endUserId == nil)
    }

    @Test func eraseMaps429ToRateLimited() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 429), try encodeJSON(["error": "Rate limited"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        do {
            _ = try await client.eraseMyData(userToken: "tok-1")
            Issue.record("Expected error to be thrown")
        } catch FeedbackClientError.rateLimited {
            // expected
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test func eraseMaps401ToAuthenticationRequired() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 401), try encodeJSON(["error": "Authentication required"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        do {
            _ = try await client.eraseMyData(userToken: "tok-1")
            Issue.record("Expected error to be thrown")
        } catch FeedbackClientError.authenticationRequired {
            // expected
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test func eraseMaps403ToForbidden() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 403), try encodeJSON(["error": "Data erasure disabled by tenant policy"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        do {
            _ = try await client.eraseMyData(userToken: "tok-1")
            Issue.record("Expected error to be thrown")
        } catch let error as FeedbackClientError {
            if case .forbidden(let message, _) = error {
                #expect(message == "Data erasure disabled by tenant policy")
            } else {
                Issue.record("Unexpected error type: \(error)")
            }
        }
    }

    // Hermetic on every host (no Keychain, no `.standard`): the seam keeps
    // the real erasure flow while injecting `nil` subscription/cleanup, so
    // the identity-reset assertions never depend on keychain writability.
    @Test
    func eraseWithStoreResetsIdentityAfterSuccessfulErasure() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }
        let identity = isolated.store.token

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!, tokenStore: isolated.store)
        let result = try await client.eraseMyData(store: isolated.store, subscriptionStore: nil)

        #expect(result.erased == true)
        // The server rotated the token; the store must drop it.
        let fresh = isolated.store.token
        #expect(fresh != identity)
        #expect(isolated.defaults.string(forKey: isolated.tokenKey) == fresh)
    }

    @Test
    func eraseWithStoreKeepsIdentityWhenNothingWasErased() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 404), try encodeJSON(["erased": false, "error": "No profile found"]))
        }

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }
        let identity = isolated.store.token

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!, tokenStore: isolated.store)
        let result = try await client.eraseMyData(store: isolated.store, subscriptionStore: nil)

        #expect(result.erased == false)
        #expect(isolated.store.token == identity)
    }

    @Test func eraseWithStoreClearsLocalChangelogSubscription() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let subscription = makeIsolatedSubscriptionStore()
        defer { subscription.cleanup() }
        subscription.store.persist(record: ChangelogSubscriptionRecord(email: "user@example.com", state: .confirmed))
        #expect(subscription.store.subscribedEmail() == "user@example.com")

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }
        // Seed the identity first: eraseMyData(store:) no longer mints one
        // as a side effect (issue #656).
        _ = isolated.store.token

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!, tokenStore: isolated.store)
        let result = try await client.eraseMyData(store: isolated.store, subscriptionStore: subscription.store)

        #expect(result.erased == true)
        #expect(result.localCleanupPending == false)
        #expect(subscription.store.subscribedEmail() == nil)
    }

    @Test func eraseWithStoreKeepsChangelogSubscriptionWhenNothingWasErased() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 404), try encodeJSON(["erased": false, "error": "No profile found"]))
        }

        let subscription = makeIsolatedSubscriptionStore()
        defer { subscription.cleanup() }
        subscription.store.persist(record: ChangelogSubscriptionRecord(email: "user@example.com", state: .confirmed))

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!, tokenStore: isolated.store)
        let result = try await client.eraseMyData(store: isolated.store, subscriptionStore: subscription.store)

        #expect(result.erased == false)
        #expect(subscription.store.subscribedEmail() == "user@example.com")
    }

    @Test(.enabled(if: DataProtectionKeychainProbe.isWritable))
    func eraseWithStoreClearsDefaultSubscriptionStoreForClientAppKey() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        // The public overload builds its own store on `.standard`, keyed by the
        // client's appKey — exercise exactly that wiring.
        let appKey = "app_erase_default_subs_\(UUID().uuidString)"
        let storageKey = ChangelogSubscriptionStore.keyPrefix + appKey
        let standardDefaults = UserDefaults.standard
        standardDefaults.set("user@example.com", forKey: storageKey)
        let keychainStorage = KeychainTokenStorage(
            service: ChangelogSubscriptionStore.keychainService,
            account: storageKey
        )
        keychainStorage.save("user@example.com")
        defer {
            standardDefaults.removeObject(forKey: storageKey)
            keychainStorage.delete()
        }

        let isolated = makeIsolatedTokenStore(appKey: appKey)
        defer { isolated.cleanup() }
        // Seed the identity first: eraseMyData(store:) no longer mints one
        // as a side effect (issue #656).
        _ = isolated.store.token

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!, appKey: appKey, tokenStore: isolated.store)
        let result = try await client.eraseMyData(store: isolated.store)

        #expect(result.erased == true)
        #expect(standardDefaults.string(forKey: storageKey) == nil)
        #expect(keychainStorage.load() == nil)
    }

    @Test func eraseWithStorePropagatesErrorsWithoutResetting() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 429), try encodeJSON(["error": "Rate limited"]))
        }

        let subscription = makeIsolatedSubscriptionStore()
        defer { subscription.cleanup() }
        subscription.store.persist(record: ChangelogSubscriptionRecord(email: "user@example.com", state: .confirmed))

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }
        let identity = isolated.store.token

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!, tokenStore: isolated.store)
        do {
            _ = try await client.eraseMyData(store: isolated.store, subscriptionStore: subscription.store)
            Issue.record("Expected error to be thrown")
        } catch FeedbackClientError.rateLimited {
            // expected
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        #expect(isolated.store.token == identity)
        #expect(subscription.store.subscribedEmail() == "user@example.com")
    }

    @Test func eraseWithStoreSendsBearerFromAuthenticationProvider() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            let token = request.value(forHTTPHeaderField: "X-User-Token")
            return (makeHTTPResponse(), try encodeJSON(["erased": true, "endUserId": token]))
        }

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }
        let identity = isolated.store.token

        let client = makeClient(
            baseURL: URL(string: "https://\(Self.apiHost)")!,
            tokenStore: isolated.store,
            authenticationProvider: { "bearer-1" }
        )
        let result = try await client.eraseMyData(store: isolated.store)

        let request = try #require(capture.value)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-1")
        #expect(request.value(forHTTPHeaderField: "X-User-Token") == identity)
        #expect(result.erased == true)
        // The bearer does not change the local rotation contract.
        #expect(isolated.store.token != identity)
    }

    @Test func linkSendsBearerAndIdentityHeaders() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            return (makeHTTPResponse(), try encodeJSON([
                "linked": true,
                "endUserId": "enduser-2",
                "clerkUserId": "clerk-1"
            ]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        let result = try await client.linkEndUser(sessionToken: "sess-token", userToken: "tok-2")

        let request = try #require(capture.value)
        #expect(request.url?.path == "/api/v1/me/link")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sess-token")
        #expect(request.value(forHTTPHeaderField: "X-User-Token") == "tok-2")

        #expect(result.linked == true)
        #expect(result.endUserId == "enduser-2")
        #expect(result.clerkUserId == "clerk-1")
    }

    @Test func linkSurfaces409ConflictAsUnexpectedStatus() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 409), try encodeJSON([
                "error": "Profile already confirmed to another identity",
                "code": "already_confirmed"
            ]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        do {
            _ = try await client.linkEndUser(sessionToken: "sess", userToken: "tok")
            Issue.record("Expected error to be thrown")
        } catch let error as FeedbackClientError {
            if case .unexpectedStatus(let code, _, _) = error {
                #expect(code == 409)
            } else {
                Issue.record("Unexpected error type: \(error)")
            }
        }
    }

    @Test func linkMaps401ToAuthenticationRequired() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 401), try encodeJSON(["error": "Session token expired"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        do {
            _ = try await client.linkEndUser(sessionToken: "expired-sess", userToken: "tok-1")
            Issue.record("Expected error to be thrown")
        } catch FeedbackClientError.authenticationRequired {
            // expected
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test func linkMaps403ToForbidden() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 403), try encodeJSON(["error": "Account linking disabled by tenant policy"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        do {
            _ = try await client.linkEndUser(sessionToken: "sess", userToken: "tok")
            Issue.record("Expected error to be thrown")
        } catch let error as FeedbackClientError {
            if case .forbidden(let message, _) = error {
                #expect(message == "Account linking disabled by tenant policy")
            } else {
                Issue.record("Unexpected error type: \(error)")
            }
        }
    }

    /// The API answers 404 uniformly for an unknown appKey and for an app
    /// whose public surfaces are disabled (issue #504); the SDK surfaces
    /// that single outcome as `.unexpectedStatus(404)` and never invents a
    /// second code path for the disabled-app case.
    @Test func linkMaps404ToUnexpectedStatusForUnknownOrPrivateApp() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 404), try encodeJSON(["error": "App not found"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        do {
            _ = try await client.linkEndUser(sessionToken: "sess", userToken: "tok")
            Issue.record("Expected error to be thrown")
        } catch let error as FeedbackClientError {
            if case .unexpectedStatus(let code, let message, _) = error {
                #expect(code == 404)
                #expect(message == "App not found")
            } else {
                Issue.record("Unexpected error type: \(error)")
            }
        }
    }
}

// MARK: - PUT /user rate-limit retry

@Suite("UserAttributesRateLimit", .serialized)
struct UserAttributesRateLimitTests {
    static let apiHost = "apisync-ratelimit.example.com"

    @Test func updateUserAttributesRetriesOnceAfter429() async throws {
        let requests = CaptureBox<[URLRequest]>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            requests.value = (requests.value ?? []) + [request]
            if (requests.value?.count ?? 0) == 1 {
                return (makeHTTPResponse(status: 429), try encodeJSON(["error": "Rate limit"]))
            }
            return (makeHTTPResponse(), try encodeJSON(["ok": true, "updatedAt": "2026-09-13T00:00:00Z"]))
        }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        let result = try await client.updateUserAttributes(
            isPaying: true,
            userToken: UUID().uuidString
        )

        #expect(requests.value?.count == 2)
        #expect(result.ok == true)
    }

    @Test func updateUserAttributesThrowsRateLimitedWhenRetryAlsoLimited() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 429), try encodeJSON(["error": "Rate limit"]))
        }

        do {
            let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
            _ = try await client.updateUserAttributes(
                isPaying: true,
                userToken: UUID().uuidString
            )
            Issue.record("Expected error to be thrown")
        } catch FeedbackClientError.rateLimited {
            // expected
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }
}
