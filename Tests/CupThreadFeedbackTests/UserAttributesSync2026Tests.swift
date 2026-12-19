import Foundation
import Testing
@testable import CupThreadFeedback

/// Tests for #663 (`409 replayed_signature`), #653 (`409 user_token_identity_mismatch`),
/// and #661 (`POST /api/v1/me/link` multi-install recovery merge & `409 already_linked`).
@Suite("UserAttributesAndLinkSync2026", .serialized)
struct UserAttributesSync2026Tests {
    static let apiHost = "user-attrs-sync-2026.example.com"
    static let testAppKey = "app_testkey123456"

    static func makeSyncClient(
        secret: String? = UserAttributesSigningTests.testSecret,
        authenticationProvider: (@Sendable () async -> String?)? = nil
    ) -> FeedbackClient {
        makeClient(
            baseURL: URL(string: "https://\(apiHost)")!,
            appKey: testAppKey,
            signingSecret: secret,
            authenticationProvider: authenticationProvider
        )
    }

    // MARK: - #663: 409 replayed_signature

    @Test func replayedSignature409MapsToTypedErrorWithoutAutomaticRetry() async throws {
        let attempts = CaptureBox<Int>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            attempts.value = (attempts.value ?? 0) + 1
            return (
                makeHTTPResponse(status: 409, headers: ["X-Request-Id": "req-409-replay"]),
                try encodeJSON([
                    "error": "This SDK signature has already been used. "
                        + "Re-sign and retry instead of replaying an older request",
                    "code": "replayed_signature"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = Self.makeSyncClient()
        do {
            _ = try await client.updateUserAttributes(
                isPaying: true,
                plan: "pro",
                mrr: 19.0,
                currency: "USD",
                userToken: "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f",
                timestamp: 1_760_000_000
            )
            Issue.record("Expected replayedSignature error")
        } catch let error as FeedbackClientError {
            guard case .replayedSignature(let message, let requestId) = error else {
                Issue.record("Expected .replayedSignature, got \(error)")
                return
            }
            #expect(message?.contains("already been used") == true)
            #expect(requestId == "req-409-replay")
            #expect(error.requestId == "req-409-replay")
            #expect(error.responseBody == nil)
            #expect(attempts.value == 1, "replayed_signature must never retry automatically")

            let desc = try #require(error.errorDescription)
            #expect(desc == CupThreadStrings.tr("cupthread.error.replayed_signature") + " (request id: req-409-replay)")
            #expect(!desc.contains(CupThreadStrings.tr("cupthread.error.http_unauthorized")))
            #expect(!desc.localizedLowercase.contains("rejected"))
            #expect(!desc.localizedLowercase.contains("applied"))
        }
    }

    @Test func publicOverloadProducesFreshSignatureOnceCorrectedSecondAdvances() async throws {
        let clockSeconds = CaptureBox<TimeInterval>()
        clockSeconds.value = 1_760_000_000.2
        let clock = ServerClock(now: { Date(timeIntervalSince1970: clockSeconds.value ?? 0) })
        let seen = CaptureBox<[(Int64, String)]>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let body = try #require(bodyData(from: request))
            let json = try #require(parseJSONDict(body))
            let timestamp = try #require((json["timestamp"] as? NSNumber)?.int64Value)
            let signature = try #require(json["signature"] as? String)
            let prior = seen.value ?? []
            let duplicate = prior.contains { $0.0 == timestamp && $0.1 == signature }
            seen.value = prior + [(timestamp, signature)]
            if duplicate || prior.isEmpty {
                return (
                    makeHTTPResponse(status: 409),
                    try encodeJSON(["error": "Signature already used", "code": "replayed_signature"])
                )
            }
            return (makeHTTPResponse(status: 200), try encodeJSON(["ok": true, "updatedAt": "2026-12-16T00:00:00Z"]))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = FeedbackClient(
            configuration: FeedbackClientConfiguration(
                baseURL: URL(string: "https://\(Self.apiHost)")!,
                appKey: Self.testAppKey,
                signingSecret: UserAttributesSigningTests.testSecret
            ),
            session: makeMockSession(),
            serverClock: clock
        )
        let token = "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f"

        await #expect(throws: FeedbackClientError.replayedSignature(message: "Signature already used", requestId: nil)) {
            _ = try await client.updateUserAttributes(isPaying: true, plan: "pro", userToken: token)
        }
        // Still within the same corrected whole second -> same tuple, still 409.
        clockSeconds.value = 1_760_000_000.9
        await #expect(throws: FeedbackClientError.replayedSignature(message: "Signature already used", requestId: nil)) {
            _ = try await client.updateUserAttributes(isPaying: true, plan: "pro", userToken: token)
        }
        // Once the corrected second advances -> new timestamp & signature -> succeeds.
        clockSeconds.value = 1_760_000_001.0
        let result = try await client.updateUserAttributes(isPaying: true, plan: "pro", userToken: token)
        #expect(result.ok == true)
        let tuples = try #require(seen.value)
        #expect(tuples.count == 3)
        #expect(tuples[0] == tuples[1])
        #expect(tuples[1].0 != tuples[2].0)
        #expect(tuples[1].1 != tuples[2].1)
    }

    @Test func reSigningWithFreshTimestampAfterReplayedSignatureSucceeds() async throws {
        let seenTimestamps = CaptureBox<[Int64]>()
        let seenSignatures = CaptureBox<[String]>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            let body = try #require(bodyData(from: request))
            let json = try #require(parseJSONDict(body))
            let timestamp = try #require((json["timestamp"] as? NSNumber)?.int64Value)
            let signature = try #require(json["signature"] as? String)
            seenTimestamps.value = (seenTimestamps.value ?? []) + [timestamp]
            seenSignatures.value = (seenSignatures.value ?? []) + [signature]

            if (seenTimestamps.value?.count ?? 0) == 1 {
                return (
                    makeHTTPResponse(status: 409),
                    try encodeJSON([
                        "error": "This SDK signature has already been used.",
                        "code": "replayed_signature"
                    ])
                )
            }
            return (makeHTTPResponse(status: 200), try encodeJSON(["ok": true, "updatedAt": "2026-12-16T00:00:00Z"]))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = Self.makeSyncClient()
        let token = "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f"
        do {
            _ = try await client.updateUserAttributes(
                isPaying: true, plan: "pro", userToken: token, timestamp: 1_760_000_000
            )
            Issue.record("Expected replayedSignature on first attempt")
        } catch FeedbackClientError.replayedSignature {
            // Caller re-signs with a fresh timestamp and retries.
        }

        let result = try await client.updateUserAttributes(
            isPaying: true, plan: "pro", userToken: token, timestamp: 1_760_000_005
        )
        #expect(result.ok == true)
        #expect(seenTimestamps.value == [1_760_000_000, 1_760_000_005])
        #expect(seenSignatures.value?.count == 2)
        #expect(seenSignatures.value?[0] != seenSignatures.value?[1])
    }

    // MARK: - #653: 409 user_token_identity_mismatch

    @Test func userTokenIdentityMismatch409MapsOnSignedAndUnsignedWritesWithoutRetry() async throws {
        let attempts = CaptureBox<Int>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            attempts.value = (attempts.value ?? 0) + 1
            return (
                makeHTTPResponse(status: 409, headers: ["X-Request-Id": "req-409-mismatch"]),
                try encodeJSON([
                    "error": "This account is linked to a different end-user profile; "
                        + "re-link it with POST /api/v1/me/link before updating attributes",
                    "code": "user_token_identity_mismatch"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = Self.makeSyncClient(authenticationProvider: { "clerk-jwt" })
        // Signed payment-attribute write
        do {
            _ = try await client.updateUserAttributes(
                isPaying: true,
                plan: "pro",
                userToken: "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f"
            )
            Issue.record("Expected userTokenIdentityMismatch on signed PUT")
        } catch let error as FeedbackClientError {
            guard case .userTokenIdentityMismatch(let message, let requestId) = error else {
                Issue.record("Expected .userTokenIdentityMismatch, got \(error)")
                return
            }
            #expect(message?.contains("/api/v1/me/link") == true)
            #expect(requestId == "req-409-mismatch")
            #expect(error.requestId == "req-409-mismatch")
            #expect(error.responseBody == nil)
            #expect(attempts.value == 1, "Must not silently retry in a loop")
        }

        // Unsigned identity-only write
        do {
            _ = try await client.updateUserAttributes(
                userToken: "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f"
            )
            Issue.record("Expected userTokenIdentityMismatch on unsigned PUT")
        } catch FeedbackClientError.userTokenIdentityMismatch(_, let requestId) {
            #expect(requestId == "req-409-mismatch")
            #expect(attempts.value == 2)
        }
    }

    // MARK: - #661 & #653: multi-install recovery merge & 409 already_linked

    @Test func multiInstallRecoveryFlowCompletesEndToEnd() async throws {
        let sequence = CaptureBox<[String]>()
        let linked = CaptureBox<Bool>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            sequence.value = (sequence.value ?? []) + ["\(request.httpMethod ?? "") \(request.url?.path ?? "")"]
            if request.url?.path == "/api/v1/me/link" {
                linked.value = true
                return (
                    makeHTTPResponse(status: 200),
                    try encodeJSON([
                        "linked": true, "endUserId": "enduser-survivor", "clerkUserId": "user_clerk_123"
                    ])
                )
            }
            if linked.value != true {
                return (
                    makeHTTPResponse(status: 409),
                    try encodeJSON([
                        "error": "Account linked to a different profile; re-link with POST /api/v1/me/link",
                        "code": "user_token_identity_mismatch"
                    ])
                )
            }
            return (makeHTTPResponse(status: 200), try encodeJSON(["ok": true, "updatedAt": "2026-12-16T00:00:00Z"]))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = Self.makeSyncClient(authenticationProvider: { "clerk-jwt-1" })
        let token = "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f"
        let result: UserAttributesUpdateResult
        do {
            result = try await client.updateUserAttributes(
                isPaying: true, plan: "pro", userToken: token, timestamp: 1_760_000_100
            )
        } catch FeedbackClientError.userTokenIdentityMismatch {
            let linkResult = try await client.linkEndUser(sessionToken: "clerk-jwt-1", userToken: token)
            #expect(linkResult.linked == true)
            #expect(linkResult.endUserId == "enduser-survivor")
            #expect(linkResult.clerkUserId == "user_clerk_123")
            result = try await client.updateUserAttributes(
                isPaying: true, plan: "pro", userToken: token, timestamp: 1_760_000_101
            )
        }
        #expect(result.ok == true)
        #expect(sequence.value == [
            "PUT /api/v1/public/apps/\(Self.testAppKey)/user",
            "POST /api/v1/me/link",
            "PUT /api/v1/public/apps/\(Self.testAppKey)/user"
        ])
    }

    @Test func linkEndUserMaps409AlreadyLinkedToTypedAccountConflict() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (
                makeHTTPResponse(status: 409, headers: ["X-Request-Id": "req-409-linked"]),
                try encodeJSON([
                    "error": "This anonymous profile is already linked to another account",
                    "code": "already_linked"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = Self.makeSyncClient()
        do {
            _ = try await client.linkEndUser(sessionToken: "clerk-jwt", userToken: "tok-other-account")
            Issue.record("Expected alreadyLinked error")
        } catch let error as FeedbackClientError {
            guard case .alreadyLinked(let message, let requestId) = error else {
                Issue.record("Expected .alreadyLinked, got \(error)")
                return
            }
            #expect(message == "This anonymous profile is already linked to another account")
            #expect(requestId == "req-409-linked")
            #expect(error.requestId == "req-409-linked")
            #expect(error.responseBody == nil)
            #expect(
                error.errorDescription
                    == CupThreadStrings.tr("cupthread.error.already_linked") + " (request id: req-409-linked)"
            )
        }
    }

    @Test func convenienceConstructorsForUserSyncErrors() {
        #expect(FeedbackClientError.replayedSignature() == .replayedSignature(message: nil, requestId: nil))
        #expect(
            FeedbackClientError.userTokenIdentityMismatch()
                == .userTokenIdentityMismatch(message: nil, requestId: nil)
        )
        #expect(FeedbackClientError.alreadyLinked() == .alreadyLinked(message: nil, requestId: nil))
    }
}
