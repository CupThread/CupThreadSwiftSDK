// swiftlint:disable file_length
import Foundation

// MARK: - Resource protection (GET /api/v1/public/resource-protection)

/// The deployment-wide availability signal for optional managed images.
///
/// Returned by ``FeedbackClient/fetchResourceProtection()``. When
/// ``ResourceProtectionStatus/optionalImagesDisabled`` is `true`, SDK views
/// render their local placeholders without requesting optional avatars and
/// app icons. The signal is informational: essential content behavior is
/// unchanged, and a temporary image outage can still surface independently
/// as HTTP 503.
public struct ResourceProtectionStatus: Codable, Equatable, Sendable {
    /// Whether optional managed images are temporarily disabled.
    public let optionalImagesDisabled: Bool

    /// Creates the resource-protection payload.
    public init(optionalImagesDisabled: Bool) {
        self.optionalImagesDisabled = optionalImagesDisabled
    }
}

// MARK: - Public app config (GET /api/v1/public/config/{appKey})

/// The app's public configuration, mirrored from `PublicAppConfig` in `@cupthread/shared`.
///
/// Returned by ``FeedbackClient/fetchAppConfig()``. Most fields mirror
/// console settings; the `allowAnonymous*` flags describe what end users may
/// do without signing in, and ``sdk`` carries the theme/feature/overlay
/// configuration the native SDK applies.
public struct PublicAppConfig: Codable, Equatable, Sendable {
    /// CupThread's internal id for the app.
    public let appId: String
    /// The app key the config was fetched with.
    public let appKey: String
    /// URL-safe slug used in CupThread web links.
    public let slug: String
    /// URL-safe slug of the workspace owning the app.
    ///
    /// Forms the first path segment of the portal's share URLs
    /// (`/{workspaceSlug}/{appSlug}/requests/{requestId}`); the user-profile
    /// payloads carry the same value. Required and non-null on the wire.
    public let workspaceSlug: String
    /// The app's display name.
    public let name: String
    /// App Store or download page URL, when configured.
    public let storeUrl: URL?
    /// Kind of store behind `storeUrl` (e.g. `"app_store"`), when configured.
    public let storeKind: String?
    /// Direct App Store listing URL, when configured.
    ///
    /// Per-store refinement of `storeUrl`/`storeKind`; mirrored so the config
    /// round-trips losslessly. Native SDK surfaces do not open store links.
    public let appStoreUrl: URL?
    /// Direct Google Play listing URL, when configured.
    ///
    /// Per-store refinement of `storeUrl`/`storeKind`; mirrored so the config
    /// round-trips losslessly. Native SDK surfaces do not open store links.
    public let googlePlayUrl: URL?
    /// The app's icon, when uploaded to the console.
    public let iconUrl: URL?
    /// The app's public website URL, when configured (Web / Universal apps).
    /// Native SDK surfaces do not render it; mirrored for schema completeness.
    public let websiteUrl: URL?
    /// Whether the public web portal hides CupThread branding (logo/title).
    /// Native SDK surfaces are unaffected; mirrored for schema completeness.
    public let hideSiteBranding: Bool
    /// External website origins allowed to embed the app's public portal
    /// pages in an iframe (`frame-ancestors`), when the tenant configured at
    /// least one; `nil` means portal embedding is disabled everywhere.
    ///
    /// Each entry is an exact `https://` origin (no path, query, fragment,
    /// userinfo, or wildcard host; optional non-443 port), as enforced by the
    /// console. This is a portal/web concern — native SDK behavior is
    /// unaffected; mirrored so the config round-trips losslessly.
    public let allowedEmbedOrigins: [String]?
    /// Whether the app's public pages (roadmap, changelog) are visible at all.
    ///
    /// Since the September 2026 API sync, the config endpoints answer a
    /// private app with `404` — the same body as an unknown app key — instead
    /// of a `200` payload with `allowPublic: false`, so a successfully decoded
    /// ``PublicAppConfig`` always carries `true`. The field is kept for schema
    /// parity with the server's `PublicAppConfig`.
    public let allowPublic: Bool
    /// Platforms the console allows feedback from; empty means unrestricted.
    ///
    /// Known platforms are projected to ``FeedbackPlatform``; unknown platform
    /// values from newer console versions are accessible via ``allowedPlatformValues``.
    public let allowedPlatforms: [FeedbackPlatform]
    /// Raw platform strings as reported by the console, preserving any platforms unknown to this SDK version.
    public let allowedPlatformValues: [String]
    /// Largest accepted attachment upload in bytes; defaults to 20 MB.
    public let maxAttachmentBytes: Int
    /// Whether signed-out users may browse the roadmap board.
    public let allowAnonymousRoadmap: Bool
    /// Whether signed-out users may vote on feature requests.
    public let allowAnonymousVote: Bool
    /// Whether developers require human verification (Cloudflare Turnstile token) for anonymous votes.
    public let requireAnonymousVoteTurnstile: Bool
    /// Public Cloudflare Turnstile widget configuration, when the deployment
    /// publishes one (SaaS #1052).
    ///
    /// Present only when a public site key is configured, so
    /// `config.turnstile?.siteKey` doubles as the "this deployment can serve
    /// the hosted challenge page" signal. Absent — or carrying a `nil`
    /// site key — means intake on a gated deployment needs a host-supplied
    /// token from the `turnstileTokenProvider`.
    public let turnstile: TurnstileConfig?
    /// Whether signed-out users may submit feedback.
    public let allowAnonymousFeedback: Bool
    /// Whether signed-out users may read the changelog. `false` makes
    /// ``FeedbackClient/fetchChangelog(maxPages:)`` throw
    /// ``FeedbackClientError/authenticationRequired``.
    public let allowAnonymousChangelog: Bool
    /// Theme, feature flags, and overlay copy configured in the console.
    public let sdk: SdkAppearance

