import Foundation

// Extracted from ClientSupport.swift so the response plumbing and the
// envelope→typed-error mapping each stay under the file-size budget.

extension FeedbackClient {
    /// Maps the API's code-qualified failure envelopes to typed errors
    /// (each pair of status and machine-readable `code` maps to exactly one
    /// case). Returns `nil` for envelopes without a known pairing, leaving
    /// the mapping to the caller.
    static func typedError(
        statusCode: Int,
        code: String?,
        envelopeMessage: String?,
        fieldErrors: [String: [String]]? = nil,
        retryAfter: TimeInterval? = nil,
        requestId: String?
    ) -> FeedbackClientError? {
        switch (statusCode, code) {
        case (401, "authentication_required"):
            // Signed-in-only action (restricted changelog, comment creation):
            // every endpoint maps this envelope to the same typed error.
            return .authenticationRequired
        case (422, "scan_rejected"):
            // An uploadId referenced by the submission failed the
            // server-side content inspection (PRIV-02 media policy).
            return .scanRejected(message: envelopeMessage ?? "", requestId: requestId)
        case (403, let turnstileCode) where isTurnstileRejection(code: turnstileCode, message: envelopeMessage):
            // The Turnstile human-verification gate (#53): every guarded
            // handler carries a machine-readable code since SaaS #1052, and
            // pre-#1052 intake bodies still match on the human message.
            return .turnstileRequired(message: envelopeMessage, requestId: requestId)
        case (403, "turnstile_not_configured"):
            // The deployment enforces Turnstile without a configured secret
            // (SaaS #1052): no client-minted token can pass, so this surfaces
            // as a server-side failure instead of sign-in guidance or a
            // challenge the user cannot solve.
            return .unexpectedStatus(code: statusCode, message: envelopeMessage ?? "", requestId: requestId)
        case (400, _):
            return badRequestTypedError(
                code: code,
                envelopeMessage: envelopeMessage,
                fieldErrors: fieldErrors,
                requestId: requestId
            )
        case (403, "email_not_verified"):
            return .emailNotVerified(message: envelopeMessage, requestId: requestId)
        case (500, "image_upload_failed"):
            // Unexpected storage failure behind an upload intake (issue #401):
            // the body is stable and provider-agnostic — R2/Cloudflare Images/D1
            // detail is logged server-side only — so hosts can match the typed
            // case for retry UX instead of falling through to `.unexpectedStatus`.
            return .imageUploadFailed(message: envelopeMessage, requestId: requestId)
        default:
            return conflictTypedError(
                statusCode: statusCode,
                code: code,
                envelopeMessage: envelopeMessage,
                requestId: requestId
            ) ?? uploadSessionLifecycleTypedError(
                statusCode: statusCode,
                code: code,
                envelopeMessage: envelopeMessage,
                retryAfter: retryAfter,
                requestId: requestId
            ) ?? quotaTypedError(
                statusCode: statusCode,
                code: code,
                envelopeMessage: envelopeMessage,
                requestId: requestId
            ) ?? signatureTypedError(
                statusCode: statusCode,
                code: code,
                envelopeMessage: envelopeMessage,
                requestId: requestId
            )
        }
    }

    /// Maps non-upload HTTP 409 conflict envelopes (`already_finalized`,
    /// `user_token_identity_mismatch`, `already_linked`) to typed errors.
    private static func conflictTypedError(
        statusCode: Int,
        code: String?,
        envelopeMessage: String?,
        requestId: String?
    ) -> FeedbackClientError? {
        switch (statusCode, code) {
        case (409, "already_finalized"):
            return .alreadyFinalized(message: envelopeMessage, requestId: requestId)
        case (409, "user_token_identity_mismatch"):
            return .userTokenIdentityMismatch(message: envelopeMessage, requestId: requestId)
        case (409, "already_linked"):
            return .alreadyLinked(message: envelopeMessage, requestId: requestId)
        default:
            return nil
        }
    }

    /// Maps the `PUT /api/v1/public/apps/{appKey}/user` attribute field
    /// errors (`plan`, `mrr`, `currency`) to the value-bounds typed error
    /// (issue #607). Only that endpoint carries these fields, so the
    /// mapping cannot misfire on another endpoint's 400. Returns `nil`
    /// when none of the three fields is named.
    private static func attributeValueTypedError(
        fieldErrors: [String: [String]]?,
        envelopeMessage: String?,
        requestId: String?
    ) -> FeedbackClientError? {
        for attribute in ["plan", "mrr", "currency"] where fieldErrors?[attribute] != nil {
            return .invalidAttributeValue(attribute: attribute, message: envelopeMessage, requestId: requestId)
        }
        return nil
    }

