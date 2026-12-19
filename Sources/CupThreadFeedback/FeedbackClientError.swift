// swiftlint:disable file_length
import Foundation

/// Errors thrown by ``FeedbackClient`` network calls.
public enum FeedbackClientError: LocalizedError, Equatable, Sendable {
    /// A response could not be interpreted: a `URLResponse` that is not an
    /// `HTTPURLResponse`, a request the SDK could not form, or a 2xx success
    /// body that failed JSON decoding — mapped here so hosts never observe a
    /// raw `DecodingError`. Reserved for the network boundary: caller-input
    /// preflights throw their typed cases
    /// (``FeedbackClientError/invalidInput(field:)`` or a convention-appropriate
    /// not-found error) and never this one (issue #614).
    case invalidResponse
    /// The upload endpoint returned a success response (200, 201, or 202)
    /// whose body could not be decoded.
    case unreadableUploadResponse
    /// The client's configuration is structurally invalid, so no request was
    /// sent (SEC-22): the app key is blank after trimming, or contains
    /// characters outside `[A-Za-z0-9_.-]`, exceeds 64 characters, or carries
    /// a traversal sequence — none of which can form a legal endpoint path,
    /// query item, Turnstile `cdata`, or HMAC canonical line. `message` is a
    /// developer-facing diagnostic naming the violated rule; it is never
    /// shown to end users. Fix the ``FeedbackClientConfiguration`` and retry.
    case invalidConfiguration(message: String)
    /// The endpoint requires a signed-in user — e.g. the app's changelog or
    /// roadmap is restricted and anonymous access is disabled, no bearer token
    /// was presented by the authentication provider, or a presented Clerk
    /// session belongs to a banned, locked, or deleted account
    /// (`401 authentication_required`, SEC-94). Because this error does not
    /// identify which session was rejected (and also fires when no bearer was
    /// attached), discard a stored Clerk session only when the failing request
    /// actually presented that session and your Clerk integration confirms it
    /// was rejected; if no bearer was attached or the active session changed,
    /// treat this as signed-out/retry rather than clearing session state.
    case authenticationRequired
    /// The server's permission policy rejected the action (HTTP 403) — e.g.
    /// anonymous feedback or voting is disabled for the app in the CupThread
    /// console, or the reporting platform is outside the console's platform
    /// allow-list. The console switch, not the network, is the cause; SDK
    /// surfaces preflight-gate so this mostly appears when UI races a
    /// console change. `message` is the raw server text for diagnostics and
    /// is never shown to end users.
    case forbidden(message: String?, requestId: String?)
    /// An attachment referenced in the feedback submission was rejected by server-side content inspection
    /// (e.g. prohibited file types or malware signatures, HTTP `422 scan_rejected`). `message` carries the
    /// raw server rejection detail for diagnostics — see ``scanDetail``; it is never shown to end users.
    case scanRejected(message: String, requestId: String?)
    /// A metered action hit the server's per-client-IP rate limit (HTTP 429) —
    /// e.g. voting too fast, or a burst of uploads. Recoverable: wait for the
    /// rate-limit window before retrying.
    case rateLimited(message: String?, requestId: String?)
    /// An upload was rejected by the media-type policy (HTTP 415 or HTTP 400
    /// `unsupported_mime_type` / `executable_extension_prohibited`) — e.g. SVG,
    /// executable extension, or bytes that do not match the declared MIME type.
    /// Only PNG, JPEG, WebP, and GIF are accepted.
    case unsupportedMediaType(message: String?, requestId: String?)
    /// An upload exceeded the server's size limit (HTTP 413).
    case payloadTooLarge(message: String?, requestId: String?)
    /// The submission's free-text content exceeded the client-side payload
    /// budget and was rejected locally, before any network round trip
    /// (BUG-18). Shorten the text — typically the description or comment
    /// body — and submit again. The per-field caps live in
    /// ``IntakeTextLimits``; the server's `413` for uploads keeps mapping to
    /// ``FeedbackClientError/payloadTooLarge(message:requestId:)``.
    case textTooLong
    /// No end-user identity could be presented where one is required
    /// (HTTP 400 `uploader_identity_required`) — upload sessions are always
    /// bound to an uploader identity.
    case uploaderIdentityRequired(message: String?, requestId: String?)
    /// The request presented a different identity than the one that created
    /// the referenced upload session (HTTP 400 `uploader_mismatch`).
    /// Re-attach the file with the same `userToken` and try again.
    case uploaderMismatch(message: String?, requestId: String?)
    /// The app's workspace reached its monthly submission quota
    /// (HTTP 402 `tier_limit_submissions`) and the submission was not
    /// accepted. Submissions succeed again once the quota resets or the
    /// workspace's plan is upgraded in the developer console.
    case submissionQuotaExceeded(message: String?, requestId: String?)
    /// The app's workspace subscription is inactive or canceled
    /// (HTTP 402 `subscription_inactive`) and the submission was not
    /// accepted. Submissions succeed again once the workspace's subscription
    /// is reactivated.
    case subscriptionInactive(message: String?, requestId: String?)
    /// The app's workspace reached its daily upload storage quota
    /// (HTTP 429 `daily_storage_quota_exceeded`) and the upload session was
    /// not created. Sessions succeed again once the quota resets or the
    /// workspace's storage limit is upgraded in the developer console.
    case dailyStorageQuotaExceeded(message: String?, requestId: String?)
    /// An attachment upload failed with an unexpected server-side storage
    /// error (HTTP 500 `image_upload_failed` — an R2, Cloudflare Images, or
    /// D1 failure behind the upload intake). Transient from the caller's
    /// perspective: wait briefly and retry the upload (issue #401). The
    /// server's body is stable and provider-agnostic — infrastructure detail
    /// is logged server-side only — so `message` carries no actionable
    /// diagnostics and is never shown to end users.
    case imageUploadFailed(message: String?, requestId: String?)
    /// The server's Cloudflare Turnstile human-verification gate rejected the
    /// submission (HTTP 403) and no fresh token could be presented. Create
    /// the client with a `turnstileTokenProvider` — or arrange a server-side
    /// exemption with the app's operator — so intake can succeed; retrying
    /// the submission unchanged will not.
    case turnstileRequired(message: String?, requestId: String?)
    /// The requested user profile could not be found (HTTP 404). `message`
    /// carries the raw server text for diagnostics — see ``responseBody``;
    /// it is never shown to end users. `requestId` is the response's
    /// `X-Request-Id` correlation id for support requests (`nil` when the
    /// id was rejected locally, before any request was sent — API-26).
    case userProfileNotFound(message: String?, requestId: String?)
    /// Comments are not available for the requested feature request (HTTP 404) —
    /// e.g. comments are disabled for this item or the thread has not been initialized.
    /// `message` carries the raw server text for diagnostics; it is never shown to end users.
    case commentsUnavailable(message: String?, requestId: String?)
    /// The requested feature request could not be found, is unapproved, or belongs to an app
    /// with public access disabled (HTTP 404). `message` carries the raw server text for diagnostics.
    case featureRequestNotFound(message: String?, requestId: String?)
    /// The reply target no longer qualifies as a parent (HTTP 400
    /// `invalid_parent`) — the comment being replied to was hidden,
    /// soft-deleted, or belongs to a different feature request by the time
    /// the reply was submitted. Clear the composer's reply target and
    /// submit again to post a top-level comment. `message` carries the raw
    /// server text for diagnostics; it is never shown to end users.
    case invalidParent(message: String?, requestId: String?)
    /// The changelog subscription was rejected because the email address has not
    /// been verified (HTTP 403 `email_not_verified`). Prompt the user to use their
    /// signed-in account email.
    case emailNotVerified(message: String?, requestId: String?)
    /// A payment-attribute report (`isPaying`, `plan`, `mrr`, `currency`) was
    /// sent without the required HMAC signature
    /// (HTTP 422 `payment_attributes_require_signature`). Configure
    /// ``FeedbackClientConfiguration/signingSecret`` — or pass the
    /// `signingSecret` parameter — so ``FeedbackClient/updateUserAttributes(userToken:signingSecret:)``
    /// signs the report.
    case paymentAttributesRequireSignature(message: String?, requestId: String?)
    /// The app has no SDK signing secret configured in the CupThread console
    /// (HTTP 422 `sdk_signing_secret_not_configured`), so signed payment
    /// attributes cannot be accepted. Add the SDK signing secret for the app
    /// in the developer console.
    case sdkSigningSecretNotConfigured(message: String?, requestId: String?)
    /// The HMAC signature on a payment-attribute report did not verify
    /// (HTTP 401 `invalid_signature`) — the signing secret the SDK signed with
    /// does not match the one configured for the app in the developer console.
    case invalidSignature(message: String?, requestId: String?)
    /// The signature timestamp on a payment-attribute report fell outside the
    /// server's freshness window (HTTP 401 `stale_signature`) — typically
    /// device clock skew. Ensure the device clock is set correctly and let the
    /// SDK retry with a fresh signature.
    case staleSignature(message: String?, requestId: String?)
    /// The `(userToken, timestamp, signature)` signing tuple on
    /// `PUT /api/v1/public/apps/{appKey}/user` has already been used
    /// (HTTP 409 `replayed_signature`, CupThread/SaaS#1638), so this request
    /// wrote nothing. Each verified signing tuple is single-use; if this was an
    /// exact repeat of an earlier update, that earlier request applied, whereas
    /// a distinct request whose canonical fields round to the same tuple (e.g.
    /// two `mrr` values rounding to the same two decimal places within the same
    /// corrected-clock second) leaves the earlier payload's values in place.
    /// This is not an authentication or signature-validity failure and is never
    /// retried automatically. Because public `updateUserAttributes` overloads
    /// truncate the corrected clock to whole epoch seconds, wait until the
    /// corrected timestamp advances (the next second) before retrying identical
    /// attributes via
    /// ``FeedbackClient/updateUserAttributes(isPaying:plan:mrr:currency:userToken:signingSecret:)-(Bool?,_,_,_,_,_)``.
    case replayedSignature(message: String?, requestId: String?)
    /// The presented session is linked to a different end-user profile than the
    /// `userToken` addressed by `PUT /api/v1/public/apps/{appKey}/user`
    /// (HTTP 409 `user_token_identity_mismatch`, CupThread/SaaS#1599), or the
    /// profile changed ownership concurrently. Applies to both signed and
    /// unsigned writes. Recoverable: call
    /// ``FeedbackClient/linkEndUser(sessionToken:userToken:)`` with the same
    /// Clerk account and `userToken` that produced the mismatch — which rebinds
    /// the account's profile and merges any unclaimed anonymous activity in one
    /// transaction (CupThread/SaaS#1613) — then retry the attribute write for
    /// that same `(account, userToken)` cohort. If the signed-in account or
    /// `userToken` changed in the meantime, do not replay the old pending
    /// attributes; re-read and re-evaluate attributes for the current identity
    /// first. Do not retry in an unbounded loop: if the re-link itself throws
    /// ``alreadyLinked(message:requestId:)``, the profile belongs to a
    /// different account.
    case userTokenIdentityMismatch(message: String?, requestId: String?)
    /// The anonymous profile addressed by `POST /api/v1/me/link` is already
    /// confirmed to a different authenticated account (HTTP 409 `already_linked`).
    /// This is a non-retryable account conflict. Note that unclaimed anonymous
    /// install profiles no longer produce this error: they merge into the
    /// signed-in account's profile and succeed with HTTP 200 (CupThread/SaaS#1613).
    case alreadyLinked(message: String?, requestId: String?)
    /// The upload session expired before the file could be uploaded
    /// (HTTP 401 `session_expired` / `session_invalid_or_expired`). Remove
    /// and re-attach the file to create a fresh upload session and try again.
    case uploadSessionExpired(message: String?, requestId: String?)
    /// The upload session was invalid, unknown, or no longer pending
    /// (HTTP 401 `session_invalid`, HTTP 409 `session_not_pending` /
    /// `already_uploaded` / `upload_slots_exhausted`). Non-retryable for that
    /// item; remove and re-attach the file to create a fresh upload session.
    case uploadSessionInvalid(message: String?, requestId: String?)
    /// Another upload for the same session holds an in-flight claim, or this
    /// upload lost its claim lease before settling (HTTP 409 `upload_slot_busy`,
    /// CupThread/SaaS#1533/#1579). Retryable after a short backoff once the
    /// active sibling settles or its lease expires (~120 s) — distinct from the
    /// terminal ``uploadSessionInvalid(message:requestId:)`` (`already_uploaded`).
    case uploadSlotBusy(message: String?, requestId: String?)
    /// The upload server's isolate parse budget is temporarily exhausted
    /// (HTTP 503 `upload_isolate_busy`, CupThread/SaaS#1534). Retryable with
    /// backoff; honor ``retryAfter`` when provided.
    case uploadIsolateBusy(message: String?, retryAfter: TimeInterval?, requestId: String?)
    /// The server is temporarily unavailable to complete the request
    /// (HTTP 503) — for example `POST /api/v1/me/erase` when the server-side
    /// verified-email lookup fails before any mutation (CupThread/SaaS#1600),
    /// or public roadmap/changelog/write endpoints when Clerk session
    /// verification configuration is unavailable (SEC-95). Transient and
    /// retryable: honor ``retryAfter`` with backoff instead of retrying in a
    /// tight loop.
    case serviceUnavailable(message: String?, retryAfter: TimeInterval?, requestId: String?)
    /// A feedback submission referenced an attachment upload ID that was already
    /// finalized into another submission (HTTP 409 `already_finalized`).
    /// The losing request creates no duplicate submission and consumes no monthly quota.
    /// Callers must not retry with the same upload IDs; remove consumed attachments
    /// or treat the submission as already completed. `message` carries the raw server
    /// text for diagnostics; it is never shown to end users.
    case alreadyFinalized(message: String?, requestId: String?)
    /// A payment-attribute report carried a `plan` equal to one of the
    /// signature-sentinel literals `"unset"` or `"null"` and the server
    /// rejected it before signature verification (HTTP 400, field error
    /// `plan_reserved_sentinel` — issue #403). The canonical signature string
    /// renders an absent `plan` as `unset` and an explicit JSON null as
    /// `null`, so those two byte-exact literals are reserved and can never be
    /// sent as real plan names; near-miss strings (`"UNSET"`, `"unsettled"`,
    /// `"nullify"`, …) remain valid. Pick a different plan name and resubmit —
    /// this is a normal validation error and is never retried. `message`
    /// carries the raw server text for diagnostics; it is never shown to end
    /// users.
    case reservedPlanValue(message: String?, requestId: String?)
    /// An email-bearing intake call carried an address that cannot succeed:
    /// either the SDK rejected it locally as implausibly shaped before any
    /// request was sent (issue #606 — the same gate `subscribeToChangelog`
    /// applies, #419), or the server answered the residual `400 Validation
    /// failed` whose field errors name the email field the local gate
    /// deliberately leaves to the server (edge-case-but-real shapes
    /// `EmailShape` accepts and the server's Zod schema rejects). Over the
    /// 254-code-point cap only ``FeedbackClient/castVote(featureRequestId:userToken:shipNotifyEmail:turnstileToken:)``
    /// rejects the address locally with this error; `submit` answers an
    /// over-cap `reporterEmail` with ``FeedbackClientError/textTooLong``
    /// instead, because its caps gate runs first. Correct the address and
    /// retry. `field` names the offending wire field
    /// (`reporterEmail` on feedback submissions, `shipNotifyEmail` on votes)
    /// for diagnostics; `requestId` is the response's
    /// `X-Request-Id` when the rejection came from the server, `nil` when it
    /// was decided locally.
    case invalidEmailAddress(field: String, requestId: String?)
    /// A payment-attribute report tried to clear an attribute the live
    /// `EndUserAttributesInput` schema does not allow to be cleared
    /// (`isPaying` or `currency` passed `.null` — issue #573) and the SDK
    /// rejected it locally: before the canonical string was built, before
    /// any signing material was consulted, and before any network round
    /// trip. The API accepts an explicit JSON `null` for `plan` and `mrr`
    /// only, so dispatching the report could only ever end in an HTTP 400
    /// that also silently dropped every sibling write in the same PUT.
    /// Pass `.unset` to leave the attribute unchanged, or send a concrete
    /// value. `attribute` names the rejected field for diagnostics.
    case attributeNotClearable(attribute: String)
    /// The anonymous identity could not be read from the Keychain while
    /// ``FeedbackClient/eraseMyData(store:)`` resolved what to erase
    /// (issue #656): the backing store or a legacy adoption source answered
    /// with a non-`errSecItemNotFound` Security status (e.g.
    /// `errSecInteractionNotAllowed` while the device is locked before first
    /// unlock), so the real identity may still exist. Nothing was sent and
    /// nothing was deleted — the SDK refuses to erase a token the server has
    /// never seen (which would silently bypass the erasure) or to reset a
    /// store it could not read (which would permanently orphan server data).
    /// Retry once the Keychain is readable. `status` is the raw
    /// Security-framework result for diagnostics.
    case identityStorageInaccessible(status: OSStatus)
    /// A payment-attribute report carried a `plan`, `mrr`, or `currency`
    /// **value** the live `EndUserAttributesInput` schema can only reject
    /// (issue #607): either the SDK rejected it locally before any signing
    /// material was consulted or any request was sent — a `plan` outside
    /// ``UserAttributeLimits/maxPlanLength``, an `mrr` outside
    /// `0...1_000_000`, or a `currency` that is not exactly three ASCII
    /// letters (see ``UserAttributeLimits``) — or the server answered the
    /// residual `400 Validation failed` whose field errors name the
    /// attribute (an edge the local gate deliberately leaves to the
    /// server). The whole report is validated as one object server-side,
    /// so dispatching it would silently drop every sibling write in the
    /// same PUT. Correct the value and resubmit — this is a normal
    /// validation error and is never retried. `attribute` names the
    /// rejected wire field (`plan`, `mrr`, or `currency`); `message`
    /// carries the diagnostic detail (`nil` on a local rejection, the raw
    /// server text otherwise) and is never shown to end users; `requestId`
    /// is the response's `X-Request-Id` when the rejection came from the
    /// server, `nil` when it was decided locally.
    case invalidAttributeValue(attribute: String, message: String?, requestId: String?)
    /// A feedback submission referenced more attachment uploads than the
    /// live `FeedbackSubmissionInput` schema accepts (`uploadIds`
    /// `maxItems: 8` — issue #613): either the SDK rejected the draft
    /// locally, before the Turnstile token provider was consulted or any
    /// request was sent, because it forwards more than
    /// ``FeedbackSubmissionLimits/maxAttachmentCount`` upload ids; or the
    /// server answered the residual `400 Validation failed` whose field
    /// errors name `uploadIds` or `attachments` (an edge the local gate
    /// leaves to the server — a cap tightened server-side before the SDK's
    /// constant followed, or an individual id outside the item bounds).
    /// Dispatching an over-cap draft would otherwise burn a single-use
    /// challenge and strand every already-uploaded file behind a rejection
    /// that retrying cannot clear. Remove attachments until at most
    /// ``FeedbackSubmissionLimits/maxAttachmentCount`` remain and submit
    /// again — the remaining upload receipts stay valid. `message` carries
    /// the diagnostic detail (`nil` on a local rejection, the raw server
    /// text otherwise) and is never shown to end users; `requestId` is the
    /// response's `X-Request-Id` when the rejection came from the server,
    /// `nil` when it was decided locally.
    case tooManyAttachments(message: String?, requestId: String?)
    /// The SDK refused a caller-supplied value locally, before any request
    /// was built, because the server could only answer it with `400
    /// Validation failed` (issue #614): a feedback or feature-request draft
    /// whose trimmed `title` or `description` is below the server's minimum
    /// intake length (BUG-32), a comment body that is empty after trimming,
    /// a `files` array outside ``UploadSessionLimits/allowedFileCountRange``
    /// (API-28), an upload specification whose `sizeBytes` is below
    /// ``UploadSessionLimits/minFileSizeBytes`` (issue #611), a file whose
    /// on-disk size cannot be read, an implausible changelog-subscribe
    /// address (issue #620), or a blank changelog or weekly-digest
    /// unsubscribe token (issue #620). Nothing was sent — no Turnstile token
    /// was consumed and no request id exists. `field` names the offending
    /// input for diagnostics (`title`, `description`, `body`, `files`,
    /// `files[].sizeBytes`, `fileURL`, `email`, `token`); correct the named
    /// value and retry.
    case invalidInput(field: String)
    /// The SDK refused a caller-supplied end-user identity token locally,
    /// before any request was built, because the live contract types the
    /// identity as `format: uuid` on every path it was headed for (issue
    /// #617): ``FeedbackClient/submitFeatureRequest(_:userToken:turnstileToken:)``,
    /// ``FeedbackClient/castVote(featureRequestId:userToken:shipNotifyEmail:turnstileToken:)``,
    /// ``FeedbackClient/removeVote(featureRequestId:userToken:)``, and
    /// ``FeedbackClient/createUploadSession(files:userToken:turnstileToken:)``
    /// (including the ``FeedbackClient/uploadAttachment(data:filename:mimeType:userToken:turnstileToken:)``
    /// one-shots). Any other value — an internal user id, an email, a hashed
    /// id — could only be answered by the server with `400 Validation
    /// failed`, *after* a single-use Turnstile challenge had been consumed.
    /// Nothing was sent here: no Turnstile token was consumed and no request
    /// id exists. Pass a UUID string (``UserTokenStore`` mints one), and
    /// note that ``FeedbackClient/submit(_:userToken:turnstileToken:)``
    /// keeps the plain-string #493 gate — a token feedback accepts can still
    /// fail votes, proposals, and uploads unless it is a UUID.
    case invalidIdentityToken
    /// The server answered with a status the SDK does not handle. `message`
    /// carries the **unsanitized raw response body** for diagnostics (an
    /// HTML/XML gateway error page, a stack trace, …) — read it through
    /// ``responseBody`` for logs and support tickets. It is never shown to
    /// end users: `LocalizedError.errorDescription` renders localized,
    /// status-based copy instead. `requestId` is the response's
    /// `X-Request-Id` correlation id for support requests.
    case unexpectedStatus(code: Int, message: String, requestId: String?)