    private enum CodingKeys: String, CodingKey {
        case appId
        case appKey
        case slug
        case workspaceSlug
        case name
        case storeUrl
        case storeKind
        case appStoreUrl
        case googlePlayUrl
        case iconUrl
        case websiteUrl
        case hideSiteBranding
        case allowedEmbedOrigins
        case allowPublic
        case allowedPlatforms
        case maxAttachmentBytes
        case allowAnonymousRoadmap
        case allowAnonymousVote
        case requireAnonymousVoteTurnstile
        case turnstile
        case allowAnonymousFeedback
        case allowAnonymousChangelog
        case sdk
    }

    public init(
        appId: String,
        appKey: String,
        slug: String,
        workspaceSlug: String = "",
        name: String,
        storeUrl: URL? = nil,
        storeKind: String? = nil,
        appStoreUrl: URL? = nil,
        googlePlayUrl: URL? = nil,
        iconUrl: URL? = nil,
        websiteUrl: URL? = nil,
        hideSiteBranding: Bool = false,
        allowedEmbedOrigins: [String]? = nil,
        allowPublic: Bool = true,
        allowedPlatforms: [FeedbackPlatform]? = nil,
        allowedPlatformValues: [String] = [],
        maxAttachmentBytes: Int = 20_000_000,
        allowAnonymousRoadmap: Bool = true,
        allowAnonymousVote: Bool = true,
        requireAnonymousVoteTurnstile: Bool = false,
        turnstile: TurnstileConfig? = nil,
        allowAnonymousFeedback: Bool = true,
        allowAnonymousChangelog: Bool = true,
        sdk: SdkAppearance = .defaults
    ) {
        self.appId = appId
        self.appKey = appKey
        self.slug = slug
        self.workspaceSlug = workspaceSlug
        self.name = name
        self.storeUrl = storeUrl
        self.storeKind = storeKind
        self.appStoreUrl = appStoreUrl
        self.googlePlayUrl = googlePlayUrl
        self.iconUrl = iconUrl
        self.websiteUrl = websiteUrl
        self.hideSiteBranding = hideSiteBranding
        self.allowedEmbedOrigins = allowedEmbedOrigins
        self.allowPublic = allowPublic
        if let allowedPlatforms {
            self.allowedPlatforms = allowedPlatforms
            self.allowedPlatformValues = allowedPlatformValues.isEmpty ? allowedPlatforms.map(\.rawValue) : allowedPlatformValues
        } else {
            self.allowedPlatformValues = allowedPlatformValues
            self.allowedPlatforms = allowedPlatformValues.compactMap { FeedbackPlatform(rawValue: $0) }
        }
        self.maxAttachmentBytes = maxAttachmentBytes
        self.allowAnonymousRoadmap = allowAnonymousRoadmap
        self.allowAnonymousVote = allowAnonymousVote
        self.requireAnonymousVoteTurnstile = requireAnonymousVoteTurnstile
        self.turnstile = turnstile
        self.allowAnonymousFeedback = allowAnonymousFeedback
        self.allowAnonymousChangelog = allowAnonymousChangelog
        self.sdk = sdk
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appId = try container.decode(String.self, forKey: .appId)
        appKey = try container.decode(String.self, forKey: .appKey)
        slug = try container.decode(String.self, forKey: .slug)
        // Required and non-null on the wire (like appId/appKey/slug), so a
        // missing key surfaces contract drift instead of decoding to a sentinel.
        workspaceSlug = try container.decode(String.self, forKey: .workspaceSlug)
        name = try container.decode(String.self, forKey: .name)
        storeUrl = try container.decodeIfPresent(URL.self, forKey: .storeUrl)
        storeKind = try container.decodeIfPresent(String.self, forKey: .storeKind)
        appStoreUrl = try container.decodeIfPresent(URL.self, forKey: .appStoreUrl)
        googlePlayUrl = try container.decodeIfPresent(URL.self, forKey: .googlePlayUrl)
        iconUrl = try container.decodeIfPresent(URL.self, forKey: .iconUrl)
        websiteUrl = try container.decodeIfPresent(URL.self, forKey: .websiteUrl)
        hideSiteBranding = try container.decodeIfPresent(Bool.self, forKey: .hideSiteBranding) ?? false
        allowedEmbedOrigins = try container.decodeIfPresent([String].self, forKey: .allowedEmbedOrigins)
        allowPublic = try container.decodeIfPresent(Bool.self, forKey: .allowPublic) ?? true
        let platformStrings = try container.decodeIfPresent([String].self, forKey: .allowedPlatforms) ?? []
        allowedPlatformValues = platformStrings
        allowedPlatforms = platformStrings.compactMap { FeedbackPlatform(rawValue: $0) }
        maxAttachmentBytes = try container.decodeIfPresent(Int.self, forKey: .maxAttachmentBytes) ?? 20_000_000
        allowAnonymousRoadmap = try container.decodeIfPresent(Bool.self, forKey: .allowAnonymousRoadmap) ?? true
        allowAnonymousVote = try container.decodeIfPresent(Bool.self, forKey: .allowAnonymousVote) ?? true
        requireAnonymousVoteTurnstile = try container.decodeIfPresent(Bool.self, forKey: .requireAnonymousVoteTurnstile) ?? false
        turnstile = try container.decodeIfPresent(TurnstileConfig.self, forKey: .turnstile)?.cleaned()
        allowAnonymousFeedback = try container.decodeIfPresent(Bool.self, forKey: .allowAnonymousFeedback) ?? true
        allowAnonymousChangelog = try container.decodeIfPresent(Bool.self, forKey: .allowAnonymousChangelog) ?? true
        sdk = try container.decodeIfPresent(SdkAppearance.self, forKey: .sdk) ?? .defaults
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(appId, forKey: .appId)
        try container.encode(appKey, forKey: .appKey)
        try container.encode(slug, forKey: .slug)
        try container.encode(workspaceSlug, forKey: .workspaceSlug)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(storeUrl, forKey: .storeUrl)
        try container.encodeIfPresent(storeKind, forKey: .storeKind)
        try container.encodeIfPresent(appStoreUrl, forKey: .appStoreUrl)
        try container.encodeIfPresent(googlePlayUrl, forKey: .googlePlayUrl)
        try container.encodeIfPresent(iconUrl, forKey: .iconUrl)
        try container.encodeIfPresent(websiteUrl, forKey: .websiteUrl)
        try container.encode(hideSiteBranding, forKey: .hideSiteBranding)
        try container.encodeIfPresent(allowedEmbedOrigins, forKey: .allowedEmbedOrigins)
        try container.encode(allowPublic, forKey: .allowPublic)
        try container.encode(allowedPlatformValues, forKey: .allowedPlatforms)
        try container.encode(maxAttachmentBytes, forKey: .maxAttachmentBytes)
        try container.encode(allowAnonymousRoadmap, forKey: .allowAnonymousRoadmap)
        try container.encode(allowAnonymousVote, forKey: .allowAnonymousVote)
        try container.encode(requireAnonymousVoteTurnstile, forKey: .requireAnonymousVoteTurnstile)
        try container.encodeIfPresent(turnstile, forKey: .turnstile)
        try container.encode(allowAnonymousFeedback, forKey: .allowAnonymousFeedback)
        try container.encode(allowAnonymousChangelog, forKey: .allowAnonymousChangelog)
        try container.encode(sdk, forKey: .sdk)
    }
}

