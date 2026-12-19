import Foundation
import Testing
@testable import CupThreadFeedback

/// Tests for #654 (`POST /api/v1/me/erase` verified-email-keyed erasure and
/// retryable 503 with `Retry-After`) and #652 (SEC-94/SEC-95 Clerk session
/// liveness enforcement: 401 `.authenticationRequired` and 503
/// `.serviceUnavailable` with `Retry-After` on public roadmap/changelog
/// surfaces).
@Suite("ServiceUnavailableAndLiveness", .serialized)
struct ServiceUnavailableAndLivenessTests {
    static let apiHost = "liveness-503.example.com"
    static let testUUID = "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f"

    // MARK: - #654: POST /api/v1/me/erase

    @Test func erase503MapsToRetryableServiceUnavailableWithRetryAfter() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (
                makeHTTPResponse(
                    status: 503,
                    headers: ["Retry-After": "5", "X-Request-Id": "req-erase-503"]
                ),
                try encodeJSON([
                    "erased": false,
                    "error": "Erasure is temporarily unavailable; please retry"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let isolated = makeIsolatedTokenStore()
        defer { isolated.cleanup() }
        let identityBefore = isolated.store.token

        let client = makeClient(
            baseURL: URL(string: "https://\(Self.apiHost)")!,
            tokenStore: isolated.store,
            authenticationProvider: { "clerk-jwt" }
        )

        do {
            _ = try await client.eraseMyData(store: isolated.store, subscriptionStore: nil)
            Issue.record("Expected serviceUnavailable error")
        } catch let error as FeedbackClientError {
            guard case .serviceUnavailable(let message, let retryAfter, let requestId) = error else {
                Issue.record("Expected .serviceUnavailable, got \(error)")
                return
            }
            #expect(message == "Erasure is temporarily unavailable; please retry")
            #expect(retryAfter == 5)
            #expect(error.retryAfter == 5)
            #expect(requestId == "req-erase-503")
            #expect(error.requestId == "req-erase-503")
            #expect(error.responseBody == nil)
            #expect(
                error.errorDescription
                    == CupThreadStrings.tr("cupthread.error.http_server_busy") + " (request id: req-erase-503)"
            )
        }
        // Server failed before any mutation — local identity must stay intact.
        #expect(isolated.store.token == identityBefore)
    }

    @Test func erase200WithAbsentEndUserIDDecodesProfilelessEmailStrandErasure() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (makeHTTPResponse(status: 200), try encodeJSON(["erased": true]))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(
            baseURL: URL(string: "https://\(Self.apiHost)")!,
            authenticationProvider: { "clerk-jwt" }
        )
        let result = try await client.eraseMyData(userToken: Self.testUUID)

        #expect(result.erased == true)
        #expect(result.endUserId == nil)
    }

    // MARK: - #652: SEC-94 401 & SEC-95 503 on public roadmap & changelog surfaces

    @Test func publicSurfacesMapBannedOrDeletedSession401ToAuthenticationRequired() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (
                makeHTTPResponse(status: 401, headers: ["X-Request-Id": "req-sec94-401"]),
                try encodeJSON([
                    "error": "Account is banned, locked, or deleted",
                    "code": "authentication_required"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(
            baseURL: URL(string: "https://\(Self.apiHost)")!,
            authenticationProvider: { "banned-clerk-jwt" }
        )

        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.fetchFeatureRequests(userToken: Self.testUUID)
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.fetchFeatureRequest(id: "fr-1", userToken: Self.testUUID)
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.fetchComments(featureRequestId: "fr-1", limit: 20)
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.postComment(
                featureRequestId: "fr-1",
                draft: CommentDraft(body: "Hello"),
                userToken: Self.testUUID
            )
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.castVote(featureRequestId: "fr-1", userToken: Self.testUUID)
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.removeVote(featureRequestId: "fr-1", userToken: Self.testUUID)
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.fetchChangelog(limit: 20)
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.subscribeToChangelog(email: "user@example.com", userToken: Self.testUUID)
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.fetchColumns()
        }
        await #expect(throws: FeedbackClientError.authenticationRequired) {
            _ = try await client.fetchVersions()
        }
    }

    @Test func publicSurfacesMapClerkConfig503ToServiceUnavailableWithRetryAfter() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (
                makeHTTPResponse(
                    status: 503,
                    headers: ["Retry-After": "12", "X-Request-Id": "req-sec95-503"]
                ),
                try encodeJSON([
                    "error": "Authentication service temporarily unavailable"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(
            baseURL: URL(string: "https://\(Self.apiHost)")!,
            authenticationProvider: { "clerk-jwt" }
        )
        let expected = FeedbackClientError.serviceUnavailable(
            message: "Authentication service temporarily unavailable",
            retryAfter: 12,
            requestId: "req-sec95-503"
        )

        await #expect(throws: expected) {
            _ = try await client.fetchFeatureRequests(userToken: Self.testUUID)
        }
        await #expect(throws: expected) {
            _ = try await client.submitFeatureRequest(
                FeatureRequestDraft(title: "Add export", description: "Export all items as CSV"),
                userToken: Self.testUUID
            )
        }
        await #expect(throws: expected) {
            _ = try await client.fetchFeatureRequest(id: "fr-1", userToken: Self.testUUID)
        }
        await #expect(throws: expected) {
            _ = try await client.fetchComments(featureRequestId: "fr-1", limit: 20)
        }
        await #expect(throws: expected) {
            _ = try await client.castVote(featureRequestId: "fr-1", userToken: Self.testUUID)
        }
        await #expect(throws: expected) {
            _ = try await client.removeVote(featureRequestId: "fr-1", userToken: Self.testUUID)
        }
        await #expect(throws: expected) {
            _ = try await client.fetchChangelog(limit: 20)
        }
        await #expect(throws: expected) {
            _ = try await client.subscribeToChangelog(email: "user@example.com", userToken: Self.testUUID)
        }
        await #expect(throws: expected) {
            _ = try await client.fetchColumns()
        }
        await #expect(throws: expected) {
            _ = try await client.fetchVersions()
        }
    }

    @Test func serviceUnavailableWithoutRetryAfterHeaderLeavesRetryAfterNil() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (
                makeHTTPResponse(status: 503),
                try encodeJSON(["error": "Temporarily unavailable"])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        await #expect(
            throws: FeedbackClientError.serviceUnavailable(
                message: "Temporarily unavailable",
                retryAfter: nil,
                requestId: nil
            )
        ) {
            _ = try await client.fetchColumns()
        }
    }
}
