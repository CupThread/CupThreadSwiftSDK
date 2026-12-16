import Foundation

// MARK: - Private payload types

private struct FeatureRequestSubmitPayload: Encodable, Sendable {
    let appKey: String
    let title: String
    let description: String
    let requesterName: String?
    let requesterToken: String
    let turnstileToken: String?
}

// MARK: - FeedbackClient extension

extension FeedbackClient {

    /// The largest page size `GET /api/v1/feature-requests` accepts; the
    /// gateway rejects requests outside the documented 1...200 range (#422).
    private static let featureRequestsMaxPageSize = 200

    /// Fetches the feature requests list for the configured app.
    ///
    /// Results include each request's vote count and whether the current user
    /// already voted (`hasVoted`), which is why the call requires a
    /// `userToken`. The token is sent as the `X-User-Token` header — passing
    /// it in the URL query string is deprecated by the API to keep tokens out
    /// of access logs and referrers. When configured with an authentication
    /// provider, the signed-in user's bearer token is attached as
    /// `Authorization: Bearer …` so listing and searching succeed when
    /// `allowAnonymousRoadmap = false`.
    /// - Parameters:
    ///   - userToken: A stable UUID string identifying this user (for own pending requests and vote state).
    ///     Blank or whitespace-only values throw
    ///     ``FeedbackClientError/authenticationRequired`` before any network
    ///     round trip — otherwise the header would be silently dropped and
    ///     every `hasVoted`/`isOwnRequest` would read `false`.
    ///   - limit: Maximum number of results to return. The server accepts
    ///     1...200 (default 50); values outside that range are clamped to it.
    ///   - offset: Pagination offset. Negative values are clamped to 0.
    ///   - versionId: Optional version filter (see `fetchVersions()`).
    ///     Blank or whitespace-only values are dropped.
    ///   - query: Optional server-side search over title and description
    ///     (rate-limited per IP and briefly cached by the backend).
    ///     Blank or whitespace-only values are dropped; surrounding
    ///     whitespace is trimmed. Terms longer than
    ///     ``FeatureRequestSearchLimits/maxQueryLength`` code points are
    ///     truncated to that bound (#610, whole grapheme clusters kept and
    ///     counted per the #578 convention) — the live contract's
    ///     `maxLength: 120` would otherwise answer every such request with a
    ///     rejection after an admission slot was already spent, so the term
    ///     the SDK actually sends is capped here the same way `limit` and
    ///     `offset` are clamped above.
    ///   - cursor: Opaque keyset cursor from a previous page's
    ///     ``ListFeatureRequestsResult/nextCursor`` — the cheaper way to page
    ///     deeply; takes the place of large `offset` values.
    ///     Blank or whitespace-only values are dropped.
    /// - Returns: The matching requests, the unpaginated `total`, and cursor
    ///   paging fields.
    /// - Throws: ``FeedbackClientError/authenticationRequired`` when
    ///   `userToken` is blank or whitespace-only (rejected locally, before
    ///   any network round trip), when anonymous access is disabled for the
    ///   app (HTTP 401), or when a presented Clerk session belongs to a banned,
    ///   locked, or deleted account (SEC-94 — discard a stored Clerk session
    ///   only when this request actually presented that session and your Clerk
    ///   integration confirms it was rejected; if no bearer was attached or the
    ///   session changed, treat as signed-out/retry rather than clearing state),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   when the API cannot verify a presented Clerk session because server-side
    ///   authentication configuration is unavailable (HTTP 503, SEC-95 — honor
    ///   ``FeedbackClientError/retryAfter`` with backoff),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` — no current
    ///   server state answers it on this operation; the generic permission
    ///   mapping is kept for deploy skew (pre-convention servers answered a
    ///   non-Turnstile 403 for a disabled app),
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   with status 404 when the `appKey` is unknown or the app has public
    ///   feature requests disabled — the API answers both identically with
    ///   the `"App not found"` envelope (existence hiding: callers treat 404
    ///   as "not available here" without distinguishing the two, SaaS#1171) —
    ///   or ``FeedbackClientError/invalidResponse``.
    public func fetchFeatureRequests(
        userToken: String,
        limit: Int = 50,
        offset: Int = 0,
        versionId: String? = nil,
        query: String? = nil,
        cursor: String? = nil
    ) async throws -> ListFeatureRequestsResult {
        // A blank or newline-bearing token would be silently dropped by
        // applyUserToken, so the request would go out anonymous and every
        // `hasVoted`/`isOwnRequest` would read `false` — fail fast instead of
        // returning silent falsehoods (#422, #497).
        let identityToken = try validatedUserToken(userToken)
        let base = configuration.baseURL.appending(path: "/api/v1/feature-requests")
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: true) else {
            throw FeedbackClientError.invalidResponse
        }
        // The gateway rejects page sizes outside 1...200 with 400, so clamp
        // here instead of letting invalid values reach it (#422).
        let effectiveLimit = min(max(1, limit), Self.featureRequestsMaxPageSize)
        var queryItems = [
            URLQueryItem(name: "appKey", value: configuration.appKey),
            URLQueryItem(name: "limit", value: String(effectiveLimit)),
            URLQueryItem(name: "offset", value: String(max(0, offset)))
        ]
        if let versionId = versionId?.nilIfEmpty {
            queryItems.append(URLQueryItem(name: "versionId", value: versionId))
        }
        if let query = FeatureRequestSearchLimits.sanitizedQuery(query) {
            queryItems.append(URLQueryItem(name: "q", value: query))
        }
        if let cursor = cursor?.nilIfEmpty {
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        }
        components.setQueryItemsEncodingPlus(queryItems)
        guard let url = components.url else {
            throw FeedbackClientError.invalidResponse
        }