// MARK: - Board columns (GET /api/v1/public/columns/{appKey})

/// A roadmap board column, as configured in the CupThread console.
///
/// Returned by ``FeedbackClient/fetchColumns()``; ``RoadmapBoardView`` groups
/// feature requests by these columns.
public struct BoardColumn: Codable, Equatable, Identifiable, Sendable {
    /// The column's role on the board.
    public enum Kind: String, Codable, Sendable {
        /// System column for requests awaiting admin approval.
        case pendingReview = "pending_review"
        /// A regular, admin-created column.
        case normal
        /// System column for shipped requests.
        case done

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Kind(rawValue: raw) ?? .normal
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    /// Stable id used for grouping and selection.
    public let id: String
    /// The app the column belongs to.
    public let appId: String
    /// Display name shown as the column header.
    public let name: String
    /// URL-safe identifier; `StageStyle` heuristics also peek at it.
    public let slug: String
    /// Sort order within the board, lowest first.
    public let position: Int
    /// Whether the console currently shows this column publicly.
    public let isVisible: Bool
    /// Whether the column is one of the console-managed system columns.
    public let isSystem: Bool
    /// The column's role on the board.
    public let kind: Kind
    /// ISO-8601 creation timestamp as reported by the server.
    public let createdAt: String
    /// ISO-8601 last-update timestamp as reported by the server.
    public let updatedAt: String
}

struct ListColumnsResponse: Codable, Sendable {
    let columns: [BoardColumn]
}

// MARK: - App versions (GET /api/v1/public/versions/{appKey})

/// A named release (or planned release) of the app.
///
/// Returned by ``FeedbackClient/fetchVersions()``;
/// ``FeatureRequestsView`` uses versions as a filter, and requests carry a
/// matching `versionId`/`versionLabel` pair when they are tagged.
public struct AppVersion: Codable, Equatable, Identifiable, Sendable {
    /// Stable id used as the filter value.
    public let id: String
    /// The app the version belongs to.
    public let appId: String
    /// Display label, e.g. `"2.1"`.
    public let label: String
    /// Sort order within the version list, lowest first.
    public let position: Int
    /// Whether the version has shipped.
    public let released: Bool
    /// Release date as reported by the server, when released.
    public let releasedAt: String?
    /// Release note copy, when written.
    public let description: String?
    /// ISO-8601 creation timestamp as reported by the server.
    public let createdAt: String
    /// ISO-8601 last-update timestamp as reported by the server.
    public let updatedAt: String
}

struct ListVersionsResponse: Codable, Sendable {
    let versions: [AppVersion]
}

// MARK: - Client extensions

extension FeedbackClient {