    /// The unsanitized server response body this error carries, when one was
    /// captured — an HTML/XML gateway error page, a stack trace, or a plain
    /// text error. Intended for logging and support tickets, never for
    /// display: every user-facing SDK surface renders
    /// `LocalizedError.errorDescription` copy, which never embeds this text.
    public var responseBody: String? {
        switch self {
        case .unexpectedStatus(_, let message, _):
            return message
        case .userProfileNotFound(let message, _):
            return message
        case .featureRequestNotFound(let message, _):
            return message
        case .invalidResponse, .unreadableUploadResponse, .invalidConfiguration,
             .authenticationRequired, .forbidden, .scanRejected, .rateLimited, .unsupportedMediaType, .payloadTooLarge,
             .uploaderIdentityRequired, .uploaderMismatch, .submissionQuotaExceeded,
             .subscriptionInactive, .dailyStorageQuotaExceeded, .turnstileRequired,
             .commentsUnavailable, .emailNotVerified, .invalidParent,
             .paymentAttributesRequireSignature, .sdkSigningSecretNotConfigured,
             .invalidSignature, .staleSignature, .replayedSignature,
             .userTokenIdentityMismatch, .alreadyLinked,
             .uploadSessionExpired, .uploadSessionInvalid, .uploadSlotBusy,
             .uploadIsolateBusy, .serviceUnavailable,
             .alreadyFinalized, .imageUploadFailed, .reservedPlanValue, .textTooLong,
             .attributeNotClearable, .invalidEmailAddress, .invalidAttributeValue, .tooManyAttachments,
             .invalidInput, .invalidIdentityToken:
            return nil
        case .identityStorageInaccessible:
            return nil
        }
    }

