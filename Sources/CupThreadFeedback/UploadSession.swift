// swiftlint:disable file_length
import Foundation

// MARK: - FeedbackClient upload-session extension

extension FeedbackClient {

    /// Coordinates item PUTs across all clients for one upload session.
    ///
    /// The server admits at most one in-flight item per session and answers
    /// every sibling with HTTP 409 `upload_slot_busy` (CupThread/SaaS#1533).
    /// A static actor scopes the wait to the session id, so callers may still
    /// submit different sessions concurrently.
    private static let uploadRequestGate = UploadSessionRequestGate()

    /// Creates an upload session, pre-allocating one slot per file.
    ///
    /// Anonymous callers must present an `X-User-Token` — the session is
    /// always bound to an uploader identity, and feedback submission must
    /// later present the same identity. When `userToken` is `nil`, the SDK
    /// falls back to the client's app-key-scoped store so anonymous flows keep a
    /// stable identity. Authenticated callers attach the client's bearer token
    /// via the configured `authenticationProvider`.
    ///
    /// - Parameters:
    ///   - files: One specification per file to pre-allocate (1–8), each
    ///     declaring at least ``UploadSessionLimits/minFileSizeBytes``. An
    ///     empty array, more than ``UploadSessionLimits/allowedFileCountRange``
    ///     entries, or any zero-byte or negative `sizeBytes` is rejected
    ///     locally — see the throws list.
    ///   - userToken: Anonymous end-user token sent as `X-User-Token`. The
    ///     live contract types this identity as `format: uuid`: a non-`nil`
    ///     value that is not a UUID string throws
    ///     ``FeedbackClientError/invalidIdentityToken`` locally (issue
    ///     #617). `nil` keeps the store fallback, which only mints UUIDs.
    ///   - turnstileToken: Optional Turnstile token for apps that require one.
    ///     When `nil`, the client's `turnstileTokenProvider` is consulted as a
    ///     fallback — with the ``TurnstileAction/feedback`` binding — so one
    ///     provider configuration covers attachments and submission alike.
    ///     Render the token under that binding (the app key as `cdata`);
    ///     upload sessions deliberately share the feedback action with
    ///     `POST /api/v1/feedback`. If the server rejects the attempt with a
    ///     human-verification gate (HTTP 403), the SDK requests a fresh token
    ///     from the provider and retries exactly once before throwing.
    /// - Returns: The session, including bearer token and pre-allocated slots.
    /// - Throws: ``FeedbackClientError/uploaderIdentityRequired(message:requestId:)`` when no
    ///   identity could be presented, ``FeedbackClientError/dailyStorageQuotaExceeded(message:requestId:)``
    ///   when the workspace has exceeded its daily upload storage limit (HTTP 429
    ///   `daily_storage_quota_exceeded`), ``FeedbackClientError/rateLimited(message:requestId:)`` on
    ///   HTTP 429, ``FeedbackClientError/turnstileRequired(message:requestId:)``
    ///   when the server's Turnstile gate rejects the session creation and no
    ///   fresh token could be presented (HTTP 403 `turnstile_verification_failed`),
    ///   ``FeedbackClientError/authenticationRequired`` or
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` when the app
    ///   disables feedback attachments (HTTP 401/403),
    ///   ``FeedbackClientError/unsupportedMediaType(message:requestId:)``
    ///   when a declared MIME type or executable extension is rejected
    ///   (HTTP 400 `unsupported_mime_type` / `executable_extension_prohibited`), or
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   / ``FeedbackClientError/invalidResponse`` for other failures. A
    ///   `files` array outside ``UploadSessionLimits/allowedFileCountRange``
    ///   (empty, or more than eight entries — API-28) or containing a
    ///   specification whose `sizeBytes` is below
    ///   ``UploadSessionLimits/minFileSizeBytes`` (zero or negative — issue
    ///   #611) also throws ``FeedbackClientError/invalidInput(field:)``
    ///   locally, before the Turnstile token provider is consulted or any
    ///   request is sent; the whole array is refused, so a partial session is
    ///   never created. A non-`nil` `userToken` that is not a UUID string
    ///   also throws ``FeedbackClientError/invalidIdentityToken`` locally
    ///   (issue #617), at the same pre-Turnstile point.
    public func createUploadSession(
        files: [FeedbackUploadFileSpec],
        userToken: String?,
        turnstileToken: String? = nil
    ) async throws -> FeedbackUploadSession {
        // Reject a non-nil blank or newline-bearing caller token before the
        // Turnstile provider is consulted or store fallback runs (#497); `nil`
        // preserves the app-key-scoped store fallback. The endpoint types the
        // identity as `format: uuid`, so a non-UUID value the server can only
        // answer with `400` fails the same fail-fast gate (issue #617).
        let validatedToken = try validatedIdentityToken(userToken)
        try validateUploadFileCount(files)
        try validateUploadFileSizes(files)

        struct CreateSessionPayload: Encodable, Sendable {
            let appKey: String
            let purpose: String
            let turnstileToken: String?
            let files: [FeedbackUploadFileSpec]
        }

        let effectiveIdentity = resolvedIdentity(validatedToken)
        let data = try await sendWithTurnstileRetry(
            accepted: [201],
            challenge: .feedback(appKey: configuration.appKey),
            initialToken: turnstileToken
        ) { token, requestID in
            var request = URLRequest(url: self.configuration.baseURL.appending(path: "/api/v1/uploads/sessions"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            try self.applyCorrelationHeaders(
                userToken: effectiveIdentity,
                requestID: requestID,
                to: &request
            )
            await self.applyBearerToken(to: &request)
            request.httpBody = try self.encoder.encode(CreateSessionPayload(
                appKey: self.configuration.appKey,
                purpose: "feedback_attachment",
                turnstileToken: token,
                files: files
            ))
            return request
        }

        return try decodeSuccess(FeedbackUploadSession.self, from: data)
    }

    /// Uploads a file into a pre-allocated session slot by streaming its
    /// bytes to `PUT /api/v1/uploads/{uploadId}` with the session's bearer
    /// token.
    ///
    /// - Parameters:
    ///   - data: The raw file bytes.
    ///   - contentType: The file's MIME type; the server verifies it against
    ///     the bytes' magic content (`415` on mismatch).
    ///   - uploadSession: The session the slot belongs to.
    ///   - slot: The slot to fill; defaults to the session's first slot.
    ///   - filename: Name recorded on the returned attachment; defaults to
    ///     the slot's `clientFileId`.
    /// - Returns: The uploaded attachment reference, carrying the ``FeedbackAttachment/uploadId``
    ///   needed for feedback submission.
    /// - Note: A redirect off the configured API origin is refused — the
    ///   session bearer and the attachment bytes are never re-sent to the
    ///   redirect target — and the 3xx response surfaces as
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``.
    ///   The refusal is installed as a per-task delegate on this call, so it
    ///   holds no matter which session the client runs in — including one
    ///   injected through ``FeedbackClient/init(configuration:session:turnstileTokenProvider:authenticationProvider:userAttributesSigner:)``
    ///   that carries no redirect policy of its own (#561).
    /// - Throws: ``FeedbackClientError/payloadTooLarge(message:requestId:)`` (HTTP 413),
    ///   ``FeedbackClientError/unsupportedMediaType(message:requestId:)`` (HTTP 415),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)`` (HTTP 429),
    ///   ``FeedbackClientError/uploadSessionExpired(message:requestId:)`` (HTTP 401 `session_expired` /
    ///   `session_invalid_or_expired`), ``FeedbackClientError/uploadSessionInvalid(message:requestId:)``
    ///   (HTTP 401 `session_invalid` / HTTP 409 `session_not_pending`, `already_uploaded`,
    ///   `upload_slots_exhausted` — terminal for that item),
    ///   ``FeedbackClientError/uploadSlotBusy(message:requestId:)``
    ///   (HTTP 409 `upload_slot_busy` — another sibling in this session holds the
    ///   in-flight claim or this request lost its claim lease before settling;
    ///   retryable after a short backoff),
    ///   ``FeedbackClientError/uploadIsolateBusy(message:retryAfter:requestId:)``
    ///   (HTTP 503 `upload_isolate_busy` — server isolate parse budget exhausted;
    ///   retryable with backoff honoring `retryAfter`),
    ///   ``FeedbackClientError/imageUploadFailed(message:requestId:)``
    ///   (HTTP 500 `image_upload_failed` — an unexpected server-side storage
    ///   failure; retryable), or
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)`` /
    ///   ``FeedbackClientError/invalidResponse`` for other failures.
    /// - Note: Upload item requests for one session are serialized by the SDK,
    ///   matching the server's one-in-flight-item-per-session policy. Parallel
    ///   callers wait for the active sibling PUT instead of triggering its
    ///   HTTP 409 `upload_slot_busy` collision response.
    public func uploadAttachment(
        data: Data,
        contentType: String,
        session uploadSession: FeedbackUploadSession,
        slot: FeedbackUploadSession.File? = nil,
        filename: String? = nil
    ) async throws -> FeedbackAttachment {
        guard let slot = slot ?? uploadSession.files.first else {
            throw FeedbackClientError.unreadableUploadResponse
        }
        if let limit = uploadSession.effectiveMaxSizeBytes(for: slot), data.count > limit {
            throw FeedbackClientError.payloadTooLarge(message: nil)
        }
        try validateSvgInspectionSize(
            size: data.count,
            contentType: contentType,
            filename: filename ?? slot.clientFileId
        )

        return try await Self.uploadRequestGate.run(for: uploadSession.session.sessionId) {
            var request = try self.uploadRequest(
                slot: slot,
                sessionToken: uploadSession.session.sessionToken,
                contentType: contentType
            )
            request.httpBody = data

            // Per-task redirect delegate (#561): injected sessions carry no
            // session-level `SameOriginRedirectLimiter`, and Foundation's default
            // redirect policy would replay the PUT — bearer and attachment bytes
            // included — to whatever host a 3xx `Location` names. On the default
            // session this duplicates the session-level limiter identically.
            let (responseData, response) = try await self.session.data(
                for: request,
                delegate: SameOriginRedirectLimiter()
            )
            try self.validateUploadResponse(response, data: responseData)
            return self.finalizedAttachment(
                from: responseData,
                contentType: contentType,
                slot: slot,
                fallbackSize: data.count,
                filename: filename
            )
        }
    }

    /// Uploads a file into a pre-allocated session slot by streaming it from
    /// disk to `PUT /api/v1/uploads/{uploadId}` with the session's bearer
    /// token.
    ///
    /// The body is handed to URLSession as a file URL (`upload(for:fromFile:)`),
    /// so the bytes are streamed off disk in bounded chunks instead of being
    /// buffered in memory for the whole request — a large attachment never
    /// exists twice in RAM during the network round-trip. Prefer this variant
    /// for large files and memory-constrained hosts (app extensions); the
    /// ``uploadAttachment(data:contentType:session:slot:filename:)`` variant
    /// stays convenient for bytes already in memory.
    ///
    /// - Parameters:
    ///   - fileURL: URL of the file to upload; its bytes are sent unmodified.
    ///   - contentType: The file's MIME type; the server verifies it against
    ///     the bytes' magic content (`415` on mismatch).
    ///   - uploadSession: The session the slot belongs to.
    ///   - slot: The slot to fill; defaults to the session's first slot.
    ///   - filename: Name recorded on the returned attachment; defaults to
    ///     the slot's `clientFileId`.
    /// - Returns: The uploaded attachment reference, carrying the ``FeedbackAttachment/uploadId``
    ///   needed for feedback submission.
    /// - Note: A redirect off the configured API origin is refused — the
    ///   session bearer and the streamed attachment bytes are never re-sent
    ///   to the redirect target — and the 3xx response surfaces as
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``.
    ///   The refusal is installed as a per-task delegate on this call, so it
    ///   holds no matter which session the client runs in — including one
    ///   injected through ``FeedbackClient/init(configuration:session:turnstileTokenProvider:authenticationProvider:userAttributesSigner:)``
    ///   that carries no redirect policy of its own (#561).
    /// - Throws: ``FeedbackClientError/payloadTooLarge(message:requestId:)`` (HTTP 413),
    ///   ``FeedbackClientError/unsupportedMediaType(message:requestId:)`` (HTTP 415),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)`` (HTTP 429),
    ///   ``FeedbackClientError/uploadSessionExpired(message:requestId:)`` (HTTP 401 `session_expired` /
    ///   `session_invalid_or_expired`), ``FeedbackClientError/uploadSessionInvalid(message:requestId:)``
    ///   (HTTP 401 `session_invalid` / HTTP 409 `session_not_pending`, `already_uploaded`,
    ///   `upload_slots_exhausted` — terminal for that item),
    ///   ``FeedbackClientError/uploadSlotBusy(message:requestId:)``
    ///   (HTTP 409 `upload_slot_busy` — another sibling in this session holds the
    ///   in-flight claim or this request lost its claim lease before settling;
    ///   retryable after a short backoff),
    ///   ``FeedbackClientError/uploadIsolateBusy(message:retryAfter:requestId:)``
    ///   (HTTP 503 `upload_isolate_busy` — server isolate parse budget exhausted;
    ///   retryable with backoff honoring `retryAfter`),
    ///   ``FeedbackClientError/imageUploadFailed(message:requestId:)``
    ///   (HTTP 500 `image_upload_failed` — an unexpected server-side storage
    ///   failure; retryable), or
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)`` /
    ///   ``FeedbackClientError/invalidResponse`` for other failures.
    /// - Note: Upload item requests for one session are serialized by the SDK,
    ///   matching the server's one-in-flight-item-per-session policy. Parallel
    ///   callers wait for the active sibling PUT instead of triggering its
    ///   HTTP 409 `upload_slot_busy` collision response.
    public func uploadAttachment(
        fileURL: URL,
        contentType: String,
        session uploadSession: FeedbackUploadSession,
        slot: FeedbackUploadSession.File? = nil,
        filename: String? = nil
    ) async throws -> FeedbackAttachment {
        guard let slot = slot ?? uploadSession.files.first else {
            throw FeedbackClientError.unreadableUploadResponse
        }
        let fileSize = try fileSize(at: fileURL)
        if let limit = uploadSession.effectiveMaxSizeBytes(for: slot), fileSize > limit {
            throw FeedbackClientError.payloadTooLarge(message: nil)
        }
        try validateSvgInspectionSize(
            size: fileSize,
            contentType: contentType,
            filename: filename ?? fileURL.lastPathComponent
        )

        return try await Self.uploadRequestGate.run(for: uploadSession.session.sessionId) {
            let request = try self.uploadRequest(
                slot: slot,
                sessionToken: uploadSession.session.sessionToken,
                contentType: contentType
            )
            let (responseData, response) = try await self.session.upload(
                for: request,
                fromFile: fileURL,
                delegate: SameOriginRedirectLimiter()
            )
            try self.validateUploadResponse(response, data: responseData)
            return self.finalizedAttachment(
                from: responseData,
                contentType: contentType,
                slot: slot,
                fallbackSize: fileSize,
                filename: filename
            )
        }
    }

    /// Uploads one file end-to-end: creates a session bound to the end-user
    /// identity, then streams the bytes into the session's first slot.
    ///
    /// When `userToken` is `nil`, the SDK falls back to the client's
    /// app-key-scoped store so anonymous flows keep a stable identity across session creation and
    /// feedback submission.
    ///
    /// - Parameters:
    ///   - data: The raw file bytes; at least one byte. Empty data is
    ///     rejected locally — see the throws list.
    ///   - filename: Name shown in the console, e.g. `"screenshot.png"`.
    ///   - mimeType: The file's MIME type, e.g. `"image/png"`. Only PNG,
    ///     JPEG, WebP, and GIF are accepted by the server.
    ///   - userToken: Anonymous token; when given it is sent as `X-User-Token`.
    ///   - turnstileToken: Optional Turnstile token for the upload-session
    ///     creation, minted under the ``TurnstileAction/feedback`` binding
    ///     (e.g. by ``TurnstileChallengeSheet``). When `nil`, the client's
    ///     `turnstileTokenProvider` is consulted as a fallback.
    /// - Returns: The uploaded attachment, carrying its `uploadId` for
    ///   `FeedbackDraft.attachments`.
    /// - Throws: ``FeedbackClientError/invalidInput(field:)`` when `data` is
    ///   empty — the session endpoint requires `sizeBytes ≥ 1` (issue #611),
    ///   so the call is refused before the Turnstile token provider is
    ///   consulted or any request is sent;
    ///   ``FeedbackClientError/invalidIdentityToken`` when `userToken` is
    ///   given but is not a UUID string (issue #617 — the same pre-Turnstile
    ///   point); ``FeedbackClientError/unsupportedMediaType(message:requestId:)`` when
    ///   the type is not accepted, ``FeedbackClientError/payloadTooLarge(message:requestId:)`` when
    ///   it exceeds the slot limit, ``FeedbackClientError/uploaderIdentityRequired(message:requestId:)``
    ///   when no identity could be presented,
    ///   ``FeedbackClientError/uploadSessionExpired(message:requestId:)`` when the upload session
    ///   expires, ``FeedbackClientError/uploadSessionInvalid(message:requestId:)`` for terminal
    ///   session lifecycle failures (`session_invalid`, `session_not_pending`,
    ///   `already_uploaded`, `upload_slots_exhausted`),
    ///   ``FeedbackClientError/uploadSlotBusy(message:requestId:)`` when another
    ///   upload holds the session's in-flight claim or the settle lease was lost
    ///   (HTTP 409 `upload_slot_busy`; retryable with backoff),
    ///   ``FeedbackClientError/uploadIsolateBusy(message:retryAfter:requestId:)``
    ///   when the server isolate parse budget is exhausted (HTTP 503
    ///   `upload_isolate_busy`; retryable honoring `retryAfter`),
    ///   ``FeedbackClientError/dailyStorageQuotaExceeded(message:requestId:)`` when the workspace
    ///   has exceeded its daily upload limit,
    ///   ``FeedbackClientError/imageUploadFailed(message:requestId:)`` when the
    ///   server hits an unexpected storage failure (HTTP 500
    ///   `image_upload_failed`; retryable), or
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)`` for
    ///   other server failures.
    public func uploadAttachment(
        data: Data,
        filename: String,
        mimeType: String,
        userToken: String? = nil,
        turnstileToken: String? = nil
    ) async throws -> FeedbackAttachment {
        try validateSvgInspectionSize(size: data.count, contentType: mimeType, filename: filename)
        let uploadSession = try await createUploadSession(
            files: [FeedbackUploadFileSpec(
                clientFileId: "file-1",
                filename: filename,
                contentType: mimeType,
                sizeBytes: data.count
            )],
            userToken: userToken,
            turnstileToken: turnstileToken
        )
        return try await uploadAttachment(
            data: data,
            contentType: mimeType,
            session: uploadSession,
            filename: filename
        )
    }

    /// Uploads one file end-to-end by streaming it from disk: creates a
    /// session bound to the end-user identity, then streams the file's bytes
    /// into the session's first slot via `upload(for:fromFile:)`, so the
    /// attachment is never fully buffered in RAM during the network
    /// round-trip.
    ///
    /// When `userToken` is `nil`, the SDK falls back to the client's
    /// app-key-scoped store so anonymous flows keep a stable identity across session creation and
    /// feedback submission.
    ///
    /// - Parameters:
    ///   - fileURL: URL of the file to upload; its bytes are sent unmodified.
    ///     The file must hold at least one byte — an empty file is rejected
    ///     locally — see the throws list.
    ///   - filename: Name shown in the console, e.g. `"screenshot.png"`.
    ///   - mimeType: The file's MIME type, e.g. `"image/png"`. Only PNG,
    ///     JPEG, WebP, and GIF are accepted by the server.
    ///   - userToken: Anonymous token; when given it is sent as `X-User-Token`.
    ///   - turnstileToken: Optional Turnstile token for the upload-session
    ///     creation, minted under the ``TurnstileAction/feedback`` binding
    ///     (e.g. by ``TurnstileChallengeSheet``). When `nil`, the client's
    ///     `turnstileTokenProvider` is consulted as a fallback.
    /// - Returns: The uploaded attachment, carrying its `uploadId` for
    ///   `FeedbackDraft.attachments`.
    /// - Throws: ``FeedbackClientError/invalidInput(field:)`` when the file
    ///   is empty or its on-disk size cannot be read — the session endpoint
    ///   requires `sizeBytes ≥ 1` (issue #611), so the call is refused before
    ///   the Turnstile token provider is consulted or any request is sent
    ///   (a missing file surfaces FileManager's own error);
    ///   ``FeedbackClientError/invalidIdentityToken`` when `userToken` is
    ///   given but is not a UUID string (issue #617 — checked before the
    ///   file is even stat'd);
    ///   ``FeedbackClientError/unsupportedMediaType(message:requestId:)`` when the type
    ///   is not accepted, ``FeedbackClientError/payloadTooLarge(message:requestId:)`` when it
    ///   exceeds the slot limit, ``FeedbackClientError/uploaderIdentityRequired(message:requestId:)``
    ///   when no identity could be presented,
    ///   ``FeedbackClientError/uploadSessionExpired(message:requestId:)`` when the upload session
    ///   expires, ``FeedbackClientError/uploadSessionInvalid(message:requestId:)`` for terminal
    ///   session lifecycle failures (`session_invalid`, `session_not_pending`,
    ///   `already_uploaded`, `upload_slots_exhausted`),
    ///   ``FeedbackClientError/uploadSlotBusy(message:requestId:)`` when another
    ///   upload holds the session's in-flight claim or the settle lease was lost
    ///   (HTTP 409 `upload_slot_busy`; retryable with backoff),
    ///   ``FeedbackClientError/uploadIsolateBusy(message:retryAfter:requestId:)``
    ///   when the server isolate parse budget is exhausted (HTTP 503
    ///   `upload_isolate_busy`; retryable honoring `retryAfter`),
    ///   ``FeedbackClientError/dailyStorageQuotaExceeded(message:requestId:)`` when the workspace
    ///   has exceeded its daily upload limit,
    ///   ``FeedbackClientError/imageUploadFailed(message:requestId:)`` when the
    ///   server hits an unexpected storage failure (HTTP 500
    ///   `image_upload_failed`; retryable), or
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)`` for
    ///   other server failures.
    public func uploadAttachment(
        fileURL: URL,
        filename: String,
        mimeType: String,
        userToken: String? = nil,
        turnstileToken: String? = nil
    ) async throws -> FeedbackAttachment {
        // The uuid gate runs before `fileSize(at:)` is consulted, so a
        // non-UUID identity is reported before any filesystem access
        // (issue #617); the session-creation call below re-checks.
        let validatedToken = try validatedIdentityToken(userToken)
        let fileSize = try fileSize(at: fileURL)
        try validateSvgInspectionSize(size: fileSize, contentType: mimeType, filename: filename)
        let uploadSession = try await createUploadSession(
            files: [FeedbackUploadFileSpec(
                clientFileId: "file-1",
                filename: filename,
                contentType: mimeType,
                sizeBytes: fileSize
            )],
            userToken: validatedToken,
            turnstileToken: turnstileToken
        )
        return try await uploadAttachment(
            fileURL: fileURL,
            contentType: mimeType,
            session: uploadSession,
            filename: filename
        )
    }

    // MARK: Helpers

    /// Rejects a `files` array outside ``UploadSessionLimits/allowedFileCountRange``
    /// (API-28) before a Turnstile token is consumed or any request is built.
    /// The server can only answer such a session creation with `400`, and the
    /// headless programmatic path has no attachment-picker gate to stop it
    /// first — mirroring `FeedbackAttachmentStateMachine` without the UI.
    /// Throws ``FeedbackClientError/invalidInput(field:)`` naming `files`
    /// (#614) — never ``FeedbackClientError/invalidResponse``, which describes
    /// a malformed server response.
    func validateUploadFileCount(_ files: [FeedbackUploadFileSpec]) throws {
        guard UploadSessionLimits.allowedFileCountRange.contains(files.count) else {
            throw FeedbackClientError.invalidInput(field: "files")
        }
    }

    /// Rejects any specification whose `sizeBytes` is below
    /// ``UploadSessionLimits/minFileSizeBytes`` (issue #611) before a Turnstile
    /// token is consumed or any request is built. The live
    /// `CreateUploadSessionFileInput` schema requires `sizeBytes ≥ 1`, so a
    /// zero-byte or negative declaration can only be answered with `400`; the
    /// server validates the payload as one object, so one bad specification
    /// fails the whole array and a partial session is never created. Same
    /// local rejection as the sibling count check so both bounds read
    /// identically to callers (issue #614).
    func validateUploadFileSizes(_ files: [FeedbackUploadFileSpec]) throws {
        guard files.allSatisfy({ $0.sizeBytes >= UploadSessionLimits.minFileSizeBytes }) else {
            throw FeedbackClientError.invalidInput(field: "files[].sizeBytes")
        }
    }

    /// Rejects a payload identified as SVG above the server's content-screening
    /// decode ceiling before any upload bytes leave the client.
    func validateSvgInspectionSize(
        size: Int,
        contentType: String,
        filename: String?
    ) throws {
        guard isSvgInspectionCandidate(contentType: contentType, filename: filename),
              size > UploadSessionLimits.maxSvgInspectionBytes else {
            return
        }
        throw FeedbackClientError.unsupportedMediaType(
            message: "SVG exceeds the content-inspection size limit of \(UploadSessionLimits.maxSvgInspectionBytes) bytes"
        )
    }

    private func isSvgInspectionCandidate(contentType: String, filename: String?) -> Bool {
        let mediaType = contentType
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if mediaType == "image/svg+xml" {
            return true
        }
        guard let filename else { return false }
        return URL(fileURLWithPath: filename).pathExtension.caseInsensitiveCompare("svg") == .orderedSame
    }

    /// Builds the `PUT /api/v1/uploads/{uploadId}` request for a slot.
    private func uploadRequest(
        slot: FeedbackUploadSession.File,
        sessionToken: String,
        contentType: String
    ) throws -> URLRequest {
        var request = URLRequest(url: try uploadURL(from: slot.uploadUrl))
        request.httpMethod = "PUT"
        // Cookie isolation (#585): the upload PUT authenticates with the
        // bearer token alone; ambient host cookies must never ride along.
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(nextRequestID(), forHTTPHeaderField: "X-Request-Id")
        request.setValue(Self.sdkVersion, forHTTPHeaderField: "X-SDK-Version")
        return request
    }

    private func validateUploadResponse(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        try validateResponse(httpResponse, data: data, accepted: [200])
    }

    /// Decodes the documented `UploadedFileResponse` receipt leniently (#643),
    /// preferring server-authoritative `mimeType`, `size`, `filename`, and
    /// `uploadId` over local/slot fallbacks whenever present.
    private func finalizedAttachment(
        from responseData: Data,
        contentType: String,
        slot: FeedbackUploadSession.File,
        fallbackSize: Int,
        filename: String?
    ) -> FeedbackAttachment {
        let uploaded = try? decoder.decode(UploadedFile.self, from: responseData)
        let uploadId = uploaded?.uploadId ?? slot.uploadId
        let mimeType = uploaded?.mimeType ?? contentType
        let resolvedDownload = resolvedDownloadURL(from: uploaded?.downloadUrl)
        let defaultUploadURL = (try? uploadURL(from: slot.uploadUrl)) ??
            configuration.baseURL.appending(path: "/api/v1/uploads")

        return FeedbackAttachment(
            kind: mimeType.hasPrefix("image/") ? .image : .r2,
            uploadId: uploadId,
            key: uploadId,
            url: resolvedDownload ?? defaultUploadURL,
            filename: uploaded?.filename ?? filename ?? slot.clientFileId,
            mimeType: mimeType,
            size: uploaded?.size ?? fallbackSize
        )
    }

    /// The on-disk size of `fileURL`, failing closed: a `.size` attribute that
    /// is missing or not representable as `Int` throws
    /// ``FeedbackClientError/invalidInput(field:)`` naming `fileURL` (issue
    /// #614) rather than reading as `0`, which would make an unreadable
    /// attribute indistinguishable from an empty file and — on the
    /// session-creation path — build a `sizeBytes: 0` specification the
    /// server can only reject (issue #611). A missing file surfaces
    /// FileManager's own error.
    private func fileSize(at fileURL: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard let size = attributes[.size] as? Int else {
            throw FeedbackClientError.invalidInput(field: "fileURL")
        }
        return size
    }

    /// Resolves and validates an upload slot URL against the configured base URL.
    ///
    /// Accepts:
    /// - `nil` or empty string: defaults to `configuration.baseURL.appending(path: "/api/v1/uploads")`.
    /// - Relative path: resolved against `configuration.baseURL`.
    /// - Same-host absolute `http`/`https` URL matching `configuration.baseURL.host` (case-insensitive).
    ///
    /// Throws ``FeedbackClientError/invalidResponse`` on off-origin absolute URLs,
    /// protocol-relative URLs (`//`), URLs containing embedded credentials (userinfo),
    /// disallowed schemes, or URLs whose effective port differs from
    /// `configuration.baseURL`.
    func uploadURL(from uploadUrl: String?) throws -> URL {
        let trimmed = uploadUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else {
            return configuration.baseURL.appending(path: "/api/v1/uploads")
        }
        // Upload slots require exact host equality; every other same-origin
        // leg (scheme, userinfo, effective port) is enforced by the shared
        // validator below.
        guard let candidate = sameOriginURL(
            trimmed,
            hostPolicy: { candidateHost, baseHost in
                candidateHost.caseInsensitiveCompare(baseHost) == .orderedSame
            }
        ) else {
            throw FeedbackClientError.invalidResponse
        }
        return candidate
    }