    /// Fetches the app's public configuration (visibility flags, allowed platforms, attachment limit).
    ///
    /// This is also the request that carries the ``SdkAppearance`` (theme,
    /// feature flags, overlay copy) applied by ``CupThreadTheme`` and every
    /// SDK view. This call always hits the network; use
    /// ``FeedbackClient/cachedAppConfig()`` to read through the shared
    /// short-TTL cache instead.
    /// - Returns: The app's current public configuration.
    /// - Throws: ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   — with status 404 for an unknown app key or for a private
    ///   (non-public) app, which the API answers identically with
    ///   `"App not found"` — or ``FeedbackClientError/invalidResponse``.
    public func fetchAppConfig() async throws -> PublicAppConfig {
        try await get("/api/v1/public/config/\(configuration.appKey)")
    }

    /// Fetches the app's public configuration through the client's shared
    /// short-TTL cache.
    ///
    /// Equivalent to ``FeedbackClient/fetchAppConfig()``, except that
    /// concurrent callers coalesce into a single request and reads within the
    /// TTL window reuse the last response. The SDK's own surfaces resolve
    /// their console configuration through this method — ``CupThreadTheme``,
    /// per-surface gating, the feedback composer's attachment limit, and the
    /// changelog overlay — so presenting any number of surfaces costs at most
    /// one configuration GET per window per client. The response is also
    /// written to the last-good on-disk cache, and a failed refresh throws
    /// the same errors as ``FeedbackClient/fetchAppConfig()``.
    /// - Returns: The app's current public configuration (fresh, or cached
    ///   within the TTL window).
    /// - Throws: The same errors as ``FeedbackClient/fetchAppConfig()`` when
    ///   the window has expired and the refresh fails.
    public func cachedAppConfig() async throws -> PublicAppConfig {
        try await configStore.config { [self] in try await fetchAppConfig() }
    }