        var request = URLRequest(url: url)
        try applyCorrelationHeaders(userToken: identityToken, requestID: nextRequestID(), to: &request)
        await applyBearerToken(to: &request)

        let (data, response) = try await session.data(for: request, delegate: SameOriginRedirectLimiter())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        try validateResponse(httpResponse, data: data, accepted: [200], mapsPermissionErrors: true)
        return try decodeSuccess(ListFeatureRequestsResult.self, from: data)
    }

    /// Fetches a single feature request by its id (`GET /api/v1/feature-requests/{id}`).
    ///
    /// Deep links, notification routing, and share links can fetch an individual
    /// request directly rather than paging the entire board listing.
    ///
    /// When `userToken` is provided, the returned request includes personalized
    /// vote state (``FeatureRequestItem/hasVoted``) and ownership
    /// (``FeatureRequestItem/isOwnRequest``). When omitted or `nil`, both fields
    /// are `false`. When the client is configured with an authentication provider,
    /// the signed-in user's bearer token is attached so requests succeed when
    /// `allowAnonymousRoadmap = false`.
    ///
    /// - Parameters:
    ///   - id: The stable request id (as returned by ``fetchFeatureRequests(userToken:limit:offset:versionId:query:cursor:)``
    ///     or in push/deep-link payloads).
    ///   - userToken: Optional stable UUID string identifying this user.
    ///   - appKey: Optional public app key scoping the lookup to a specific
    ///     portal (CupThread/SaaS#1649). When supplied and `id` does not belong
    ///     to that app, the server answers the same uniform 404
    ///     (``FeedbackClientError/featureRequestNotFound(message:requestId:)``)
    ///     so cross-app deep links never render foreign content; anonymous
    ///     responses are also cached per `appKey`. Omit or pass `nil` to
    ///     preserve legacy unscoped deep-link behavior. Blank or
    ///     whitespace-only values are dropped; non-empty values violating
    ///     `AppKeyGrammar` throw ``FeedbackClientError/invalidInput(field:)``
    ///     naming `"appKey"` locally before any network round trip.
    /// - Returns: The matching feature request.
    /// - Throws: ``FeedbackClientError/featureRequestNotFound(message:requestId:)``
    ///   when the server answers HTTP 404 with the documented JSON error
    ///   envelope (the request does not exist, is unapproved, does not belong
    ///   to `appKey`, or belongs to an app with public access disabled), or
    ///   locally with no request sent when `id` cannot be a valid
    ///   feature-request id (empty, whitespace-padded to nothing, or containing
    ///   path/query/percent characters — deep-link ids are untrusted input),
    ///   ``FeedbackClientError/invalidInput(field:)`` naming `"appKey"` when a
    ///   non-empty `appKey` violates the app-key grammar,
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   when a 404 arrives *without* the JSON envelope (router fallback,
    ///   deploy skew, or a wrong `baseURL` — distinguishable from a real
    ///   missing request),
    ///   ``FeedbackClientError/authenticationRequired`` when anonymous access
    ///   is disabled for the app or when a presented Clerk session belongs to
    ///   a banned, locked, or deleted account (HTTP 401, SEC-94 — discard a
    ///   stored Clerk session only when this request presented it and your
    ///   Clerk integration confirms it was rejected; otherwise treat as
    ///   signed-out/retry),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` when the
    ///   server's permission policy rejects the read (HTTP 403),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)`` when the per-client-IP
    ///   rate limit is exceeded (HTTP 429),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   when the API cannot verify a presented Clerk session (HTTP 503,
    ///   SEC-95 — honor ``FeedbackClientError/retryAfter`` with backoff),
    ///   or ``FeedbackClientError/invalidResponse`` when a success body or
    ///   any other response cannot be decoded.
    public func fetchFeatureRequest(
        id: String,
        userToken: String? = nil,
        appKey: String? = nil
    ) async throws -> FeatureRequestItem {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FeatureRequestIDGrammar.isValid(trimmedID) else {
            // Deep-link ids are untrusted input (API-24): an id that cannot
            // be a single opaque path segment can never name an existing
            // request, so report not-found without building a URL from it.
            throw FeedbackClientError.featureRequestNotFound(message: nil, requestId: nil)
        }
        let identityToken = try validatedUserToken(userToken)
        let base = configuration.baseURL.appending(path: "/api/v1/feature-requests/\(trimmedID)")
        let url: URL
        if let scopedAppKey = appKey?.nilIfEmpty {
            guard AppKeyGrammar.isValid(scopedAppKey) else {
                throw FeedbackClientError.invalidInput(field: "appKey")
            }
            guard var components = URLComponents(url: base, resolvingAgainstBaseURL: true) else {
                throw FeedbackClientError.invalidResponse
            }
            components.setQueryItemsEncodingPlus([URLQueryItem(name: "appKey", value: scopedAppKey)])
            guard let scopedURL = components.url else {
                throw FeedbackClientError.invalidResponse
            }
            url = scopedURL
        } else {
            url = base
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        try applyCorrelationHeaders(userToken: identityToken, requestID: nextRequestID(), to: &request)
        await applyBearerToken(to: &request)

        let (data, response) = try await session.data(for: request, delegate: SameOriginRedirectLimiter())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        if httpResponse.statusCode == 404,
           let envelope = try? decoder.decode(APIErrorEnvelope.self, from: data),
           let message = envelope.error?.nilIfEmpty {
            // Only the API's documented resource-404 envelope means "this
            // request does not exist". A bare router fallback (text/plain
            // "404 Not Found", empty body — what production answers on
            // deploy skew or a wrong baseURL) falls through to
            // `validateResponse` and surfaces as `.unexpectedStatus`.
            throw FeedbackClientError.featureRequestNotFound(
                message: message,
                requestId: httpResponse.cupthreadRequestID
            )
        }
        try validateResponse(httpResponse, data: data, accepted: [200], mapsPermissionErrors: true)
        return try decodeSuccess(FeatureRequestResponse.self, from: data).request
    }

    /// Fetches a single feature request by its id (alias for ``fetchFeatureRequest(id:userToken:appKey:)``).
    ///
    /// - Parameters:
    ///   - id: The stable request id.
    ///   - userToken: Optional stable UUID string identifying this user.
    ///   - appKey: Optional public app key scoping the lookup to a specific
    ///     portal (CupThread/SaaS#1649).
    /// - Returns: The matching feature request.
    public func getFeatureRequest(
        id: String,
        userToken: String? = nil,
        appKey: String? = nil
    ) async throws -> FeatureRequestItem {
        try await fetchFeatureRequest(id: id, userToken: userToken, appKey: appKey)
    }

    /// Submits a new feature request. It will be pending until approved by an admin.
    ///
    /// Titles and descriptions are trimmed; an empty `requesterName` is sent
    /// as anonymous. The submitting user is recorded via `userToken`, which
    /// is also how the console recognizes "own" requests (those can't be
    /// self-voted). Authenticated callers attach the client's bearer token
    /// via the configured `authenticationProvider`.
    ///
    /// The payload matches the corrected `CreateFeatureRequestInput` schema
    /// (SaaS#837): `appKey`, `title`, and `description` are required;
    /// `requesterName`, `requesterToken`, and `turnstileToken` are optional;
    /// there is no `requesterEmail` field. The anonymous token is accepted in
    /// the JSON body or the `X-User-Token` header — the body field wins when
    /// both are present; the SDK sends both.
    /// - Parameters:
    ///   - draft: Title, description, and optional requester name.
    ///   - userToken: A stable UUID string identifying this user. Blank,
    ///     whitespace-only, or newline-bearing values throw
    ///     ``FeedbackClientError/authenticationRequired`` before any network
    ///     round trip — otherwise the header would be silently dropped and
    ///     the proposal could be recorded anonymous. A valid token is
    ///     trimmed once and sent identically as `requesterToken` in the JSON
    ///     body and in the `X-User-Token` header.
    ///   - turnstileToken: Optional Turnstile token minted outside this client —
    ///     e.g. by ``TurnstileChallengeSheet`` after the gate rejected an earlier
    ///     attempt. Used for the first attempt verbatim under the
    ///     ``TurnstileAction/featureRequest`` binding; the configured
    ///     `turnstileTokenProvider` (when any) still backs the single automatic
    ///     retry.
    /// - Returns: The created request's id and whether it is pending review.
    /// - Throws: ``FeedbackClientError/authenticationRequired`` when
    ///   `userToken` is blank, whitespace-only, or contains newlines
    ///   (rejected locally, before the Turnstile token provider is consulted
    ///   or any request is sent), when the app's roadmap requires sign-in
    ///   (`allowAnonymousRoadmap = false`) and no end-user session is
    ///   presented (HTTP 401 `authentication_required` — the same gate as
    ///   browsing a private board, so hosts can reuse their sign-in prompt),
    ///   ``FeedbackClientError/submissionQuotaExceeded(message:)`` when
    ///   the app's workspace has reached its monthly submission quota
    ///   (HTTP 402 `tier_limit_submissions`),
    ///   ``FeedbackClientError/subscriptionInactive(message:)`` when the
    ///   workspace subscription is inactive or canceled (HTTP 402
    ///   `subscription_inactive`),
    ///   ``FeedbackClientError/turnstileRequired(message:requestId:)`` when the
    ///   server's Turnstile gate rejects the submission and no fresh token
    ///   could be presented (HTTP 403 — since the uniform-404 convention of
    ///   SaaS#1176 the only 403 this operation answers),
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   with status 404 when the `appKey` is unknown or the app has public
    ///   proposals disabled — the API answers both identically with the
    ///   `"App not found"` envelope (existence hiding: callers treat 404 as
    ///   "not accepted here" without distinguishing the two, SaaS#1176), or
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` — no current
    ///   server state answers it on this operation; the generic permission
    ///   mapping is kept for deploy skew (pre-convention servers answered a
    ///   non-Turnstile 403 for a disabled app), or
    ///   ``FeedbackClientError/invalidResponse``, or
    ///   ``FeedbackClientError/textTooLong`` when the encoded payload exceeds
    ///   the client-side intake byte budget (BUG-18) — rejected locally with
    ///   no network round trip; shorten the title/description and submit
    ///   again. A draft whose fields exceed the server's per-field intake
    ///   caps (#578) also throws ``FeedbackClientError/textTooLong`` locally,
    ///   before the Turnstile token provider is consulted or any request is
    ///   sent.
    ///   A draft whose trimmed `title` is shorter than
    ///   ``IntakeTextLimits/minTitleLength`` or whose trimmed `description`
    ///   is shorter than ``IntakeTextLimits/minDescriptionLength`` also throws
    ///   ``FeedbackClientError/invalidInput(field:)`` locally (BUG-32, #614),
    ///   before the Turnstile token provider is consulted or any request is
    ///   sent.
    ///   A `userToken` that is not a UUID string also throws
    ///   ``FeedbackClientError/invalidIdentityToken`` locally (issue #617) —
    ///   the live contract types the identity as `format: uuid` on this
    ///   endpoint (body `requesterToken` and the `X-User-Token` header), so
    ///   any other value could only be answered with `400 Validation failed`
    ///   after a single-use Turnstile challenge was consumed. Unlike
    ///   ``FeedbackClient/submit(_:userToken:turnstileToken:)``,
    ///   whose header is a plain string per the live contract, a token here
    ///   must be a UUID.
    ///
    /// When the client was created with a `turnstileTokenProvider`, its token
    /// is sent as `turnstileToken`; the provider is consulted with the
    /// ``TurnstileAction/featureRequest`` binding (the app key as `cdata`),
    /// so render the widget under that exact action — a feedback-minted token
    /// is rejected here. A Turnstile rejection (HTTP 403) asks the provider
    /// for a fresh token under the same binding and retries exactly once
    /// before throwing.
    public func submitFeatureRequest(
        _ draft: FeatureRequestDraft,
        userToken: String,
        turnstileToken: String? = nil
    ) async throws -> FeatureRequestSubmissionResult {
        // A blank or newline-bearing token would be silently dropped from the
        // `X-User-Token` header while the raw value still rode in the body as
        // `requesterToken` — and the Turnstile provider would mint a
        // single-use challenge token for the doomed request first. If the
        // server treated the empty token as anonymous, the proposal would be
        // recorded with no end-user identity, silently breaking own-request
        // detection and vote linkage. Fail fast locally instead (#493); the
        // trimmed token is sent identically in both transports. A non-UUID
        // value the server can only answer with `400` fails the same
        // fail-fast gate (issue #617).
        let identityToken = try validatedIdentityToken(userToken)
        try validateIntakeMinimums(in: draft)
        try validateIntakeCaps(in: draft)
        let data = try await sendWithTurnstileRetry(
            accepted: [200, 201],
            challenge: .featureRequest(appKey: configuration.appKey),
            initialToken: turnstileToken
        ) { token, requestID in
            var request = URLRequest(url: self.configuration.baseURL.appending(path: "/api/v1/feature-requests"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            try self.applyCorrelationHeaders(userToken: identityToken, requestID: requestID, to: &request)
            await self.applyBearerToken(to: &request)
            request.httpBody = try self.encodedIntakeBody(FeatureRequestSubmitPayload(
                appKey: self.configuration.appKey,
                title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
                description: draft.description.trimmingCharacters(in: .whitespacesAndNewlines),
                requesterName: draft.requesterName.nilIfEmpty,
                requesterToken: identityToken,
                turnstileToken: token
            ))
            return request
        }
        return try decodeSuccess(FeatureRequestSubmissionResult.self, from: data)
    }
}