    /// Shared same-origin validation for untrusted URL strings returned by
    /// upload responses — slot URLs (`uploadUrl`) and download URLs
    /// (`downloadUrl`) alike.
    ///
    /// Enforces the full three-legged origin definition
    /// (`SameOriginRedirectLimiter.isSameOrigin`): `http`/`https` scheme with
    /// the `https`-base downgrade guard, embedded-credential (userinfo)
    /// rejection, and **effective-port equality** against
    /// `configuration.baseURL` (defaulting 80/443 by scheme, so an explicit
    /// `:443` matches an implicit default). Only the host decision is
    /// delegated to `hostPolicy` — exact equality for upload slots, the
    /// documented registrable-domain widening
    /// (``isAllowedDownloadHost(_:baseHost:)``) for download URLs — so a
    /// policy change to any leg lands on both paths at once (SEC-32).
    ///
    /// Returns `nil` for nil, empty, protocol-relative (`//`), unparseable,
    /// or off-origin input.
    private func sameOriginURL(
        _ urlString: String?,
        hostPolicy: (_ candidateHost: String, _ baseHost: String) -> Bool
    ) -> URL? {
        guard let urlString else { return nil }
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return nil }

        let candidate: URL
        if let parsed = URL(string: trimmed), parsed.scheme != nil {
            candidate = parsed
        } else if let resolved = URL(string: trimmed, relativeTo: configuration.baseURL)?.absoluteURL {
            candidate = resolved
        } else {
            return nil
        }

