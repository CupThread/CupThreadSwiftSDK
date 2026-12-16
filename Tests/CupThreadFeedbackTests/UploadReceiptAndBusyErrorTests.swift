import Foundation
import Testing
@testable import CupThreadFeedback

/// Tests for #643 (live `UploadedFileResponse` receipt decoding),
/// #645 (`409 upload_slot_busy`, `503 upload_isolate_busy`, `409 upload_slots_exhausted`),
/// and #651 (settle lease loss returning `409 upload_slot_busy` instead of `401`/`429`).
@Suite("UploadReceiptAndBusyErrors", .serialized)
struct UploadReceiptAndBusyErrorTests {
    private let host = "upload-receipt-busy.example.com"
    private var baseURL: URL { URL(string: "https://\(host)")! }

    private func makeSession() throws -> FeedbackUploadSession {
        let json: [String: Any] = [
            "session": [
                "sessionId": "sess-busy-1",
                "sessionToken": "stok-busy-1",
                "expiresAt": "2026-12-31T23:59:59Z",
                "maxFileSizeBytes": 20_000_000,
                "maxFiles": 8
            ],
            "files": [[
                "clientFileId": "file-1",
                "uploadId": "upl-busy-1",
                "uploadUrl": "https://\(host)/api/v1/uploads/upl-busy-1",
                "maxSizeBytes": 20_000_000
            ]]
        ]
        return try JSONDecoder().decode(FeedbackUploadSession.self, from: try encodeJSON(json))
    }

    // MARK: - #643: UploadedFileResponse schema parity & robustness

    @Test func liveUploadedFileResponseOverridesLocalFallbacks() async throws {
        // Exact OpenAPI `UploadedFileResponse` shape: server reports a
        // normalized MIME type, filename, and size (1234) distinct from the
        // 4-byte local upload data so we prove the receipt fields win (#643).
        let liveReceipt: [String: Any] = [
            "uploadId": "upl-server-id",
            "status": "uploaded",
            "stored": true,
            "filename": "server-normalized.webp",
            "mimeType": "image/webp",
            "size": 1_234,
            "sha256": "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
        ]
        MockURLProtocol.setHandler(forHost: host) { _ in
            (makeHTTPResponse(status: 200), try encodeJSON(liveReceipt))
        }
        defer { MockURLProtocol.setHandler(forHost: host, nil) }

        let client = makeClient(baseURL: baseURL)
        let session = try makeSession()
        let attachment = try await client.uploadAttachment(
            data: Data("tiny".utf8), // 4 bytes locally
            contentType: "image/png",
            session: session,
            filename: "local.png"
        )

        #expect(attachment.uploadId == "upl-server-id")
        #expect(attachment.key == "upl-server-id")
        #expect(attachment.filename == "server-normalized.webp")
        #expect(attachment.mimeType == "image/webp")
        #expect(attachment.size == 1_234)
        #expect(attachment.kind == .image)
        // Current deployments omit `downloadUrl`; `url` stays the opaque slot URL.
        #expect(attachment.url == baseURL.appending(path: "/api/v1/uploads/upl-busy-1"))
    }

    @Test func partialUploadedFileResponseDegradesToSlotAndLocalFallbacks() async throws {
        // Negative/robustness test (#643): a receipt missing fields still
        // degrades gracefully instead of throwing `invalidResponse`.
        MockURLProtocol.setHandler(forHost: host) { _ in
            (makeHTTPResponse(status: 200), try encodeJSON(["stored": true]))
        }
        defer { MockURLProtocol.setHandler(forHost: host, nil) }

        let client = makeClient(baseURL: baseURL)
        let session = try makeSession()
        let payload = Data("1234567".utf8)
        let attachment = try await client.uploadAttachment(
            data: payload,
            contentType: "application/pdf",
            session: session,
            filename: "report.pdf"
        )

        #expect(attachment.uploadId == "upl-busy-1")
        #expect(attachment.filename == "report.pdf")
        #expect(attachment.mimeType == "application/pdf")
        #expect(attachment.size == payload.count)
        #expect(attachment.kind == .r2)
        #expect(attachment.url == baseURL.appending(path: "/api/v1/uploads/upl-busy-1"))
    }

