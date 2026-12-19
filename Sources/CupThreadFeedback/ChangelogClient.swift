import Foundation
import os

// MARK: - Changelog models (GET /api/v1/public/apps/{appKey}/changelog)

/// A published changelog entry, as returned by the public changelog endpoint.
///
/// `body` may contain inline Markdown;
/// ``WhatsNewView`` and ``ChangelogOverlayView`` render it with
/// bold/italic/code/link styling.
public struct ChangelogEntry: Codable, Identifiable, Equatable, Sendable {
    /// Stable entry id.
    public let id: String
    /// Entry headline.
    public let title: String
    /// Entry body; may contain inline Markdown.
    public let body: String
    /// Version badge text, e.g. `"2.1.0"`, when the entry is tied to a release.
    public let versionLabel: String?
    /// ISO-8601 publish timestamp as reported by the server.
    public let publishedAt: String
    /// Feature requests that shipped with this entry.
    public let linkedRequests: [ChangelogLinkedRequest]
}

/// A feature request that shipped with a changelog entry (id + title only).
public struct ChangelogLinkedRequest: Codable, Identifiable, Equatable, Sendable {
    /// Id of the shipped feature request.
    public let id: String
    /// Title shown on the "shipped" chip.
    public let title: String
}

/// One page of `GET /api/v1/public/apps/{appKey}/changelog`.
///
/// The endpoint pages with an opaque keyset cursor: pass
/// ``nextCursor`` back as the `cursor` parameter of
/// ``FeedbackClient/fetchChangelog(limit:cursor:)`` to fetch the following
/// page. Bodies published before pagination shipped (no `hasMore`/
/// `nextCursor` keys) decode as a single complete page.
public struct ListChangelogResult: Decodable, Equatable, Sendable {
    /// The page's published entries, newest first.
    public let entries: [ChangelogEntry]
    /// Whether more entries are available beyond this page.
    public let hasMore: Bool
    /// Opaque keyset cursor for the next page; `nil` on the last page.
    public let nextCursor: String?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entries = try container.decode([ChangelogEntry].self, forKey: .entries)
        // Pagination metadata is additive: responses predating it decode as
        // a complete page (matching the server's former all-entries shape).
        hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        nextCursor = try container.decodeIfPresent(String.self, forKey: .nextCursor)
    }

    init(entries: [ChangelogEntry], hasMore: Bool = false, nextCursor: String? = nil) {
        self.entries = entries
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }

    private enum CodingKeys: String, CodingKey {
        case entries, hasMore, nextCursor
    }
}

// MARK: - Subscription / user-attribute results

/// Result of `POST /api/v1/public/apps/{appKey}/changelog/subscribe`.
///
/// Subscriptions are double opt-in: the address starts as pending and must
/// confirm via the single-use link in the confirmation email before it
/// receives changelog emails. Confirmation is POST-only: the emailed link
/// renders a page whose form POSTs the token to
/// `/api/v1/public/apps/{appKey}/changelog/confirm` — the only mutating
/// confirmation path. The GET form of that endpoint is deliberately
/// non-destructive (JSON clients receive `405 Method Not Allowed`), so
/// email scanners and link prefetchers can no longer confirm subscriptions
/// or burn the single-use token as a side effect of delivery. Never rely on
/// GET to confirm.
public struct ChangelogSubscriptionResult: Decodable, Equatable, Sendable {
    /// The subscription was recorded (pending confirmation).
    public let subscribed: Bool

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // The API documented `{ "subscribed": true }`; the OpenAPI schema
        // names the field `success`. Accept both, defaulting to true so a
        // uniform 201 is treated as success.
        subscribed = try container.decodeIfPresent(Bool.self, forKey: .subscribed)
            ?? container.decodeIfPresent(Bool.self, forKey: .success)
            ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case subscribed, success
    }
}