    /// Maps the `POST /api/v1/feedback` attachment-reference field errors
    /// (`uploadIds`, and the legacy `attachments` array) to the
    /// attachment-count typed error (issue #613). Only that endpoint's input
    /// schema carries these fields, so the mapping cannot misfire on another
    /// endpoint's 400. Returns `nil` when neither field is named.
    private static func attachmentReferenceTypedError(
        fieldErrors: [String: [String]]?,
        envelopeMessage: String?,
        requestId: String?
    ) -> FeedbackClientError? {
        guard fieldErrors?["uploadIds"] != nil || fieldErrors?["attachments"] != nil else { return nil }
        return .tooManyAttachments(message: envelopeMessage, requestId: requestId)
    }

    /// Maps status 400 failure envelopes to typed errors (uploader identity/mismatch,
    /// invalid parent comment, disallowed MIME / executable extension, the
    /// reserved-plan-sentinel and attribute-value field errors of
    /// `PUT /api/v1/public/apps/{appKey}/user`, and the email and
    /// attachment-reference field errors of the intake endpoints).
    private static func badRequestTypedError(
        code: String?,
        envelopeMessage: String?,
        fieldErrors: [String: [String]]?,
        requestId: String?
    ) -> FeedbackClientError? {
        // The DATA-03 sentinel reservation (#403, SaaS PR #794): the canonical
        // string renders an absent `plan` as `unset` and an explicit JSON null
        // as `null`, so a developer-supplied plan equal to either literal would
        // be byte-indistinguishable from "leave unchanged" / "clear" inside the
        // signed payload — the server now reserves both and rejects the report
        // before signature verification. Byte-exact: `"UNSET"`, `"Unset"`,
        // `"unsettled"`, `"nullify"`, … stay valid plan names.
        if fieldErrors?["plan"]?.contains("plan_reserved_sentinel") == true {
            return .reservedPlanValue(message: envelopeMessage, requestId: requestId)
        }
        // Email fields the local shape gate (#606) deliberately lets through:
        // edge-case-but-real addresses `EmailShape` accepts and the server's
        // Zod schema rejects answer `400 Validation failed` naming the field —
        // surface the same typed error the local gate throws (with the
        // response's request id) instead of generic unexpected-status copy.
        // Only the feedback and vote endpoints carry these fields, so the
        // mapping cannot misfire on any other endpoint's 400.
        if fieldErrors?["reporterEmail"] != nil {
            return .invalidEmailAddress(field: "reporterEmail", requestId: requestId)
        }
        if fieldErrors?["shipNotifyEmail"] != nil {
            return .invalidEmailAddress(field: "shipNotifyEmail", requestId: requestId)
        }
        // Attachment references the local count gate (#613) leaves to the
        // server — a cap tightened server-side before the SDK's constant
        // followed (the parity tripwire catches that in CI, not in shipped
        // hosts), or an individual `uploadId` outside the item bounds —
        // answer `400 Validation failed` naming `uploadIds` (or the legacy
        // `attachments` array). Surface the same typed error the local gate
        // throws, with the response's request id, instead of generic
        // unexpected-status copy.
        if let attachmentReferenceError = attachmentReferenceTypedError(
            fieldErrors: fieldErrors,
            envelopeMessage: envelopeMessage,
            requestId: requestId
        ) {
            return attachmentReferenceError
        }
        // Attribute values the local bounds gate (#607) deliberately lets
        // through (e.g. astral-plane plan names the code-point gate accepts
        // and the server's UTF-16-length validation rejects) surface as the
        // same typed error the local gate throws — with the response's
        // request id — instead of generic unexpected-status copy. The
        // `plan_reserved_sentinel` check above stays first: it is also a
        // `plan` field error.
        if let attributeValueError = attributeValueTypedError(
            fieldErrors: fieldErrors,
            envelopeMessage: envelopeMessage,
            requestId: requestId
        ) {
            return attributeValueError
        }
        switch code {
        case "uploader_identity_required":
            return .uploaderIdentityRequired(message: envelopeMessage, requestId: requestId)
        case "uploader_mismatch":
            return .uploaderMismatch(message: envelopeMessage, requestId: requestId)
        case "invalid_parent":
            return .invalidParent(message: envelopeMessage, requestId: requestId)
        case "unsupported_mime_type", "executable_extension_prohibited":
            return .unsupportedMediaType(message: envelopeMessage, requestId: requestId)
        default:
            return nil
        }
    }

    /// Maps workspace quota and subscription metering envelopes (API-12, #112).
    private static func quotaTypedError(
        statusCode: Int,
        code: String?,
        envelopeMessage: String?,
        requestId: String?
    ) -> FeedbackClientError? {
        switch (statusCode, code) {
        case (402, "tier_limit_submissions"):
            return .submissionQuotaExceeded(message: envelopeMessage, requestId: requestId)
        case (402, "subscription_inactive"):
            return .subscriptionInactive(message: envelopeMessage, requestId: requestId)
        case (429, "daily_storage_quota_exceeded"):
            return .dailyStorageQuotaExceeded(message: envelopeMessage, requestId: requestId)
        default:
            return nil
        }
    }