        guard candidate.user == nil, candidate.password == nil,
              let scheme = candidate.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        if configuration.baseURL.scheme?.lowercased() == "https", scheme != "https" {
            return nil
        }
        guard let candidateHost = candidate.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !candidateHost.isEmpty,
              let baseHost = configuration.baseURL.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !baseHost.isEmpty else {
            return nil
        }
        let basePort = configuration.baseURL.port ?? (configuration.baseURL.scheme?.lowercased() == "http" ? 80 : 443)
        let candidatePort = candidate.port ?? (scheme == "http" ? 80 : 443)
        guard basePort == candidatePort else {
            return nil
        }
        guard hostPolicy(candidateHost, baseHost) else {
            return nil
        }
        return candidate
    }

    /// Validates an untrusted legacy `downloadUrl` string if an older deployment
    /// includes one on an upload PUT response (current `UploadedFileResponse`
    /// deployments omit `downloadUrl` altogether — issue #643):
    /// - Accepts relative paths resolved against `configuration.baseURL`.
    /// - Accepts absolute `http`/`https` URLs whose host matches `configuration.baseURL.host`
    ///   or shares its registrable domain (e.g. CDN subdomains or the apex of the
    ///   same domain; public-suffix and multi-tenant siblings never match).
    /// - Same-origin includes the effective port: absolute URLs on a port other
    ///   than `configuration.baseURL`'s (defaulting 80/443 by scheme) are rejected,
    ///   mirroring the upload-slot validator and the redirect policy (SEC-32).
    /// - Returns `nil` for off-origin, protocol-relative, userinfo-containing,
    ///   disallowed-scheme, or non-same-port URLs.
    func resolvedDownloadURL(from downloadUrl: String?) -> URL? {
        sameOriginURL(downloadUrl, hostPolicy: isAllowedDownloadHost)
    }

    /// Maps upload session lifecycle and contention error envelopes on PUT
    /// (API-13, #645, #651):
    /// - `401 session_expired` / `session_invalid_or_expired` → `.uploadSessionExpired`
    /// - `401 session_invalid`, `409 session_not_pending` / `already_uploaded` /
    ///   `upload_slots_exhausted` → `.uploadSessionInvalid` (terminal)
    /// - `409 upload_slot_busy` → `.uploadSlotBusy` (retryable after backoff —
    ///   sibling in-flight or settle lease loss)
    /// - `503 upload_isolate_busy` → `.uploadIsolateBusy` (retryable with
    ///   backoff honoring `Retry-After`)
    static func uploadSessionLifecycleTypedError(
        statusCode: Int,
        code: String?,
        envelopeMessage: String?,
        retryAfter: TimeInterval? = nil,
        requestId: String?
    ) -> FeedbackClientError? {
        switch (statusCode, code) {
        case (401, "session_expired"),
             (401, "session_invalid_or_expired"):
            return .uploadSessionExpired(message: envelopeMessage, requestId: requestId)
        case (401, "session_invalid"),
             (409, "session_not_pending"),
             (409, "already_uploaded"),
             (409, "upload_slots_exhausted"):
            return .uploadSessionInvalid(message: envelopeMessage, requestId: requestId)
        case (409, "upload_slot_busy"):
            return .uploadSlotBusy(message: envelopeMessage, requestId: requestId)
        case (503, "upload_isolate_busy"):
            return .uploadIsolateBusy(
                message: envelopeMessage,
                retryAfter: retryAfter,
                requestId: requestId
            )
        default:
            return nil
        }
    }
}