    /// Fetches the deployment-wide availability signal for optional managed
    /// images.
    ///
    /// When `optionalImagesDisabled` is `true`, SDK views use their local
    /// placeholders without fetching optional avatars and app icons. The
    /// signal does not gate essential content and does not guarantee a
    /// spending cap.
    /// - Returns: The current resource-protection state.
    /// - Throws: ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   for a non-2xx response, including 404 before the API capability is
    ///   deployed, or ``FeedbackClientError/invalidResponse`` for a malformed
    ///   2xx payload.
    public func fetchResourceProtection() async throws -> ResourceProtectionStatus {
        try await get("/api/v1/public/resource-protection")
    }

    func resolveOptionalImagesDisabled(forceRefresh: Bool = false) async -> Bool? {
        await configStore.optionalImagesDisabled(forceRefresh: forceRefresh) { [self] in
            try await fetchResourceProtection().optionalImagesDisabled
        }
    }

    /// Fetches the visible roadmap board columns, ordered by position.
    /// When configured with an authentication provider, the signed-in user's
    /// bearer token is attached as `Authorization: Bearer …` so board columns
    /// load when `allowAnonymousRoadmap = false`.
    /// - Returns: The board's visible columns, sorted by ``BoardColumn/position``.
    /// - Throws: ``FeedbackClientError/authenticationRequired`` when anonymous
    ///   roadmap access is disabled for the app or when a presented Clerk
    ///   session belongs to a banned, locked, or deleted account (HTTP 401,
    ///   SEC-94 — discard a stored Clerk session only when this request
    ///   presented it and your Clerk integration confirms it was rejected;
    ///   otherwise treat as signed-out/retry),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   when the API cannot verify a presented Clerk session (HTTP 503,
    ///   SEC-95 — honor ``FeedbackClientError/retryAfter`` with backoff),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` — deploy-skew
    ///   defense only (SaaS#1171 removed the disabled-app 403),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)`` when the shared per-client read
    ///   budget is exhausted (HTTP 429 — retryable after a short back-off),
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   with status 404 for an unknown `appKey` or a disabled app — both
    ///   answer the same `"App not found"` envelope (existence hiding,
    ///   SaaS#1171) — or ``FeedbackClientError/invalidResponse``.
    public func fetchColumns() async throws -> [BoardColumn] {
        let response: ListColumnsResponse = try await get(
            "/api/v1/public/columns/\(configuration.appKey)",
            mapsPermissionErrors: true
        )
        return response.columns.sorted {
            if $0.position != $1.position {
                return $0.position < $1.position
            }
            return $0.id < $1.id
        }
    }

