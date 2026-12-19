import Foundation

// MARK: - End-user self-service endpoints (/api/v1/me/*)

/// Result of `POST /api/v1/me/erase`.
public struct DataErasureResult: Codable, Equatable, Sendable {
    /// Whether the profile was erased. `false` when no profile matched the
    /// identity (e.g. replaying after a successful erase).
    public let erased: Bool
    /// The erased end-user profile id, when a profile row existed. Absent when
    /// `erased` is `false`, or when a `200` erasure scrubbed only profileless
    /// strands (Clerk-keyed or verified-email-keyed data, CupThread/SaaS#1600).
    public let endUserId: String?
    /// Whether the *local* cleanup that follows an erasure — dropping the
    /// anonymous identity and the remembered changelog-subscription email —
    /// could not be confirmed because the Keychain refused the deletions
    /// (e.g. locked before first unlock) (SEC-29).
    ///
    /// The server-side erasure itself succeeded; only the on-device records
    /// are still present. The next ``FeedbackClient/eraseMyData(store:)``
    /// call retries the cleanup (even on an `erased: false` replay), so the
    /// host should invoke it again once the Keychain is readable instead of
    /// treating this as a failed erasure.
    public let localCleanupPending: Bool

    /// Creates a result. `localCleanupPending` defaults to `false`; the
    /// server-facing initializers keep it local-only.
    init(erased: Bool, endUserId: String?, localCleanupPending: Bool = false) {
        self.erased = erased
        self.endUserId = endUserId
        self.localCleanupPending = localCleanupPending
    }

    private enum CodingKeys: String, CodingKey {
        case erased, endUserId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        erased = try container.decode(Bool.self, forKey: .erased)
        endUserId = try container.decodeIfPresent(String.self, forKey: .endUserId)
        localCleanupPending = false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(erased, forKey: .erased)
        try container.encodeIfPresent(endUserId, forKey: .endUserId)
    }
}

/// Persists whether a completed `eraseMyData` round trip left local PII
/// cleanup unconfirmed (SEC-29).
///
/// A transient Keychain failure (locked before first unlock, entitlement
/// errors) can make `UserTokenStore.reset()` or
/// `ChangelogSubscriptionStore.clear()` report an unconfirmed deletion after
/// the server already erased the profile. The flag makes the next
/// `eraseMyData(store:)` call retry the cleanup even when the idempotent
/// replay answers `erased: false`, so one transient failure cannot strand
/// the identity or the subscriber email on the device.
struct DataErasureCleanupState {
    private static func key(for appKey: String) -> String {
        "com.cupthread.feedback.erasureCleanupPending.\(AppKeyGrammar.normalized(appKey))"
    }

    let defaults: UserDefaults
    let key: String

    init(appKey: String, defaults: UserDefaults = .standard) {
        // Normalized like the other per-app-key storage identities (SEC-22)
        // so a whitespace-padded app key cannot alias the marker.
        self.key = Self.key(for: appKey)
        self.defaults = defaults
    }

    /// Whether a previous erasure left local cleanup unconfirmed.
    var isPending: Bool {
        defaults.bool(forKey: key)
    }