private actor UploadSessionRequestGate {
    private var activeSessions = Set<String>()
    private var waiters: [String: [Waiter]] = [:]

    func run<T: Sendable>(
        for sessionID: String,
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        try await acquire(sessionID)
        do {
            try Task.checkCancellation()
            let result = try await operation()
            release(sessionID)
            return result
        } catch {
            release(sessionID)
            throw error
        }
    }

    private func acquire(_ sessionID: String) async throws {
        guard activeSessions.insert(sessionID).inserted else {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiters[sessionID, default: []].append(
                        Waiter(id: waiterID, continuation: continuation)
                    )
                }
            } onCancel: {
                Task { await self.cancelWaiter(for: sessionID, waiterID: waiterID) }
            }
            return
        }
    }

    private func cancelWaiter(for sessionID: String, waiterID: UUID) {
        guard let waiterIndex = waiters[sessionID]?.firstIndex(where: { $0.id == waiterID }) else {
            return
        }
        let waiter = waiters[sessionID]?.remove(at: waiterIndex)
        waiter?.continuation.resume(throwing: CancellationError())
    }

    private func release(_ sessionID: String) {
        if let waiter = waiters[sessionID]?.first {
            waiters[sessionID]?.removeFirst()
            waiter.continuation.resume()
        } else {
            activeSessions.remove(sessionID)
        }
    }
}

private struct Waiter: Sendable {
    let id: UUID
    let continuation: CheckedContinuation<Void, Error>
}