    /// Maps the payment-attribute signature failure envelopes on
    /// `PUT /api/v1/public/apps/{appKey}/user` (issue #238): each pairing
    /// gets a typed case so hosts can switch on the machine code and never
    /// see the signed-in `401` copy for a signing problem. Returns `nil`
    /// for anything else, leaving the mapping to the caller.
    private static func signatureTypedError(
        statusCode: Int,
        code: String?,
        envelopeMessage: String?,
        requestId: String?
    ) -> FeedbackClientError? {
        switch (statusCode, code) {
        case (422, "payment_attributes_require_signature"):
            return .paymentAttributesRequireSignature(message: envelopeMessage, requestId: requestId)
        case (422, "sdk_signing_secret_not_configured"):
            return .sdkSigningSecretNotConfigured(message: envelopeMessage, requestId: requestId)
        case (401, "invalid_signature"):
            return .invalidSignature(message: envelopeMessage, requestId: requestId)
        case (401, "stale_signature"):
            return .staleSignature(message: envelopeMessage, requestId: requestId)
        case (409, "replayed_signature"):
            // Single-use signing tuple (SaaS #1638): tuple already used, writes
            // nothing; caller must wait for the corrected timestamp to advance
            // and re-sign if another write is needed.
            return .replayedSignature(message: envelopeMessage, requestId: requestId)
        default:
            return nil
        }
    }

    /// Validates a required caller-supplied `userToken`: trims surrounding
    /// whitespace and rejects blank or newline-bearing values with
    /// ``FeedbackClientError/authenticationRequired`` (SEC-30, #422, #493, #497).
    func validatedUserToken(_ token: String) throws -> String {
        guard let trimmed = token.nilIfEmpty,
              !trimmed.contains(where: \.isNewline) else {
            throw FeedbackClientError.authenticationRequired
        }
        return trimmed
    }

    /// Validates an optional caller-supplied `userToken`: preserves `nil`
    /// (allowing anonymous calls or store-backed fallback), while trimming a
    /// non-nil value and rejecting blank or newline-bearing strings with
    /// ``FeedbackClientError/authenticationRequired`` so a malformed identity
    /// is never silently dropped or replaced with the store token (SEC-30, #497).
    func validatedUserToken(_ token: String?) throws -> String? {
        guard let token else { return nil }
        return try validatedUserToken(token)
    }

    /// Validates a required caller-supplied `userToken` for the paths whose
    /// live contract types the identity as `format: uuid` (issue #617):
    /// layers ``UserIdentityGrammar`` after ``validatedUserToken(_:)``'s
    /// blank/newline gate — so `.authenticationRequired` semantics are
    /// unchanged — and rejects any other value with
    /// ``FeedbackClientError/invalidIdentityToken`` before a single-use
    /// Turnstile challenge is consumed or any request is built. The store
    /// fallback (`resolvedIdentity`) never reaches this gate unvalidated:
    /// ``UserTokenStore`` only mints UUIDs.
    func validatedIdentityToken(_ token: String) throws -> String {
        let trimmed = try validatedUserToken(token)
        guard UserIdentityGrammar.isValid(trimmed) else {
            throw FeedbackClientError.invalidIdentityToken
        }
        return trimmed
    }

    /// Validates an optional caller-supplied `userToken` for the uuid-typed
    /// paths: preserves `nil` (allowing the store-backed fallback), and runs
    /// the non-optional uuid gate on any present value (issue #617).
    func validatedIdentityToken(_ token: String?) throws -> String? {
        guard let token else { return nil }
        return try validatedIdentityToken(token)
    }

    /// Resolves an anonymous identity for requests that require one.
    /// Falls back to this client's app-key-scoped token store when the caller
    /// did not pass one, or when the supplied token contains newline characters,
    /// so identities never bleed across app keys and header injection is prevented.
    func resolvedIdentity(_ userToken: String?) -> String? {
        if let token = userToken?.nilIfEmpty, !token.contains(where: \.isNewline) {
            return token
        }
        return tokenStore.token
    }

    /// Resolves the identity to send on feedback submissions.
    ///
    /// When `userToken` is `nil` (or contains newline characters) and the submission
    /// contains attachments with upload IDs, falls back to this client's app-key-scoped
    /// store so the submitter matches the uploader identity.
    /// When there are no attachments and `userToken` is `nil` or invalid, the header is omitted.
    func resolvedSubmitUserToken(_ userToken: String?, hasAttachments: Bool) -> String? {
        if let token = userToken?.nilIfEmpty, !token.contains(where: \.isNewline) {
            return token
        }
        return hasAttachments ? resolvedIdentity(userToken) : nil
    }

    /// Sets the `X-User-Token` header when a valid single-line token is present.
    func applyUserToken(_ userToken: String?, to request: inout URLRequest) {
        if let userToken = userToken?.nilIfEmpty, !userToken.contains(where: \.isNewline) {
            request.setValue(userToken, forHTTPHeaderField: "X-User-Token")
        }
    }
}