    func setPending(_ pending: Bool) {
        if pending {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Result of `POST /api/v1/me/link`.
public struct EndUserLinkResult: Codable, Equatable, Sendable {
    /// Whether the profile was linked to the authenticated identity.
    public let linked: Bool
    /// The linked end-user profile id.
    public let endUserId: String?
    /// The authenticated user id the profile is now linked to, as reported
    /// for the caller's own session. Unlike the user IDs on public payloads
    /// (``UserProfile/clerkUserId``, ``FeatureRequestItem/requesterClerkId``,
    /// …), this is not the app-scoped pseudonym shown on the public board —
    /// never compare it against identifiers from public responses.
    public let clerkUserId: String?
}

private struct MeAppKeyPayload: Encodable, Sendable {
    let appKey: String
}

extension FeedbackClient {

    /// Erases the calling end user's profile for this app (self-service data
    /// erasure).
    ///
    /// The anonymous token is rotated server-side — the old token stops
    /// working immediately — stored PII is removed, and the user's feature
    /// requests, votes, and comments are anonymized while aggregate counts
    /// are preserved.
    ///
    /// When an `authenticationProvider` is configured and resolves to a
    /// token, it is presented as `Authorization: Bearer …` so a signed-in
    /// user's data is erased by identity: every end-user profile linked to
    /// that authenticated identity in this app, Clerk-keyed footprint, and
    /// rows keyed on their Clerk-verified email addresses (feedback submission
    /// reporter PII, feature-request requester PII, changelog subscriptions,
    /// changelog delivery-ledger rows, and ship-notification consents —
    /// CupThread/SaaS#1600) scoped to this `appKey`. When only profileless
    /// Clerk-keyed or verified-email-keyed strands were scrubbed, the `200`
    /// response reports `erased: true` with `endUserId == nil`. The
    /// `X-User-Token` header is always sent, so the device's anonymous row is
    /// covered either way. Hosts of signed-in users should ensure the provider
    /// can return a fresh token at erase time — with a provider configured
    /// but no token resolved, only the anonymous row is addressed, and the
    /// server's documented 404 envelope (nothing matched this device) surfaces
    /// as `erased: false`.
    ///
    /// - Parameter userToken: Anonymous user token sent as `X-User-Token`.
    ///   Blank, whitespace-only, or multi-line values are rejected locally —
    ///   the header plumbing would silently drop them and dispatch the
    ///   erasure without any identity (#417).
    /// - Returns: Whether a profile was erased. The server's documented 404
    ///   error envelope ("no profile found") is normalized to `erased: false`
    ///   rather than an error, so replaying an erase is idempotent from the
    ///   caller's perspective. Any other 404 shape — a bare router fallback
    ///   (text/plain, empty body, JSON without an `error` string) from a
    ///   proxy, captive portal, or deploy skew — surfaces as
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   with code `404` instead, so an infrastructure misconfiguration is
    ///   never misreported as a benign "nothing to erase" (#540).
    /// - Throws: ``FeedbackClientError/authenticationRequired`` when
    ///   `userToken` is blank, whitespace-only, or contains a newline (all
    ///   rejected before any network round trip), or when the
    ///   identity is missing or rejected (HTTP 401),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` when the app
    ///   disables self-service erasure (HTTP 403),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)`` on HTTP 429,
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   on HTTP 503 when the server-side verified-email lookup or Clerk auth
    ///   configuration is temporarily unavailable (CupThread/SaaS#1600, SEC-95
    ///   — returned before any mutation; treat as transient and retry after
    ///   ``FeedbackClientError/retryAfter``), or
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   / ``FeedbackClientError/invalidResponse``.
    public func eraseMyData(userToken: String) async throws -> DataErasureResult {
        // A blank or multi-line token would be silently dropped by
        // applyUserToken, dispatching the erasure without any identity —
        // fail fast locally instead of letting the server 401 (#417).
        let identityToken = try validatedUserToken(userToken)
        var request = URLRequest(url: configuration.baseURL.appending(path: "/api/v1/me/erase"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try applyCorrelationHeaders(userToken: identityToken, requestID: nextRequestID(), to: &request)
        await applyBearerToken(to: &request)
        request.httpBody = try encoder.encode(MeAppKeyPayload(appKey: configuration.appKey))

        let (data, response) = try await session.data(for: request, delegate: SameOriginRedirectLimiter())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        if httpResponse.statusCode == 404,
           let envelope = try? decoder.decode(APIErrorEnvelope.self, from: data),
           envelope.error?.nilIfEmpty != nil {
            // Only the API's documented resource-404 envelope means "no
            // profile matched the identity" — the idempotent no-match replay
            // (BUG-31, #540). A bare router fallback (text/plain "404 Not
            // Found", empty body, JSON without an `error` string — what
            // production answers on deploy skew or a wrong `baseURL`) falls
            // through to `validateResponse` and surfaces as
            // `.unexpectedStatus`, so an infrastructure misconfiguration is
            // never misreported as a benign "nothing to erase" and the
            // erasure can be retried once the misconfiguration is fixed.
            return DataErasureResult(erased: false, endUserId: nil)
        }
        // The route's 401/403 mean the identity is missing or the app
        // disabled self-service erasure; map them to the typed permission
        // errors like the sibling identity-bound endpoints (#359).
        try validateResponse(httpResponse, data: data, accepted: [200], mapsPermissionErrors: true)
        return try decodeSuccess(DataErasureResult.self, from: data)
    }

    /// Erases the end user's profile using the identity held by a
    /// ``UserTokenStore``, and drops the store's identity after a successful
    /// erasure.
    ///
    /// The server rotates the anonymous token on erasure — the old token
    /// stops working immediately — so this overload calls
    /// ``UserTokenStore/reset()`` when the response reports `erased: true`;
    /// the next ``UserTokenStore/token`` read mints a fresh identity and the
    /// revoked one is never replayed. The locally remembered changelog
    /// subscription email (see `ChangelogSubscriptionStore`) is cleared at
    /// the same time so no PII survives a confirmed erasure on the device.
    /// When the result is `erased: false` (no profile matched the identity),
    /// both stores are left untouched.
    ///
    /// Local cleanup is confirmed, not best-effort: when the Keychain refuses
    /// the deletions (e.g. locked before first unlock), the returned result
    /// reports `localCleanupPending == true` and a cleanup-pending marker is
    /// persisted. The next ``eraseMyData(store:)`` call retries the cleanup —
    /// including on the idempotent `erased: false` replay — so a single
    /// transient Keychain failure cannot leave the identity or the subscriber
    /// email stranded on the device (SEC-29).
    ///
    /// The identity is resolved read-only before anything is sent (issue
    /// #656): when the Keychain cannot be read, the call throws
    /// ``FeedbackClientError/identityStorageInaccessible(status:)`` instead
    /// of erasing a freshly minted token the server has never seen — which
    /// would silently report a success that erased nothing, or destroy an
    /// unreadable stored identity during cleanup whose server data can then
    /// never be erased. When the store holds no identity at all, nothing is
    /// minted: a signed-in session still dispatches the erasure (the bearer
    /// token covers the identity-linked rows), otherwise the call returns
    /// `erased: false` without a network round trip. A store whose legacy
    /// adoption was already forfeited (issue #648) counts as holding no
    /// identity: the global legacy token was erased and is never addressed
    /// again.
    ///
    /// When the resolved identity is an *adoptable* legacy identity — an
    /// upgraded install erasing before its first ``UserTokenStore/token``
    /// read — a successful erasure also forfeits legacy adoption for that
    /// store (issue #648). The read-only resolution performed no adoption, so
    /// nothing else would flag the store; without the forfeit the next read
    /// re-adopts the erased, server-revoked token and replays it.
    ///
    /// Like ``eraseMyData(userToken:)``, a resolved authentication-provider
    /// token is presented as `Authorization: Bearer …`, so for a signed-in
    /// user erasure covers every profile linked to their identity in this
    /// app plus this device's anonymous row. With a provider configured but
    /// no token resolved, only the anonymous row is addressed.
    ///
    /// - Parameter store: The store whose identity is erased and reset.
    /// - Returns: Whether a profile was erased, plus
    ///   ``DataErasureResult/localCleanupPending`` when the on-device cleanup
    ///   still needs a retry.
    /// - Throws: Same errors as ``eraseMyData(userToken:)``, plus
    ///   ``FeedbackClientError/identityStorageInaccessible(status:)`` when
    ///   the stored identity cannot be read.
    public func eraseMyData(store: UserTokenStore) async throws -> DataErasureResult {
        try await eraseMyData(
            store: store,
            subscriptionStore: ChangelogSubscriptionStore(appKey: configuration.appKey),
            cleanupState: DataErasureCleanupState(appKey: configuration.appKey)
        )
    }

    /// Test seam for ``eraseMyData(store:)``: the same erasure flow with an
    /// injectable subscription store. `nil` skips the local subscription
    /// cleanup. `cleanupState` backs the cleanup-pending marker; `nil`
    /// disables marker persistence (unit tests that don't exercise the
    /// retry path).
    func eraseMyData(
        store: UserTokenStore,
        subscriptionStore: ChangelogSubscriptionStore?,
        cleanupState: DataErasureCleanupState? = nil
    ) async throws -> DataErasureResult {
        // Resolve the identity the erasure addresses read-only (issue #656):
        // reading through `store.token` would mint and serve a fresh
        // ephemeral UUID whenever the Keychain cannot be read, and erasing
        // that token either silently reports a success that erased nothing
        // (the anonymous row 404s) or, worse, lets the follow-up
        // `store.reset()` destroy a stored-but-unreadable identity whose
        // server data can then never be erased.
        switch store.storedIdentityForErasure() {
        case .inaccessible(let status):
            throw FeedbackClientError.identityStorageInaccessible(status: status)

        case .notFound:
            return try await eraseWithNoStoredIdentity(
                store: store,
                subscriptionStore: subscriptionStore,
                cleanupState: cleanupState
            )

        case .found(let identityToken):
            let result = try await eraseMyData(userToken: identityToken)
            // A previous call may have failed to confirm local cleanup (locked
            // Keychain); its marker forces the idempotent `erased: false` replay
            // to retry the cleanup instead of skipping it (#496).
            guard result.erased || (cleanupState?.isPending ?? false) else {
                return result
            }
            return finishErasureLocalCleanup(
                result,
                store: store,
                subscriptionStore: subscriptionStore,
                cleanupState: cleanupState,
                resetIdentity: true
            )

        case .adoptableLegacy(let identityToken):
            let result = try await eraseMyData(userToken: identityToken)
            guard result.erased || (cleanupState?.isPending ?? false) else {
                return result
            }
            // The read-only resolution performed no adoption, so nothing has
            // flagged this store as done with the legacy identity yet. The
            // server just confirmed the erasure and revoked that token, so
            // forfeit adoption before the local reset (issue #656 with #648):
            // otherwise the next `token` read re-adopts the erased identity
            // and replays a server-revoked token. The forfeit is committed
            // even when the scoped deletion cannot be confirmed, and both
            // outcomes still feed `localCleanupPending` so an unconfirmed
            // step is retried.
            let forfeited = store.forfeitLegacyAdoptionAfterErasure()
            return finishErasureLocalCleanup(
                result,
                store: store,
                subscriptionStore: subscriptionStore,
                cleanupState: cleanupState,
                resetIdentity: true,
                adoptionForfeited: forfeited
            )
        }
    }

    /// The `.notFound` half of ``eraseMyData(store:subscriptionStore:cleanupState:)``:
    /// no identity is stored, so nothing may be minted, and the local cleanup
    /// never deletes an identity.
    ///
    /// A previous call may have confirmed the server erasure but failed the
    /// local cleanup (SEC-29). Its marker is an outstanding obligation — the
    /// forfeit tombstone retry and the subscription clear — and must be
    /// settled before the marker can be cleared. The identity deletion is
    /// deliberately not part of it: the authentication await below can span a
    /// concurrent `token` read that mints and persists a new identity, and
    /// that identity was never addressed by this erasure, so deleting it would
    /// orphan its server-side data with no local identity left to erase it.
    private func eraseWithNoStoredIdentity(
        store: UserTokenStore,
        subscriptionStore: ChangelogSubscriptionStore?,
        cleanupState: DataErasureCleanupState?
    ) async throws -> DataErasureResult {
        if await resolveAuthenticatedAccess() {
            // Signed in with no stored anonymous identity: the bearer token
            // lets the server cover the identity-linked rows. A fresh
            // ephemeral UUID addresses nothing on this device, is never
            // persisted, and is never served again — nothing is minted into
            // the store (issue #656).
            let ephemeral = UUID().uuidString.lowercased()
            let result = try await eraseMyData(userToken: ephemeral)
            // Read the marker only now, after the last await: an overlapping
            // erasure can record (or settle) it while this call waits, and a
            // snapshot taken before the await would either clear a marker it
            // never retried or drop a subscription recorded in the meantime.
            let pendingCleanup = cleanupState?.isPending ?? false
            guard result.erased || pendingCleanup else {
                return result
            }
            return finishErasureLocalCleanup(
                result,
                store: store,
                subscriptionStore: subscriptionStore,
                cleanupState: cleanupState,
                resetIdentity: false,
                adoptionForfeited: pendingCleanup
                    ? store.forfeitLegacyAdoptionAfterErasure()
                    : true
            )
        }
        // Same rule on the unsigned path, which has no await of its own but
        // follows the provider await above.
        guard cleanupState?.isPending ?? false else {
            // No stored identity, no linked session, no outstanding cleanup:
            // there is nothing to erase and nothing to mint.
            return DataErasureResult(erased: false, endUserId: nil)
        }
        // No session and nothing to send, but the marker still owes the
        // forfeit retry and the subscription clear.
        return finishErasureLocalCleanup(
            DataErasureResult(erased: false, endUserId: nil),
            store: store,
            subscriptionStore: subscriptionStore,
            cleanupState: cleanupState,
            resetIdentity: false,
            adoptionForfeited: store.forfeitLegacyAdoptionAfterErasure()
        )
    }

    /// Confirms the local side of a completed erasure round trip: drops the
    /// store's identity (unless the round trip never addressed a stored
    /// identity) and the remembered subscription email, and reports whether
    /// either deletion — or, for an adoptable legacy identity, the legacy
    /// adoption forfeit — went unconfirmed (SEC-29).
    private func finishErasureLocalCleanup(
        _ result: DataErasureResult,
        store: UserTokenStore,
        subscriptionStore: ChangelogSubscriptionStore?,
        cleanupState: DataErasureCleanupState?,
        resetIdentity: Bool,
        adoptionForfeited: Bool = true
    ) -> DataErasureResult {
        let identityReset = resetIdentity ? store.reset() : true
        let subscriptionCleared = subscriptionStore?.clear() ?? true
        // A confirmed reset already forfeits legacy adoption durably
        // (``UserTokenStore/reset()`` writes the same flag and tombstone), so
        // it satisfies the forfeit obligation even when the explicit
        // post-erasure forfeit could not confirm. A skipped reset proves
        // nothing — `identityReset` is a placeholder `true` there — so the
        // forfeit must have been confirmed on its own.
        let forfeitDurable = adoptionForfeited || (resetIdentity && identityReset)
        let cleanupPending = !(identityReset && subscriptionCleared && forfeitDurable)
        cleanupState?.setPending(cleanupPending)
        return DataErasureResult(
            erased: result.erased,
            endUserId: result.endUserId,
            localCleanupPending: cleanupPending
        )
    }

    /// Links the anonymous end-user profile to an authenticated user session
    /// (e.g. a social-login Clerk session token), for apps that let users
    /// transition from anonymous voting/feedback to authenticated accounts.
    ///
    /// Multi-install recovery (CupThread/SaaS#1613): when the account already
    /// owns a confirmed profile on this app and `userToken` owns an unclaimed
    /// anonymous profile, the server merges anonymous activity into the
    /// account's profile, rebinds onto `userToken`, and returns `200` (repeating
    /// the link is idempotent). This completes recovery from
    /// ``FeedbackClientError/userTokenIdentityMismatch(message:requestId:)``
    /// when retried for the same Clerk account and `userToken` cohort (if
    /// either changed, re-read and re-evaluate attributes instead of replaying).
    ///
    /// - Parameters:
    ///   - sessionToken: Authenticated session token sent as `Authorization: Bearer …`
    ///     (blank/whitespace-only/multi-line values are rejected locally, #416).
    ///   - userToken: Anonymous user token sent as `X-User-Token`
    ///     (blank/whitespace-only/multi-line values are rejected locally, #416).
    /// - Returns: The confirmed link, including the surviving `endUserId` and
    ///   authenticated identity.
    /// - Note: Cross-origin redirects are refused so the bearer is never leaked.
    /// - Throws: ``FeedbackClientError/authenticationRequired`` (local validation
    ///   or HTTP 401), ``FeedbackClientError/forbidden(message:requestId:)`` (403),
    ///   ``FeedbackClientError/alreadyLinked(message:requestId:)`` when confirmed
    ///   to a *different* account (HTTP 409 `already_linked`),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   (HTTP 503 SEC-95), ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   (including uniform 404 for unknown/private apps, #504), or
    ///   ``FeedbackClientError/invalidResponse``.
    public func linkEndUser(
        sessionToken: String,
        userToken: String
    ) async throws -> EndUserLinkResult {
        // A blank session token would go out as `Bearer ` and can only come
        // back 401; a newline-containing one can never be carried as a
        // header value. A blank userToken would be silently dropped by
        // applyUserToken, dispatching the link with no anonymous identity
        // to attach. Fail fast locally instead (#416) — the trimmed values
        // are what get sent, so both headers always carry the same identity
        // the caller validated.
        let sessionBearer = try validatedUserToken(sessionToken)
        let identityToken = try validatedUserToken(userToken)
        var request = URLRequest(url: configuration.baseURL.appending(path: "/api/v1/me/link"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(sessionBearer)", forHTTPHeaderField: "Authorization")
        try applyCorrelationHeaders(userToken: identityToken, requestID: nextRequestID(), to: &request)
        request.httpBody = try encoder.encode(MeAppKeyPayload(appKey: configuration.appKey))

        let (data, response) = try await session.data(for: request, delegate: SameOriginRedirectLimiter())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        // The route's 401/403 mean the session is missing or the server
        // policy forbids the link; map them to the typed permission errors
        // like the sibling identity-bound endpoints (#359).
        try validateResponse(httpResponse, data: data, accepted: [200], mapsPermissionErrors: true)
        return try decodeSuccess(EndUserLinkResult.self, from: data)
    }
}
