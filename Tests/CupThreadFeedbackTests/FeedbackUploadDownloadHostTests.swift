import Foundation
import Testing
@testable import CupThreadFeedback

// MARK: - Download-URL host policy over the real upload path (SEC-8)

/// Legacy `downloadUrl` compatibility + SEC-32 origin-guard coverage over the
/// real upload path (SEC-8, issue #643): current `UploadedFileResponse`
/// deployments do not serve `downloadUrl`, so these tests inject a synthetic
/// legacy `downloadUrl` field onto the live receipt shape to ensure a hostile
/// or legacy upload PUT response can never plant an off-origin URL on
/// ``FeedbackAttachment/url``, while legitimate same-registrable CDN hosts keep
/// working. The host-level unit matrix lives in ``DownloadHostValidationTests``.
@Suite("FeedbackUploadDownloadHostPolicy", .serialized)
struct FeedbackUploadDownloadHostTests {
    // Distinct from other suites' mock hosts: suites register per-host
    // MockURLProtocol handlers and run in parallel, so sharing a host would
    // cross-wire their handlers mid-flight.
    private let host = "download-host-policy.example.com"

    private let sessionJSON: [String: Any] = [
        "session": [
            "sessionId": "sess-1",
            "sessionToken": "stok-abc",
            "expiresAt": "2026-09-30T12:00:00Z",
            "maxFileSizeBytes": 20_000_000,
            "maxFiles": 8
        ],
        "files": [[
            "clientFileId": "file-1",
            "uploadId": "upl-1",
            "uploadUrl": "https://download-host-policy.example.com/api/v1/uploads/upl-1",
            "maxSizeBytes": 20_000_000
        ]]
    ]

    /// Live `UploadedFileResponse` base shape; individual tests below inject a
    /// synthetic legacy `downloadUrl` to exercise the SEC-32 origin guard (#643).
    private let uploadedJSON: [String: Any] = [
        "uploadId": "upl-1",
        "status": "uploaded",
        "stored": true,
        "filename": "f.png",
        "mimeType": "image/png",
        "size": 5,
        "sha256": "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    ]

    @Test func sameRegistrableCDNDownloadURLPropagatesToAttachmentURL() async throws {
        // A CDN host on the same registrable domain as the API base is a
        // legitimate download target and must survive host validation (SEC-8).
        var cdnUploadedJSON = uploadedJSON
        cdnUploadedJSON["downloadUrl"] = "https://cdn.example.com/uploaded.png"

        MockURLProtocol.setHandler(forHost: host) { [sessionJSON, cdnUploadedJSON] request in
            if request.url?.path == "/api/v1/uploads/sessions" {
                return (makeHTTPResponse(status: 201), try encodeJSON(sessionJSON))
            }
            return (makeHTTPResponse(status: 200), try encodeJSON(cdnUploadedJSON))
        }
        defer { MockURLProtocol.setHandler(forHost: host, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(host)")!)
        let attachment = try await client.uploadAttachment(
            data: Data("hello".utf8), filename: "f.png", mimeType: "image/png", userToken: nil
        )

        #expect(attachment.url == URL(string: "https://cdn.example.com/uploaded.png"))
    }

    @Test func publicSuffixSiblingDownloadURLDoesNotPropagateToAttachmentURL() async throws {
        // `attacker.co.uk` and `api.example.co.uk` share only the `co.uk`
        // public suffix — the legacy suffix(2) "root" comparison accepted it,
        // so a hostile PUT response could plant an off-origin URL (SEC-8).
        let coUKHost = "api.example.co.uk"
        var siblingSessionJSON = sessionJSON
        siblingSessionJSON["files"] = [[
            "clientFileId": "file-1",
            "uploadId": "upl-1",
            "uploadUrl": "https://\(coUKHost)/api/v1/uploads/upl-1",
            "maxSizeBytes": 20_000_000
        ]]
        var siblingUploadedJSON = uploadedJSON
        siblingUploadedJSON["downloadUrl"] = "https://attacker.co.uk/uploaded.png"

        MockURLProtocol.setHandler(forHost: coUKHost) { [siblingSessionJSON, siblingUploadedJSON] request in
            if request.url?.path == "/api/v1/uploads/sessions" {
                return (makeHTTPResponse(status: 201), try encodeJSON(siblingSessionJSON))
            }
            return (makeHTTPResponse(status: 200), try encodeJSON(siblingUploadedJSON))
        }
        defer { MockURLProtocol.setHandler(forHost: coUKHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(coUKHost)")!)
        let attachment = try await client.uploadAttachment(
            data: Data("hello".utf8), filename: "f.png", mimeType: "image/png", userToken: nil
        )

        #expect(attachment.url != URL(string: "https://attacker.co.uk/uploaded.png"))
        #expect(attachment.url.host == coUKHost)
    }

    @Test func candidateIPv4DownloadURLDoesNotPropagateToAttachmentURLAgainstNumericSuffixBase() async throws {
        // A candidate download host of "10.0.0.1" against a base host of "api.0.1"
        // must fail closed and fall back to the default upload URL rather than
        // matching the "0.1" suffix (SEC-27).
        let numericBaseHost = "api.0.1"
        var ipSessionJSON = sessionJSON
        ipSessionJSON["files"] = [[
            "clientFileId": "file-1",
            "uploadId": "upl-1",
            "uploadUrl": "https://\(numericBaseHost)/api/v1/uploads/upl-1",
            "maxSizeBytes": 20_000_000
        ]]
        var ipUploadedJSON = uploadedJSON
        ipUploadedJSON["downloadUrl"] = "https://10.0.0.1/uploaded.png"

        MockURLProtocol.setHandler(forHost: numericBaseHost) { [ipSessionJSON, ipUploadedJSON] request in
            if request.url?.path == "/api/v1/uploads/sessions" {
                return (makeHTTPResponse(status: 201), try encodeJSON(ipSessionJSON))
            }
            return (makeHTTPResponse(status: 200), try encodeJSON(ipUploadedJSON))
        }
        defer { MockURLProtocol.setHandler(forHost: numericBaseHost, nil) }

        let client = makeClient(baseURL: URL(string: "https://\(numericBaseHost)")!)
        let attachment = try await client.uploadAttachment(
            data: Data("hello".utf8), filename: "f.png", mimeType: "image/png", userToken: nil
        )

        #expect(attachment.url != URL(string: "https://10.0.0.1/uploaded.png"))
        #expect(attachment.url.host == numericBaseHost)
    }
}