    /// Raw diagnostic detail returned by server-side content inspection for
    /// ``scanRejected(message:requestId:)`` (HTTP 422 `scan_rejected`),
    /// describing why the attachment was refused (e.g. malware signature or
    /// prohibited file type). Kept for logging and support; never shown in
    /// user-facing UI copy.
    public var scanDetail: String? {
        switch self {
        case .scanRejected(let message, _):
            return message
        default:
            return nil
        }
    }

    /// End-user copy for a status the SDK does not map to a typed case —
    /// localized, and free of any server-controlled text.
    private static func friendlyStatusMessage(code: Int) -> String {
        switch code {
        case 401:
            return CupThreadStrings.tr("cupthread.error.http_unauthorized")
        case 404:
            return CupThreadStrings.tr("cupthread.error.http_not_found")
        case 429:
            return CupThreadStrings.tr("cupthread.error.http_rate_limited")
        case 500...599:
            return CupThreadStrings.tr("cupthread.error.http_server_busy")
        default:
            return CupThreadStrings.tr("cupthread.error.request_failed")
        }
    }

    /// The ` (request id: …)` display suffix for typed error copy. Kept in
    /// its own helper so `errorDescription` bodies carry catalog keys only
    /// (issue #266).
    private static func requestIdSuffix(_ requestId: String?) -> String {
        guard let requestId else { return "" }
        return " (request id: \(requestId))"
    }