/// Result of `POST /api/v1/public/apps/{appKey}/changelog/unsubscribe`.
public struct ChangelogUnsubscribeResult: Codable, Equatable, Sendable {
    /// The address was removed from the list (uniform whether or not the
    /// subscription existed).
    public let unsubscribed: Bool
}

// MARK: - Private payloads

private struct ChangelogEmailPayload: Encodable, Sendable {
    let email: String
    /// Optional Cloudflare Turnstile token for human-verification-gated
    /// subscription intake (Issue #448, SaaS public API sync). Omitted from
    /// the encoded JSON when `nil` to preserve historical payload shape.
    let turnstileToken: String?
}

// MARK: - FeedbackClient extension

extension FeedbackClient {

    /// The changelog endpoint's maximum page size (server limit is 100), so
    /// walking a full history fetches the fewest possible pages.
    private static let changelogMaxPageSize = 100

    /// Fetches all published changelog entries for the configured app, sorted newest-first.
    ///
    /// The endpoint pages results behind a server-side page size (default
    /// 50), so this walks every cursor page — collecting entries until the
    /// server reports no more — instead of silently returning only the first
    /// page. Entries are deduplicated by id across overlapping pages.
    /// Callers that want explicit page control can use
    /// ``FeedbackClient/fetchChangelog(limit:cursor:)``.
    ///
    /// The walk stops safely upon reaching `maxPages` (defaults to
    /// ``FeedbackClient/defaultMaxPages``, 100) to guarantee termination against
    /// runaway backends or shifting keyset cursors. When the cap is reached,
    /// entries collected so far are returned and a warning diagnostic is logged.
    ///
    /// Throws `FeedbackClientError.authenticationRequired` when the app has
    /// disabled anonymous changelog access; unknown app keys surface as
    /// `.unexpectedStatus` with status 404.
    /// - Parameter maxPages: Maximum number of cursor pages to fetch before stopping;
    ///   defaults to ``FeedbackClient/defaultMaxPages`` (100).
    /// - Returns: All published entries, newest first.
    /// - Throws: ``FeedbackClientError/authenticationRequired`` when anonymous
    ///   changelog access is disabled or when a presented Clerk session belongs
    ///   to a banned, locked, or deleted account (HTTP 401, SEC-94 — discard
    ///   a stored Clerk session only when this request presented it and your
    ///   Clerk integration confirms it was rejected; otherwise treat as
    ///   signed-out/retry),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   when the API cannot verify a presented Clerk session (HTTP 503,
    ///   SEC-95 — honor ``FeedbackClientError/retryAfter`` with backoff),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` when the
    ///   server's permission policy rejects the read (HTTP 403),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)``
    ///   when the shared per-client read budget is exhausted (HTTP 429 —
    ///   retryable after a short back-off),
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   for other HTTP failures, ``FeedbackClientError/invalidResponse``,
    ///   or `CancellationError` when the enclosing task is cancelled.
    public func fetchChangelog(maxPages: Int = Self.defaultMaxPages) async throws -> [ChangelogEntry] {
        let effectiveMaxPages = max(1, maxPages)
        var collected: [ChangelogEntry] = []
        var seenIDs = Set<String>()
        var cursor: String?
        var pagesFetched = 0
        while pagesFetched < effectiveMaxPages {
            try Task.checkCancellation()
            pagesFetched += 1
            let page = try await fetchChangelog(limit: Self.changelogMaxPageSize, cursor: cursor)
            let freshEntries = page.entries.filter { seenIDs.insert($0.id).inserted }
            collected.append(contentsOf: freshEntries)
            // A page that yields nothing new would replay forever; stop on
            // the last page or on a misbehaving cursor.
            guard page.hasMore, let nextCursor = page.nextCursor, !freshEntries.isEmpty else {
                return Self.sortChangelogEntries(collected)
            }
            cursor = nextCursor
        }
        paginationLogger.warning(
            "Changelog pagination reached maximum page cap (\(effectiveMaxPages, privacy: .public)) for app '\(self.configuration.appKey, privacy: .public)'; returning \(collected.count, privacy: .public) collected entries."
        )
        return Self.sortChangelogEntries(collected)
    }