    @Test func uploadedFileCodingKeysAreSubsetOfDocumentedUploadedFileResponse() {
        // Offline guard (#643): keeps ghost field names (`contentType`, `sizeBytes`)
        // from ever returning to the decoder.
        let documentedProperties: Set<String> = [
            "uploadId", "status", "stored", "filename", "mimeType", "size", "sha256"
        ]
        #expect(UploadedFile.liveSchemaCodingKeys == documentedProperties)
        #expect(!UploadedFile.liveSchemaCodingKeys.contains("contentType"))
        #expect(!UploadedFile.liveSchemaCodingKeys.contains("sizeBytes"))
    }

    // MARK: - #645 & #651: upload_slot_busy, upload_isolate_busy, upload_slots_exhausted

    @Test func uploadPUT409UploadSlotBusyMapsToRetryableUploadSlotBusy() async throws {
        MockURLProtocol.setHandler(forHost: host) { _ in
            (
                makeHTTPResponse(status: 409, headers: ["X-Request-Id": "req-409-busy"]),
                try encodeJSON([
                    "error": "Another upload for this session is already in progress",
                    "code": "upload_slot_busy"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: host, nil) }

        let client = makeClient(baseURL: baseURL)
        let session = try makeSession()
        do {
            _ = try await client.uploadAttachment(data: Data("img".utf8), contentType: "image/png", session: session)
            Issue.record("Expected uploadSlotBusy error")
        } catch let error as FeedbackClientError {
            guard case .uploadSlotBusy(let message, let requestId) = error else {
                Issue.record("Expected .uploadSlotBusy, got \(error)")
                return
            }
            #expect(message == "Another upload for this session is already in progress")
            #expect(requestId == "req-409-busy")
            #expect(error.requestId == "req-409-busy")
            #expect(error.responseBody == nil)
            #expect(
                error.errorDescription
                    == CupThreadStrings.tr("cupthread.error.upload_slot_busy") + " (request id: req-409-busy)"
            )
            // Distinct from terminal uploadSessionInvalid / uploadSessionExpired.
            #expect(error != .uploadSessionInvalid(message: message, requestId: requestId))
            #expect(error != .uploadSessionExpired(message: message, requestId: requestId))
        }
    }

    @Test func uploadPUT503UploadIsolateBusyMapsWithRetryAfter() async throws {
        MockURLProtocol.setHandler(forHost: host) { _ in
            (
                makeHTTPResponse(
                    status: 503,
                    headers: ["Retry-After": "8", "X-Request-Id": "req-503-iso"]
                ),
                try encodeJSON([
                    "error": "Upload isolate parse budget exhausted; retry shortly",
                    "code": "upload_isolate_busy"
                ])
            )
        }
        defer { MockURLProtocol.setHandler(forHost: host, nil) }

        let client = makeClient(baseURL: baseURL)
        let session = try makeSession()
        do {
            _ = try await client.uploadAttachment(data: Data("img".utf8), contentType: "image/png", session: session)
            Issue.record("Expected uploadIsolateBusy error")
        } catch let error as FeedbackClientError {
            guard case .uploadIsolateBusy(let message, let retryAfter, let requestId) = error else {
                Issue.record("Expected .uploadIsolateBusy, got \(error)")
                return
            }
            #expect(message == "Upload isolate parse budget exhausted; retry shortly")
            #expect(retryAfter == 8)
            #expect(error.retryAfter == 8)
            #expect(requestId == "req-503-iso")
            #expect(error.requestId == "req-503-iso")
            #expect(error.responseBody == nil)
            #expect(
                error.errorDescription
                    == CupThreadStrings.tr("cupthread.error.upload_isolate_busy") + " (request id: req-503-iso)"
            )
        }
    }

    @Test func uploadSlotsExhausted409MapsToTerminalUploadSessionInvalid() {
        let error = FeedbackClient.typedError(
            statusCode: 409,
            code: "upload_slots_exhausted",
            envelopeMessage: "No pending upload slots remain",
            requestId: "req-409-exhausted"
        )
        #expect(
            error == .uploadSessionInvalid(
                message: "No pending upload slots remain",
                requestId: "req-409-exhausted"
            )
        )
    }

    @Test func convenienceConstructorsForUploadBusyErrors() {
        #expect(FeedbackClientError.uploadSlotBusy() == .uploadSlotBusy(message: nil, requestId: nil))
        #expect(
            FeedbackClientError.uploadIsolateBusy(retryAfter: 3)
                == .uploadIsolateBusy(message: nil, retryAfter: 3, requestId: nil)
        )
        #expect(
            FeedbackClientError.serviceUnavailable(retryAfter: 5)
                == .serviceUnavailable(message: nil, retryAfter: 5, requestId: nil)
        )
    }
}