    /// The `X-Request-Id` correlation identifier associated with this error, if available.
    public var requestId: String? {
        switch self {
        case .scanRejected(_, let requestId):
            return requestId
        case .rateLimited(_, let requestId):
            return requestId
        case .unsupportedMediaType(_, let requestId):
            return requestId
        case .payloadTooLarge(_, let requestId):
            return requestId
        case .uploaderIdentityRequired(_, let requestId):
            return requestId
        case .uploaderMismatch(_, let requestId):
            return requestId
        case .submissionQuotaExceeded(_, let requestId):
            return requestId
        case .subscriptionInactive(_, let requestId):
            return requestId
        case .dailyStorageQuotaExceeded(_, let requestId):
            return requestId
        case .imageUploadFailed(_, let requestId):
            return requestId
        case .turnstileRequired(_, let requestId):
            return requestId
        case .forbidden(_, let requestId):
            return requestId
        case .commentsUnavailable(_, let requestId):
            return requestId
        case .invalidParent(_, let requestId):
            return requestId
        case .emailNotVerified(_, let requestId):
            return requestId
        case .paymentAttributesRequireSignature(_, let requestId):
            return requestId
        case .sdkSigningSecretNotConfigured(_, let requestId):
            return requestId
        case .invalidSignature(_, let requestId):
            return requestId
        case .staleSignature(_, let requestId):
            return requestId
        case .replayedSignature(_, let requestId):
            return requestId
        case .userTokenIdentityMismatch(_, let requestId):
            return requestId
        case .alreadyLinked(_, let requestId):
            return requestId
        case .uploadSessionExpired(_, let requestId):
            return requestId
        case .uploadSessionInvalid(_, let requestId):
            return requestId
        case .uploadSlotBusy(_, let requestId):
            return requestId
        case .uploadIsolateBusy(_, _, let requestId):
            return requestId
        case .serviceUnavailable(_, _, let requestId):
            return requestId
        case .alreadyFinalized(_, let requestId):
            return requestId
        case .reservedPlanValue(_, let requestId):
            return requestId
        case .invalidEmailAddress(_, let requestId):
            return requestId
        case .invalidAttributeValue(_, _, let requestId):
            return requestId
        case .tooManyAttachments(_, let requestId):
            return requestId
        case .featureRequestNotFound(_, let requestId):
            return requestId
        case .userProfileNotFound(_, let requestId):
            return requestId
        case .unexpectedStatus(_, _, let requestId):
            return requestId
        case .invalidResponse, .unreadableUploadResponse, .invalidConfiguration,
             .authenticationRequired, .textTooLong, .attributeNotClearable, .invalidInput,
             .invalidIdentityToken:
            return nil
        case .identityStorageInaccessible:
            // Rejected locally, so there is no request id to quote.
            return nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return CupThreadStrings.tr("cupthread.error.invalid_response")
        case .unreadableUploadResponse:
            return CupThreadStrings.tr("cupthread.error.unreadable_upload_response")
        case .invalidConfiguration:
            // Rejected locally before dispatch, so there is no request id to quote.
            return CupThreadStrings.tr("cupthread.error.invalid_configuration")
        case .authenticationRequired:
            return CupThreadStrings.tr("cupthread.error.auth_required")
        case .forbidden(_, let requestId):
            // Raw server body stays off the user-facing copy (#30); callers
            // can read the associated `message` programmatically.
            return CupThreadStrings.tr("cupthread.error.forbidden") + Self.requestIdSuffix(requestId)
        case .turnstileRequired(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.turnstile_required") + Self.requestIdSuffix(requestId)
        case .scanRejected(_, let requestId):
            // Raw server scan detail stays off user-facing copy (#30, #154); callers
            // can read the associated detail via `scanDetail` or pattern matching.
            return CupThreadStrings.tr("cupthread.error.scan_rejected") + Self.requestIdSuffix(requestId)
        case .rateLimited(_, let requestId):
            // Same copy as `.unexpectedStatus(code: 429)` so one rate-limit
            // condition reads identically on every surface (issue #266).
            return CupThreadStrings.tr("cupthread.error.http_rate_limited") + Self.requestIdSuffix(requestId)
        case .unsupportedMediaType(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.unsupported_media") + Self.requestIdSuffix(requestId)
        case .payloadTooLarge(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.payload_too_large") + Self.requestIdSuffix(requestId)
        case .textTooLong:
            // Rejected client-side, so there is no request id to quote.
            return CupThreadStrings.tr("cupthread.error.text_too_long")
        case .attributeNotClearable:
            // Rejected client-side, so there is no request id to quote.
            return CupThreadStrings.tr("cupthread.error.attribute_not_clearable")
        case .identityStorageInaccessible:
            // Rejected client-side, so there is no request id to quote.
            return CupThreadStrings.tr("cupthread.error.identity_storage_inaccessible")
        case .uploaderIdentityRequired(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.uploader_identity_required") + Self.requestIdSuffix(requestId)
        case .uploaderMismatch(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.uploader_mismatch") + Self.requestIdSuffix(requestId)
        case .submissionQuotaExceeded(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.quota_exceeded") + Self.requestIdSuffix(requestId)
        case .subscriptionInactive(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.subscription_inactive") + Self.requestIdSuffix(requestId)
        case .dailyStorageQuotaExceeded(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.daily_storage_quota_exceeded") + Self.requestIdSuffix(requestId)
        case .imageUploadFailed(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.image_upload_failed") + Self.requestIdSuffix(requestId)
        case .userProfileNotFound(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.profile_not_found") + Self.requestIdSuffix(requestId)
        case .featureRequestNotFound(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.http_not_found") + Self.requestIdSuffix(requestId)
        case .commentsUnavailable(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.comments_unavailable") + Self.requestIdSuffix(requestId)
        case .invalidParent(_, let requestId):
            // Raw server body stays off the user-facing copy (#30); callers
            // can read the associated `message` programmatically.
            return CupThreadStrings.tr("cupthread.comments.invalid_parent") + Self.requestIdSuffix(requestId)
        case .emailNotVerified(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.email_not_verified") + Self.requestIdSuffix(requestId)
        case .paymentAttributesRequireSignature(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.signature_required") + Self.requestIdSuffix(requestId)
        case .sdkSigningSecretNotConfigured(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.signing_secret_not_configured") + Self.requestIdSuffix(requestId)
        case .invalidSignature(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.invalid_signature") + Self.requestIdSuffix(requestId)
        case .staleSignature(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.stale_signature") + Self.requestIdSuffix(requestId)
        case .replayedSignature(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.replayed_signature") + Self.requestIdSuffix(requestId)
        case .userTokenIdentityMismatch(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.user_token_identity_mismatch") + Self.requestIdSuffix(requestId)
        case .alreadyLinked(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.already_linked") + Self.requestIdSuffix(requestId)
        case .uploadSessionExpired(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.upload_session_expired") + Self.requestIdSuffix(requestId)
        case .uploadSessionInvalid(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.upload_session_invalid") + Self.requestIdSuffix(requestId)
        case .uploadSlotBusy(_, let requestId):
            return CupThreadStrings.tr("cupthread.error.upload_slot_busy") + Self.requestIdSuffix(requestId)
        case .uploadIsolateBusy(_, _, let requestId):
            return CupThreadStrings.tr("cupthread.error.upload_isolate_busy") + Self.requestIdSuffix(requestId)
        case .serviceUnavailable(_, _, let requestId):
            // Same copy as `.unexpectedStatus(code: 503)` so transient
            // server-unavailability errors read identically across surfaces.
            return CupThreadStrings.tr("cupthread.error.http_server_busy") + Self.requestIdSuffix(requestId)
        case .alreadyFinalized(_, let requestId):
            // Raw server body stays off the user-facing copy (#257); callers
            // can read the associated `message` programmatically.
            return CupThreadStrings.tr("cupthread.error.already_finalized") + Self.requestIdSuffix(requestId)
        case .reservedPlanValue(_, let requestId):
            // Raw server body stays off the user-facing copy (#30); callers
            // can read the associated `message` programmatically.
            return CupThreadStrings.tr("cupthread.error.reserved_plan_value") + Self.requestIdSuffix(requestId)
        case .invalidEmailAddress(_, let requestId):
            // The local rejection has no request id to quote; the server's
            // residual field-error 400 quotes the response's id.
            return CupThreadStrings.tr("cupthread.error.email_invalid") + Self.requestIdSuffix(requestId)
        case .invalidAttributeValue(_, _, let requestId):
            // The local rejection has no request id to quote; the server's
            // residual field-error 400 quotes the response's id. Raw server
            // text stays off user-facing copy (#30); callers can read the
            // associated `message` programmatically.
            return CupThreadStrings.tr("cupthread.error.attribute_invalid") + Self.requestIdSuffix(requestId)
        case .tooManyAttachments(_, let requestId):
            // The local rejection has no request id to quote; the server's
            // residual field-error 400 quotes the response's id. Raw server
            // text stays off user-facing copy (#30); callers can read the
            // associated `message` programmatically.
            return CupThreadStrings.tr("cupthread.error.too_many_attachments") + Self.requestIdSuffix(requestId)
        case .invalidInput:
            // Rejected client-side, so there is no request id to quote. The
            // offending `field` is host-side diagnostics, not end-user copy.
            return CupThreadStrings.tr("cupthread.error.invalid_input")
        case .invalidIdentityToken:
            // Rejected client-side, so there is no request id to quote. The
            // UUID requirement is host-side configuration, not end-user copy.
            return CupThreadStrings.tr("cupthread.error.invalid_identity_token")
        case .unexpectedStatus(let code, _, let requestId):
            // The raw body stays on the case for diagnostics (`responseBody`);
            // only localized status copy is shown to users (#30).
            return Self.friendlyStatusMessage(code: code) + Self.requestIdSuffix(requestId)
        }
    }
}

public extension FeedbackClientError {
    /// Convenience constructor for ``scanRejected(message:requestId:)`` with no request id.
    static func scanRejected(message: String) -> FeedbackClientError {
        .scanRejected(message: message, requestId: nil)
    }

    /// Convenience constructor for ``rateLimited(message:requestId:)`` with no request id.
    static func rateLimited(message: String? = nil) -> FeedbackClientError {
        .rateLimited(message: message, requestId: nil)
    }

    /// Convenience constructor for ``unsupportedMediaType(message:requestId:)`` with no request id.
    static func unsupportedMediaType(message: String? = nil) -> FeedbackClientError {
        .unsupportedMediaType(message: message, requestId: nil)
    }

    /// Convenience constructor for ``payloadTooLarge(message:requestId:)`` with no request id.
    static func payloadTooLarge(message: String? = nil) -> FeedbackClientError {
        .payloadTooLarge(message: message, requestId: nil)
    }

    /// Convenience constructor for ``uploaderIdentityRequired(message:requestId:)`` with no request id.
    static func uploaderIdentityRequired(message: String? = nil) -> FeedbackClientError {
        .uploaderIdentityRequired(message: message, requestId: nil)
    }

    /// Convenience constructor for ``uploaderMismatch(message:requestId:)`` with no request id.
    static func uploaderMismatch(message: String? = nil) -> FeedbackClientError {
        .uploaderMismatch(message: message, requestId: nil)
    }

    /// Convenience constructor for ``submissionQuotaExceeded(message:requestId:)`` with no request id.
    static func submissionQuotaExceeded(message: String? = nil) -> FeedbackClientError {
        .submissionQuotaExceeded(message: message, requestId: nil)
    }

    /// Convenience constructor for ``subscriptionInactive(message:requestId:)`` with no request id.
    static func subscriptionInactive(message: String? = nil) -> FeedbackClientError {
        .subscriptionInactive(message: message, requestId: nil)
    }

    /// Convenience constructor for ``dailyStorageQuotaExceeded(message:requestId:)`` with no request id.
    static func dailyStorageQuotaExceeded(message: String? = nil) -> FeedbackClientError {
        .dailyStorageQuotaExceeded(message: message, requestId: nil)
    }

    /// Convenience constructor for ``imageUploadFailed(message:requestId:)`` with no request id.
    static func imageUploadFailed(message: String? = nil) -> FeedbackClientError {
        .imageUploadFailed(message: message, requestId: nil)
    }

    /// Convenience constructor for ``forbidden(message:requestId:)`` with no request id.
    static func forbidden(message: String? = nil) -> FeedbackClientError {
        .forbidden(message: message, requestId: nil)
    }

    /// Convenience constructor for ``turnstileRequired(message:requestId:)`` with no details.
    static func turnstileRequired() -> FeedbackClientError {
        .turnstileRequired(message: nil, requestId: nil)
    }

    /// Convenience constructor for ``commentsUnavailable(message:requestId:)`` with no request id.
    static func commentsUnavailable(message: String? = nil) -> FeedbackClientError {
        .commentsUnavailable(message: message, requestId: nil)
    }

    /// Convenience constructor for ``userProfileNotFound(message:requestId:)`` with no request id.
    static func userProfileNotFound(message: String? = nil) -> FeedbackClientError {
        .userProfileNotFound(message: message, requestId: nil)
    }

    /// Convenience constructor for ``invalidParent(message:requestId:)`` with no request id.
    static func invalidParent(message: String? = nil) -> FeedbackClientError {
        .invalidParent(message: message, requestId: nil)
    }

    /// Convenience constructor for ``emailNotVerified(message:requestId:)`` with no request id.
    static func emailNotVerified(message: String? = nil) -> FeedbackClientError {
        .emailNotVerified(message: message, requestId: nil)
    }

    /// Convenience constructor for ``paymentAttributesRequireSignature(message:requestId:)`` with no request id.
    static func paymentAttributesRequireSignature(message: String? = nil) -> FeedbackClientError {
        .paymentAttributesRequireSignature(message: message, requestId: nil)
    }

    /// Convenience constructor for ``sdkSigningSecretNotConfigured(message:requestId:)`` with no request id.
    static func sdkSigningSecretNotConfigured(message: String? = nil) -> FeedbackClientError {
        .sdkSigningSecretNotConfigured(message: message, requestId: nil)
    }

    /// Convenience constructor for ``invalidSignature(message:requestId:)`` with no request id.
    static func invalidSignature(message: String? = nil) -> FeedbackClientError {
        .invalidSignature(message: message, requestId: nil)
    }

    /// Convenience constructor for ``staleSignature(message:requestId:)`` with no request id.
    static func staleSignature(message: String? = nil) -> FeedbackClientError {
        .staleSignature(message: message, requestId: nil)
    }

    /// Convenience constructor for ``uploadSessionExpired(message:requestId:)`` with no request id.
    static func uploadSessionExpired(message: String? = nil) -> FeedbackClientError {
        .uploadSessionExpired(message: message, requestId: nil)
    }

    /// Convenience constructor for ``uploadSessionInvalid(message:requestId:)`` with no request id.
    static func uploadSessionInvalid(message: String? = nil) -> FeedbackClientError {
        .uploadSessionInvalid(message: message, requestId: nil)
    }

    /// Convenience constructor for ``alreadyFinalized(message:requestId:)`` with no request id.
    static func alreadyFinalized(message: String? = nil) -> FeedbackClientError {
        .alreadyFinalized(message: message, requestId: nil)
    }

    /// Convenience constructor for ``reservedPlanValue(message:requestId:)`` with no request id.
    static func reservedPlanValue(message: String? = nil) -> FeedbackClientError {
        .reservedPlanValue(message: message, requestId: nil)
    }

    /// Convenience constructor for ``invalidEmailAddress(field:requestId:)``
    /// rejected locally, before any request was sent.
    static func invalidEmailAddress(field: String) -> FeedbackClientError {
        .invalidEmailAddress(field: field, requestId: nil)
    }

    /// Convenience constructor for
    /// ``invalidAttributeValue(attribute:message:requestId:)`` rejected
    /// locally, before any request was sent.
    static func invalidAttributeValue(attribute: String, message: String?) -> FeedbackClientError {
        .invalidAttributeValue(attribute: attribute, message: message, requestId: nil)
    }

    /// The server-advised retry delay in seconds parsed from the response's
    /// `Retry-After` header, when this error carries one (``serviceUnavailable(message:retryAfter:requestId:)``
    /// and ``uploadIsolateBusy(message:retryAfter:requestId:)``). Honor this
    /// delay with backoff rather than retrying in a tight loop.
    var retryAfter: TimeInterval? {
        switch self {
        case .uploadIsolateBusy(_, let retryAfter, _),
             .serviceUnavailable(_, let retryAfter, _):
            return retryAfter
        default:
            return nil
        }
    }

    /// Convenience constructor for ``replayedSignature(message:requestId:)`` with no request id.
    static func replayedSignature(message: String? = nil) -> FeedbackClientError {
        .replayedSignature(message: message, requestId: nil)
    }

    /// Convenience constructor for ``userTokenIdentityMismatch(message:requestId:)`` with no request id.
    static func userTokenIdentityMismatch(message: String? = nil) -> FeedbackClientError {
        .userTokenIdentityMismatch(message: message, requestId: nil)
    }

    /// Convenience constructor for ``alreadyLinked(message:requestId:)`` with no request id.
    static func alreadyLinked(message: String? = nil) -> FeedbackClientError {
        .alreadyLinked(message: message, requestId: nil)
    }

    /// Convenience constructor for ``uploadSlotBusy(message:requestId:)`` with no request id.
    static func uploadSlotBusy(message: String? = nil) -> FeedbackClientError {
        .uploadSlotBusy(message: message, requestId: nil)
    }

    /// Convenience constructor for ``uploadIsolateBusy(message:retryAfter:requestId:)`` with no request id.
    static func uploadIsolateBusy(
        message: String? = nil,
        retryAfter: TimeInterval? = nil
    ) -> FeedbackClientError {
        .uploadIsolateBusy(message: message, retryAfter: retryAfter, requestId: nil)
    }

    /// Convenience constructor for ``serviceUnavailable(message:retryAfter:requestId:)`` with no request id.
    static func serviceUnavailable(
        message: String? = nil,
        retryAfter: TimeInterval? = nil
    ) -> FeedbackClientError {
        .serviceUnavailable(message: message, retryAfter: retryAfter, requestId: nil)
    }

    /// Convenience constructor for ``tooManyAttachments(message:requestId:)``
    /// rejected locally, before any request was sent.
    static func tooManyAttachments() -> FeedbackClientError {
        .tooManyAttachments(message: nil, requestId: nil)
    }
}