    static func sortChangelogEntries(_ entries: [ChangelogEntry]) -> [ChangelogEntry] {
        entries.sorted { lhs, rhs in
            let lhsDate = lhs.publishedAtDate ?? .distantPast
            let rhsDate = rhs.publishedAtDate ?? .distantPast
            if lhsDate != rhsDate {
                return lhsDate > rhsDate
            }
            return lhs.id > rhs.id
        }
    }

    /// Fetches one page of the published changelog, newest first.
    ///
    /// The server orders entries newest-first and pages them behind an
    /// opaque keyset cursor: pass a previous page's
    /// ``ListChangelogResult/nextCursor`` back as `cursor` to move forward.
    /// Malformed cursors are rejected server-side with `400 Bad Request`.
    /// When configured with an authentication provider, the signed-in user's
    /// bearer token is attached as `Authorization: Bearer …` so changelog
    /// reads succeed when `allowAnonymousChangelog = false`.
    /// - Parameters:
    ///   - limit: Entries per page. The server accepts 1...100 (default 50);
    ///     values outside that range are clamped to it.
    ///   - cursor: Opaque keyset cursor from a previous page's
    ///     ``ListChangelogResult/nextCursor``; omit for the first page.
    ///     Blank or whitespace-only values are dropped.
    /// - Returns: The page's entries plus `hasMore`/`nextCursor` paging
    ///   metadata.
    /// - Throws: ``FeedbackClientError/authenticationRequired`` when anonymous
    ///   changelog access is disabled or when a presented Clerk session belongs
    ///   to a banned, locked, or deleted account (HTTP 401, SEC-94 — discard
    ///   a stored Clerk session only when this request presented it and your
    ///   Clerk integration confirms it was rejected; otherwise treat as
    ///   signed-out/retry),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   when the API cannot verify a presented Clerk session (HTTP 503,
    ///   SEC-95 — honor ``FeedbackClientError/retryAfter`` with backoff),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` when the
    ///   server's permission policy rejects the read (HTTP 403),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)``
    ///   when the shared per-client read budget is exhausted (HTTP 429 —
    ///   retryable after a short back-off),
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   for other HTTP failures (including 400 on a malformed cursor), or
    ///   ``FeedbackClientError/invalidResponse``.
    public func fetchChangelog(
        limit: Int = 50,
        cursor: String? = nil
    ) async throws -> ListChangelogResult {
        let base = configuration.baseURL.appending(
            path: "/api/v1/public/apps/\(configuration.appKey)/changelog"
        )
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: true) else {
            throw FeedbackClientError.invalidResponse
        }
        // The gateway rejects page sizes outside 1...100 with 400, so clamp
        // here instead of letting invalid values reach it (#425).
        let effectiveLimit = min(max(1, limit), Self.changelogMaxPageSize)
        var queryItems = [URLQueryItem(name: "limit", value: String(effectiveLimit))]
        if let cursor = cursor?.nilIfEmpty {
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        }
        components.setQueryItemsEncodingPlus(queryItems)
        guard let url = components.url else {
            throw FeedbackClientError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        try applyCorrelationHeaders(userToken: nil, requestID: nextRequestID(), to: &request)
        await applyBearerToken(to: &request)

        let (data, response) = try await session.data(for: request, delegate: SameOriginRedirectLimiter())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        // The route's 401/403 mean anonymous changelog access is disabled or
        // the server's permission policy rejected the read; map them to the
        // typed permission errors like the sibling endpoints (#358).
        try validateResponse(httpResponse, data: data, accepted: [200], mapsPermissionErrors: true)
        return try decodeSuccess(ListChangelogResult.self, from: data)
    }