    /// Fetches the app's versions, ordered by position.
    /// When configured with an authentication provider, the signed-in user's
    /// bearer token is attached as `Authorization: Bearer …` so versions
    /// load when `allowAnonymousRoadmap = false`.
    /// - Returns: Released and planned versions, sorted by ``AppVersion/position``.
    /// - Throws: ``FeedbackClientError/authenticationRequired`` when anonymous
    ///   roadmap access is disabled for the app or when a presented Clerk
    ///   session belongs to a banned, locked, or deleted account (HTTP 401,
    ///   SEC-94 — discard a stored Clerk session only when this request
    ///   presented it and your Clerk integration confirms it was rejected;
    ///   otherwise treat as signed-out/retry),
    ///   ``FeedbackClientError/serviceUnavailable(message:retryAfter:requestId:)``
    ///   when the API cannot verify a presented Clerk session (HTTP 503,
    ///   SEC-95 — honor ``FeedbackClientError/retryAfter`` with backoff),
    ///   ``FeedbackClientError/forbidden(message:requestId:)`` — deploy-skew
    ///   defense only (SaaS#1171 removed the disabled-app 403),
    ///   ``FeedbackClientError/rateLimited(message:requestId:)`` when the shared per-client read
    ///   budget is exhausted (HTTP 429 — retryable after a short back-off),
    ///   ``FeedbackClientError/unexpectedStatus(code:message:requestId:)``
    ///   with status 404 for an unknown `appKey` or a disabled app — both
    ///   answer the same `"App not found"` envelope (existence hiding,
    ///   SaaS#1171) — or ``FeedbackClientError/invalidResponse``.
    public func fetchVersions() async throws -> [AppVersion] {
        let response: ListVersionsResponse = try await get(
            "/api/v1/public/versions/\(configuration.appKey)",
            mapsPermissionErrors: true
        )
        return response.versions.sorted {
            if $0.position != $1.position {
                return $0.position < $1.position
            }
            return $0.id < $1.id
        }
    }

    private func get<T: Decodable>(
        _ path: String,
        mapsPermissionErrors: Bool = false
    ) async throws -> T {
        var request = URLRequest(url: configuration.baseURL.appending(path: path))
        request.httpMethod = "GET"
        try applyCorrelationHeaders(userToken: nil, requestID: nextRequestID(), to: &request)
        await applyBearerToken(to: &request)

        let (data, response) = try await session.data(for: request, delegate: SameOriginRedirectLimiter())
        guard let httpResponse = response as? HTTPURLResponse else {
            throw FeedbackClientError.invalidResponse
        }
        try validateResponse(
            httpResponse,
            data: data,
            accepted: [200],
            mapsPermissionErrors: mapsPermissionErrors
        )
        return try decodeSuccess(T.self, from: data)
    }
}

// MARK: - Permission gating predicates (issue #34)

public extension PublicAppConfig {
    /// Whether an anonymous SDK user may browse the roadmap board.
    ///
    /// Combines ``allowPublic`` (the public pages are hidden entirely) with
    /// ``allowAnonymousRoadmap``. Client gating is UX preflight — the server
    /// stays authoritative.
    var allowsAnonymousRoadmap: Bool {
        allowPublic && allowAnonymousRoadmap
    }

    /// Whether an anonymous SDK user may vote on feature requests
    /// (console switch `allowAnonymousVote`).
    ///
    /// Combines ``allowPublic`` (the public pages are hidden entirely) with
    /// ``allowAnonymousVote``. Client gating is UX preflight — the server
    /// stays authoritative.
    var allowsAnonymousVote: Bool {
        allowPublic && allowAnonymousVote
    }

    /// Whether an anonymous SDK user may submit feedback or feature requests
    /// (console switch `allowAnonymousFeedback`).
    ///
    /// Combines ``allowPublic`` (the public pages are hidden entirely) with
    /// ``allowAnonymousFeedback``. Client gating is UX preflight — the server
    /// stays authoritative.
    var allowsAnonymousFeedback: Bool {
        allowPublic && allowAnonymousFeedback
    }

    /// Whether an anonymous SDK user may read the changelog
    /// (console switch `allowAnonymousChangelog`).
    ///
    /// Combines ``allowPublic`` (the public pages are hidden entirely) with
    /// ``allowAnonymousChangelog``. Client gating is UX preflight — the server
    /// stays authoritative.
    var allowsAnonymousChangelog: Bool {
        allowPublic && allowAnonymousChangelog
    }

    /// Whether submissions reported from `platform` pass the console's
    /// platform allow-list. An empty allow-list means unrestricted.
    /// - Parameter platform: The platform a submission would report.
    /// - Returns: `false` only when the allow-list is non-empty and omits
    ///   `platform`. A raw list whose platforms are all unknown to this SDK
    ///   version counts as non-empty, so the gate stays closed — matching
    ///   the server, which would reject the submission.
    func allows(platform: FeedbackPlatform) -> Bool {
        if allowedPlatformValues.isEmpty {
            return true
        }
        return allowedPlatforms.contains(platform)
    }
}
