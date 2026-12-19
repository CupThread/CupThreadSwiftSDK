import Foundation
import Testing
@testable import CupThreadFeedback

/// Tests for #662: optional `appKey` query parameter on
/// `GET /api/v1/feature-requests/{id}` and
/// `GET /api/v1/feature-requests/{id}/comments`.
@Suite("FeatureRequestAppKeyScope", .serialized)
struct FeatureRequestAppKeyScopeTests {
    static let apiHost = "fr-appkey-scope.example.com"

    private static func makeSingleFeatureRequestJSON(id: String = "fr-42") -> [String: Any] {
        [
            "request": [
                "id": id,
                "appId": "app-1",
                "title": "Dark mode",
                "description": "Please add dark mode",
                "status": "in-progress",
                "columnId": "c2",
                "columnSlug": "in-progress",
                "columnName": "In Progress",
                "recentCommenters": [[String: Any]](),
                "hasMoreCommenters": false,
                "approved": true,
                "voteCount": 7,
                "commentCount": 1,
                "hasVoted": false,
                "isOwnRequest": false,
                "createdAt": "2026-01-01T00:00:00.000Z",
                "updatedAt": "2026-02-01T00:00:00.000Z"
            ]
        ]
    }

    private static func makeCommentsPageJSON() -> [String: Any] {
        [
            "comments": [
                [
                    "id": "c-1",
                    "featureRequestId": "fr-42",
                    "body": "Great idea",
                    "authorName": "Ada",
                    "createdAt": "2026-01-02T00:00:00.000Z"
                ]
            ],
            "total": 1,
            "hasMore": false,
            "nextCursor": NSNull()
        ]
    }

    private static func queryMap(of request: URLRequest) -> [String: String] {
        guard let url = request.url,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.value.map { (item.name, $0) }
        })
    }

    @Test func fetchFeatureRequestOmitsAppKeyQueryByDefault() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            return (makeHTTPResponse(), try encodeJSON(Self.makeSingleFeatureRequestJSON()))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        _ = try await client.fetchFeatureRequest(id: "fr-42")

        let request = try #require(capture.value)
        #expect(request.url?.path == "/api/v1/feature-requests/fr-42")
        #expect(request.url?.query == nil)
    }

    @Test func fetchFeatureRequestAndAliasPassAppKeyQueryWhenProvided() async throws {
        let requests = CaptureBox<[URLRequest]>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            requests.value = (requests.value ?? []) + [request]
            return (makeHTTPResponse(), try encodeJSON(Self.makeSingleFeatureRequestJSON()))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        _ = try await client.fetchFeatureRequest(id: "fr-42", appKey: "  app_portal_A  ")
        _ = try await client.getFeatureRequest(id: "fr-42", userToken: "tok-1", appKey: "app_portal_B")

        let captured = try #require(requests.value)
        #expect(captured.count == 2)
        #expect(Self.queryMap(of: captured[0])["appKey"] == "app_portal_A")
        #expect(Self.queryMap(of: captured[1])["appKey"] == "app_portal_B")
    }

    @Test func fetchFeatureRequestCrossApp404MapsToFeatureRequestNotFound() async throws {
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            (
                makeHTTPResponse(status: 404, headers: ["X-Request-Id": "req-cross-app"]),
                try encodeJSON(["error": "Feature request not found"])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        await #expect(
            throws: FeedbackClientError.featureRequestNotFound(
                message: "Feature request not found",
                requestId: "req-cross-app"
            )
        ) {
            _ = try await client.fetchFeatureRequest(id: "fr-foreign", appKey: "app_portal_A")
        }
    }

    @Test func fetchFeatureRequestRejectsInvalidAppKeyLocally() async throws {
        let reached = CaptureBox<Bool>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            reached.value = true
            return (makeHTTPResponse(), Data())
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        await #expect(throws: FeedbackClientError.invalidInput(field: "appKey")) {
            _ = try await client.fetchFeatureRequest(id: "fr-42", appKey: "../evil")
        }
        #expect(reached.value != true)
    }

    @Test func fetchCommentsPagedAndFullThreadPassAppKeyQueryWhenProvided() async throws {
        let requests = CaptureBox<[URLRequest]>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            requests.value = (requests.value ?? []) + [request]
            return (makeHTTPResponse(), try encodeJSON(Self.makeCommentsPageJSON()))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        _ = try await client.fetchComments(featureRequestId: "fr-42", limit: 50, cursor: "cur-1", appKey: "app_portal_1")
        _ = try await client.fetchComments(featureRequestId: "fr-42", appKey: "app_portal_2")
        _ = try await client.fetchComments(featureRequestId: "fr-42", limit: 25)

        let captured = try #require(requests.value)
        #expect(captured.count == 3)
        #expect(Self.queryMap(of: captured[0])["appKey"] == "app_portal_1")
        #expect(Self.queryMap(of: captured[0])["cursor"] == "cur-1")
        #expect(Self.queryMap(of: captured[1])["appKey"] == "app_portal_2")
        #expect(Self.queryMap(of: captured[2])["appKey"] == nil)
    }

    @Test func fetchCommentsRejectsInvalidAppKeyLocally() async throws {
        let reached = CaptureBox<Bool>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { _ in
            reached.value = true
            return (makeHTTPResponse(), Data())
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!)
        await #expect(throws: FeedbackClientError.invalidInput(field: "appKey")) {
            _ = try await client.fetchComments(featureRequestId: "fr-42", limit: 20, appKey: "bad/app")
        }
        #expect(reached.value != true)
    }

    @Test @MainActor func commentsViewScopesThreadFetchToPortalAppKey() async throws {
        let capture = CaptureBox<URLRequest>()
        MockURLProtocol.setHandler(forHost: Self.apiHost) { request in
            capture.value = request
            return (makeHTTPResponse(), try encodeJSON(Self.makeCommentsPageJSON()))
        }
        defer { MockURLProtocol.setHandler(forHost: Self.apiHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(Self.apiHost)")!, appKey: "app_portal_view")
        let view = CommentsView(
            client: client,
            userToken: "3f2c9a1e-7b4d-4c8a-9e2f-1a2b3c4d5e6f",
            featureRequestId: "fr-42",
            featureRequestTitle: "Dark mode",
            preResolvedAuthentication: false
        )
        await view.loadComments()

        let request = try #require(capture.value)
        #expect(Self.queryMap(of: request)["appKey"] == "app_portal_view")
    }
}