    /// Subscribes an email address to changelog notifications.
    ///
    /// Subscriptions are double opt-in: the address starts as pending and
    /// receives a confirmation email with a single-use link; only confirmed
    /// subscriptions receive changelog emails. The subscriber confirms by
    /// submitting the form on the emailed link's page, which POSTs the token
    /// to the `changelog/confirm` endpoint — GET on that endpoint is
    /// non-destructive and confirms nothing (see
    /// ``ChangelogSubscriptionResult``). The response is uniform — the
    /// API no longer reports whether the address was already subscribed.
    /// When configured with an authentication provider, the signed-in user's
    /// bearer token is attached as `Authorization: Bearer …` so subscription
    /// succeeds when `allowAnonymousChangelog = false`.
    /// - Parameters:
    ///   - email: The address to notify. Trimmed before sending. Must be
    ///     plausibly shaped (`EmailShape.isPlausible(_:)`) — the same check
    ///     the subscribe sheet applies locally (#283); anything else is
    ///     rejected before dispatch instead of earning a guaranteed HTTP 400.
    ///   - userToken: Anonymous user token sent as `X-User-Token`, linking the
    ///     subscription to the end-user identity. Blank, whitespace-only, or
    ///     multi-line values are rejected locally — the header plumbing would
    ///     silently drop them and record the subscription anonymously.
    ///   - turnstileToken: Optional Cloudflare Turnstile token (10-2048 chars)
    ///     for bot challenge verification on anonymous subscriptions.
    /// - Returns: Whether the subscription was recorded (pending confirmation).
    /// - Throws: ``FeedbackClientError/invalidInput(field:)`` naming `email`
    ///   when the address fails the plausibility shape check (rejected
    ///   locally, before any network round trip),
    ///   ``FeedbackClientError/authenticationRequired`` when `userToken` is
    ///   blank, whitespace-only, or contains a newline (all rejected before
    ///   any network round trip), when anonymous changelog access is disabled,
    ///   or when a presented Clerk session belongs to a banned, locked, or
    ///   deleted account (HTTP 401, SEC-94 — discard a stored Clerk session
    ///   only when this request presented it and your Clerk integration
    ///   confirms it was rejected; otherwise treat as signed-out/retry),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   when the API cannot verify a presented Clerk session (HTTP 503,
    ///   SEC-95 — honor ``FeedbackClientError/retryAfter`` with backoff),
    ///   ``FeedbackClientError/turnstileRequired(message:requestId:)`` when
    ///   human verification is required or rejected (HTTP 403 `turnstile_verification_failed`),
    ///   ``FeedbackClientError/emailNotVerified(message:requestId:)`` when the
    ///   email must be verified from a signed-in account (HTTP 403 `email_not_verified`),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` for any other
    ///   HTTP 403 policy rejection,
    ///   ``FeedbackClientError/rateLimited(message:requestId:)`` on HTTP 429,
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)`` or
    ///   ``FeedbackClientError/invalidResponse``.
    public func subscribeToChangelog(
        email: String,
        userToken: String,
        turnstileToken: String? = nil
    ) async throws -> ChangelogSubscriptionResult {
        // A blank or multi-line token would be silently dropped by
        // applyUserToken, so the subscription would be recorded without its
        // end-user identity — fail fast instead of returning a silent
        // falsehood (#419).
        let identityToken = try validatedUserToken(userToken)
        // The subscribe sheet applies the same shape check before enabling
        // its submit button (#283); the programmatic path must not put an
        // address the server can only reject with 400 on the wire (#419).
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard EmailShape.isPlausible(trimmedEmail) else {
            // Local rejection, so the typed input case — not a fabricated
            // server-shaped status carrying SDK-authored "response body"
            // text (#620).
            throw FeedbackClientError.invalidInput(field: "email")
        }
        let normalizedToken = turnstileToken?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        return try await sendJSON(
            "POST",
            path: "/api/v1/public/apps/\(configuration.appKey)/changelog/subscribe",
            body: ChangelogEmailPayload(
                email: trimmedEmail,
                turnstileToken: normalizedToken
            ),
            userToken: identityToken,
            acceptedStatuses: [200, 201],
            mapsPermissionErrors: true
        )
    }

    /// Unsubscribes using the per-subscriber signed token carried by the
    /// unsubscribe link in every changelog or confirmation email.
    ///
    /// POST is the only destructive unsubscribe path: the GET form of the
    /// endpoint (the email-footer / `List-Unsubscribe` link) is a
    /// non-destructive confirmation interstitial, so prefetchers and email
    /// security scanners can no longer unsubscribe recipients. The token is
    /// sent as the `token` query item (the RFC 8058 one-click form), and the
    /// request pins `Accept: application/json` because the endpoint
    /// content-negotiates an HTML landing page for browser form submissions.
    ///
    /// The API removed the unauthenticated bare-email unsubscribe; tokens are
    /// single-subscriber secrets delivered by email, so the SDK's own
    /// surfaces no longer offer in-app unsubscription.
    ///
    /// A token whose signature verifies for this app unsubscribes even after
    /// the token's `exp` has passed and even when the app's public surfaces
    /// are disabled — links already sitting in inboxes keep working (#294).
    /// The SDK never judges a *signed* token locally, so a `200` is final in
    /// both previously-failing cases; do not drop a signed link for its age
    /// or for a since-privatized board. A blank token has no signature to
    /// verify, so it is rejected locally instead of dispatching the POST.
    /// - Parameter token: The signed token from the unsubscribe link. Blank
    ///   or whitespace-only values are rejected before any network round trip.
    /// - Returns: Whether the address was removed.
    /// - Throws: ``FeedbackClientError/invalidInput(field:)`` naming `token`
    ///   when `token` is blank or whitespace-only (rejected locally, before
    ///   any network round trip),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` when
    ///   the token is missing or not valid for this app while the app's
    ///   public surfaces are disabled (HTTP 403; the response does not say
    ///   whether the app exists),
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   (status 400 when public surfaces are enabled and the token is
    ///   missing or its signature does not verify, or 405 when a JSON client
    ///   hits the non-destructive GET form) or
    ///   ``FeedbackClientError/invalidResponse``.
    public func unsubscribeFromChangelog(token: String) async throws -> ChangelogUnsubscribeResult {
        // A blank token has no signature to verify and can only come back
        // rejected, so fail fast instead of dispatching the destructive
        // POST with `token=` (#419). Local rejection, so the typed input
        // case, not a fabricated server-shaped status (#620).
        guard let trimmedToken = token.nilIfEmpty else {
            throw FeedbackClientError.invalidInput(field: "token")
        }
        let base = configuration.baseURL.appending(
            path: "/api/v1/public/apps/\(configuration.appKey)/changelog/unsubscribe"
        )
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: true) else {
            throw FeedbackClientError.invalidResponse
        }
        components.setQueryItemsEncodingPlus([URLQueryItem(name: "token", value: trimmedToken)])
        guard let url = components.url else {
            throw FeedbackClientError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // The unsubscribe endpoint content-negotiates: `Accept: text/html`
        // (or an unspecified preference) can yield the HTML confirmation
        // landing page instead of the JSON result this method decodes.
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        try applyCorrelationHeaders(userToken: nil, requestID: nextRequestID(), to: &request)

        let (data, response) = try await session.data(for: request, delegate: SameOriginRedirectLimiter())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        // The route's 403 means the console disabled this app's public
        // surfaces and the token is missing or not valid for it (#294);
        // map it to the typed permission error like the sibling endpoints.
        try validateResponse(httpResponse, data: data, accepted: [200], mapsPermissionErrors: true)
        return try decodeSuccess(ChangelogUnsubscribeResult.self, from: data)
    }
}

// MARK: - Date helpers

extension ChangelogEntry {
    /// Parsed `publishedAt`, accepting plain and fractional-second ISO-8601.
    var publishedAtDate: Date? {
        if let date = try? Date(publishedAt, strategy: Self.fractionalISO) {
            return date
        }
        return try? Date(publishedAt, strategy: .iso8601)
    }

    private static let fractionalISO = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}
