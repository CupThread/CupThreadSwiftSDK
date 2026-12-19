import Foundation

// MARK: - Commenters

/// A commenter who recently commented on a feature request.
///
/// Returned as part of ``FeatureRequestItem/recentCommenters``;
/// the card UI renders an avatar stack from these.
public struct RecentCommenter: Codable, Equatable, Sendable {
    /// Display name of the commenter, when given.
    public let authorName: String?
    /// App-scoped pseudonymous user identifier (e.g. `u_ab12cd34ef567890abcdef1234567890`), enabling
    /// navigation to the commenter's profile. Stable within one app only —
    /// never assume a `user_` prefix or compare it across apps.
    public let clerkUserId: String?
    /// URL of the commenter's avatar image, when given.
    public let avatarUrl: String?
}

// MARK: - Feature request record (mirrors the server FeatureRequestRecord)

/// A public feature request as returned by `GET /api/v1/feature-requests`.
///
/// Grouping on the roadmap board is driven by `columnSlug`/`columnName`;
/// `status` mirrors the raw server value (historically the column slug) and
/// is kept for display only.
public struct FeatureRequestItem: Codable, Identifiable, Equatable, Sendable {
    /// Stable request id.
    public let id: String
    /// The app the request belongs to.
    public let appId: String
    /// Short summary shown as the card title.
    public let title: String
    /// Full description; may contain inline Markdown.
    public let description: String
    /// Raw server status (historically the column slug); display only.
    public let status: String
    /// Id of the board column the request sits in, when assigned.
    public let columnId: String?
    /// Slug of the board column, when assigned.
    public let columnSlug: String?
    /// Display name of the board column, when assigned.
    public let columnName: String?
    /// Hex color of the board column, when assigned (issue #628). The board
    /// columns endpoint does not publish colors, so this per-request value is
    /// the only column tint the API serves; treat it as presentation hinting
    /// from the console theme, not a stable contract.
    public let columnColor: String?
    /// Id of the tagged version, when any.
    public let versionId: String?
    /// Display label of the tagged version, when any.
    public let versionLabel: String?
    /// Version the request shipped in, once released.
    public let releasedVersion: String?
    /// Display name of the requester, when given.
    public let requesterName: String?
    /// Avatar URL of the requester, when given.
    public let requesterAvatarUrl: String?
    /// App-scoped pseudonymous user identifier of the requester (e.g.
    /// `u_ab12cd34ef567890abcdef1234567890`), when given. Stable within one app only — never assume
    /// a `user_` prefix or compare it across apps.
    public let requesterClerkId: String?
    /// Array of recent commenters.
    public let recentCommenters: [RecentCommenter]
    /// Whether there are more commenters than shown.
    public let hasMoreCommenters: Bool
    /// Whether an admin approved the request; unapproved requests show a
    /// "pending review" badge to their submitter.
    public let approved: Bool
    /// Current total vote count (in-app votes plus historical votes copied
    /// from external source providers at import time).
    public let voteCount: Int
    /// Historical votes copied from an external source provider at import time
    /// (GitHub issues/discussions, Linear, Notion, Slack), when any. Already
    /// included in ``voteCount`` (not additive on top of it).
    public let importedVotes: Int?
    /// Total number of visible comments on this request, when reported.
    public let commentCount: Int?
    /// Whether the user token of the last fetch has voted on this request.
    public let hasVoted: Bool
    /// Whether the request was submitted with the user token of the last fetch.
    public let isOwnRequest: Bool
    /// ISO-8601 creation timestamp as reported by the server.
    public let createdAt: String
    /// ISO-8601 last-update timestamp as reported by the server.
    public let updatedAt: String

    /// Human-readable stage label, preferring the board column name.
    public var stageName: String { columnName ?? status }

    /// Creates a feature request item.
    /// - Parameters:
    ///   - id: Stable request id.
    ///   - appId: The app the request belongs to.
    ///   - title: Short summary.
    ///   - description: Full description.
    ///   - status: Raw server status; display only.
    ///   - columnId: Id of the board column, if assigned.
    ///   - columnSlug: Slug of the board column, if assigned.
    ///   - columnName: Display name of the board column, if assigned.
    ///   - columnColor: Hex color of the board column, if assigned.
    ///   - versionId: Id of the tagged version, if any.
    ///   - versionLabel: Label of the tagged version, if any.
    ///   - releasedVersion: Version the request shipped in, if released.
    ///   - requesterName: Requester display name, if given.
    ///   - requesterAvatarUrl: Avatar URL of the requester, if available.
    ///   - requesterClerkId: App-scoped pseudonymous user id of the requester, if available.
    ///   - recentCommenters: Recent commenters on this request.
    ///   - hasMoreCommenters: Whether more commenters exist beyond the list.
    ///   - approved: Whether the request passed admin review.
    ///   - voteCount: Current total vote count (including imported historical votes).
    ///   - importedVotes: Historical votes copied from a source provider at import time, if any.
    ///   - hasVoted: Whether the requesting user has voted.
    ///   - isOwnRequest: Whether the requesting user submitted this request.
    ///   - createdAt: ISO-8601 creation timestamp.
    ///   - updatedAt: ISO-8601 last-update timestamp.
    ///   - commentCount: Total number of visible comments on this request,
    ///     when reported.
    public init(
        id: String,
        appId: String,
        title: String,
        description: String,
        status: String,
        columnId: String? = nil,
        columnSlug: String? = nil,
        columnName: String? = nil,
        columnColor: String? = nil,
        versionId: String? = nil,
        versionLabel: String? = nil,
        releasedVersion: String? = nil,
        requesterName: String? = nil,
        requesterAvatarUrl: String? = nil,
        requesterClerkId: String? = nil,
        recentCommenters: [RecentCommenter] = [],
        hasMoreCommenters: Bool = false,
        approved: Bool,
        voteCount: Int,
        importedVotes: Int? = nil,
        hasVoted: Bool,
        isOwnRequest: Bool,
        createdAt: String,
        updatedAt: String,
        commentCount: Int? = nil
    ) {
        self.id = id
        self.appId = appId
        self.title = title
        self.description = description
        self.status = status
        self.columnId = columnId
        self.columnSlug = columnSlug
        self.columnName = columnName
        self.columnColor = columnColor
        self.versionId = versionId
        self.versionLabel = versionLabel
        self.releasedVersion = releasedVersion
        self.requesterName = requesterName
        self.requesterAvatarUrl = requesterAvatarUrl
        self.requesterClerkId = requesterClerkId
        self.recentCommenters = recentCommenters
        self.hasMoreCommenters = hasMoreCommenters
        self.approved = approved
        self.voteCount = max(0, voteCount)
        self.importedVotes = importedVotes
        self.hasVoted = hasVoted
        self.isOwnRequest = isOwnRequest
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.commentCount = commentCount
    }

    func withVoteState(voted: Bool, count: Int) -> FeatureRequestItem {
        FeatureRequestItem(
            id: id,
            appId: appId,
            title: title,
            description: description,
            status: status,
            columnId: columnId,
            columnSlug: columnSlug,
            columnName: columnName,
            columnColor: columnColor,
            versionId: versionId,
            versionLabel: versionLabel,
            releasedVersion: releasedVersion,
            requesterName: requesterName,
            requesterAvatarUrl: requesterAvatarUrl,
            requesterClerkId: requesterClerkId,
            recentCommenters: recentCommenters,
            hasMoreCommenters: hasMoreCommenters,
            approved: approved,
            voteCount: max(0, count),
            importedVotes: importedVotes,
            hasVoted: voted,
            isOwnRequest: isOwnRequest,
            createdAt: createdAt,
            updatedAt: updatedAt,
            commentCount: commentCount
        )
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.appId = try container.decode(String.self, forKey: .appId)
        self.title = try container.decode(String.self, forKey: .title)
        self.description = try container.decode(String.self, forKey: .description)
        self.status = try container.decode(String.self, forKey: .status)
        self.columnId = try container.decodeIfPresent(String.self, forKey: .columnId)
        self.columnSlug = try container.decodeIfPresent(String.self, forKey: .columnSlug)
        self.columnName = try container.decodeIfPresent(String.self, forKey: .columnName)
        self.columnColor = try container.decodeIfPresent(String.self, forKey: .columnColor)
        self.versionId = try container.decodeIfPresent(String.self, forKey: .versionId)
        self.versionLabel = try container.decodeIfPresent(String.self, forKey: .versionLabel)
        self.releasedVersion = try container.decodeIfPresent(String.self, forKey: .releasedVersion)
        self.requesterName = try container.decodeIfPresent(String.self, forKey: .requesterName)
        self.requesterAvatarUrl = try container.decodeIfPresent(String.self, forKey: .requesterAvatarUrl)
        self.requesterClerkId = try container.decodeIfPresent(String.self, forKey: .requesterClerkId)
        self.recentCommenters = try container.decodeIfPresent([RecentCommenter].self, forKey: .recentCommenters) ?? []
        self.hasMoreCommenters = try container.decodeIfPresent(Bool.self, forKey: .hasMoreCommenters) ?? false
        self.approved = try container.decodeIfPresent(Bool.self, forKey: .approved) ?? false
        self.voteCount = max(0, try container.decodeIfPresent(Int.self, forKey: .voteCount) ?? 0)
        self.importedVotes = try container.decodeIfPresent(Int.self, forKey: .importedVotes)
        self.commentCount = try container.decodeIfPresent(Int.self, forKey: .commentCount)
        self.hasVoted = try container.decodeIfPresent(Bool.self, forKey: .hasVoted) ?? false
        self.isOwnRequest = try container.decodeIfPresent(Bool.self, forKey: .isOwnRequest) ?? false
        self.createdAt = try container.decode(String.self, forKey: .createdAt)
        self.updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case id, appId, title, description, status
        case columnId, columnSlug, columnName, columnColor, versionId, versionLabel
        case releasedVersion, requesterName, requesterAvatarUrl, requesterClerkId
        case recentCommenters, hasMoreCommenters, approved, voteCount, importedVotes
        case hasVoted, isOwnRequest, createdAt, updatedAt
        case commentCount
    }
}

// MARK: - Submit draft

/// A new feature request as typed by the end user, before submission.
public struct FeatureRequestDraft: Equatable, Sendable {
    /// Short summary; shown as the request's title.
    public var title: String
    /// Full description of the idea or problem.
    public var description: String
    /// Optional display name; empty submits anonymously.
    public var requesterName: String

    /// Creates a draft. All fields default to empty.
    /// - Parameters:
    ///   - title: Short summary.
    ///   - description: Full description.
    ///   - requesterName: Optional display name.
    public init(title: String = "", description: String = "", requesterName: String = "") {
        self.title = title
        self.description = description
        self.requesterName = requesterName
    }

    /// Whether the draft holds anything the user typed.
    public var hasContent: Bool {
        let whitespace = CharacterSet.whitespacesAndNewlines
        if !title.trimmingCharacters(in: whitespace).isEmpty { return true }
        if !description.trimmingCharacters(in: whitespace).isEmpty { return true }
        return !requesterName.trimmingCharacters(in: whitespace).isEmpty
    }
}

// MARK: - Server responses

/// Response to ``FeedbackClient/submitFeatureRequest(_:userToken:turnstileToken:)``.
public struct FeatureRequestSubmissionResult: Codable, Equatable, Sendable {
    /// Id of the newly created request.
    public let featureRequestId: String
    /// Whether the request awaits admin approval before becoming public.
    public let pending: Bool
}

/// Non-fatal warning envelope attached to an otherwise successful vote
/// response (`VoteResponse.warning` in the public API schema).
///
/// A warning never means the vote failed — it is returned with HTTP 200 and
/// the vote is recorded. The server currently emits two codes:
///
/// - `email_not_verified` (``VoteWarning/isEmailNotVerified``) on boards
///   that require signed-in voting when the requested ship-notification
///   email is not one of the signed-in session's verified addresses.
/// - `ship_notify_verification_failed`
///   (``VoteWarning/isShipNotifyVerificationFailed``) when an anonymous
///   vote carries a `shipNotifyEmail` but the request's human verification
///   (Cloudflare Turnstile) was missing or rejected.
///
/// In both cases no ship-notification consent is stored and no confirmation
/// email is sent. Codes are plain strings so future server-side codes
/// decode unchanged and keep their message for diagnostics.
public struct VoteWarning: Decodable, Equatable, Sendable {
    /// The code the server emits when a requested ship-notification email is
    /// not bound to the signed-in session.
    public static let emailNotVerifiedCode = "email_not_verified"
    /// The code the server emits when an anonymous vote's requested
    /// ship-notification opt-in fails its human-verification (Turnstile)
    /// gate: the vote is recorded, but no consent row is stored and no
    /// confirmation email is sent (issue #626).
    public static let shipNotifyVerificationFailedCode = "ship_notify_verification_failed"

    /// Machine-readable warning code (e.g. `email_not_verified`). Branch on
    /// this rather than on ``message``.
    public let code: String
    /// Raw server explanation (the wire field is named `error`). Like the
    /// submission receipt's `warning` (#30, #198), it is diagnostics-oriented
    /// — for security and localization it must never be rendered in
    /// user-facing UI.
    public let message: String

    /// Whether this is the `email_not_verified` warning: the vote was saved,
    /// but the requested ship-notification email was rejected, so no
    /// notification consent was stored.
    public var isEmailNotVerified: Bool { code == Self.emailNotVerifiedCode }

    /// Whether this is the `ship_notify_verification_failed` warning: the
    /// vote was saved, but the requested ship-notification opt-in failed its
    /// human-verification gate, so no notification consent was stored (issue
    /// #626). This is "opt-in refused (verification)" — distinct from a
    /// failed vote, which a warning never signals.
    public var isShipNotifyVerificationFailed: Bool {
        code == Self.shipNotifyVerificationFailedCode
    }

    /// Creates a vote warning.
    /// - Parameters:
    ///   - code: Machine-readable warning code.
    ///   - message: Raw server explanation (wire field `error`).
    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(String.self, forKey: .code)
        message = try container.decodeIfPresent(String.self, forKey: .error) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case code, error
    }
}

/// Response to ``FeedbackClient/castVote(featureRequestId:userToken:shipNotifyEmail:turnstileToken:)``,
/// ``FeedbackClient/removeVote(featureRequestId:userToken:)``, or
/// ``FeedbackClient/toggleVote(featureRequestId:userToken:shipNotifyEmail:turnstileToken:)``.
public struct VoteResult: Decodable, Equatable, Sendable {
    /// The user's vote state after the operation.
    public let voted: Bool
    /// The request's authoritative vote count after the operation.
    public let voteCount: Int
    /// Historical votes copied from an external source provider at import time, when any.
    public let importedVotes: Int?
    /// Non-fatal warning from the server, when present.
    ///
    /// The vote itself always succeeds when one is attached. The server emits
    /// a warning when a `shipNotifyEmail` opt-in could not be recorded: on
    /// boards that require signed-in voting, when the address is not one of
    /// the signed-in session's verified addresses
    /// (``VoteWarning/isEmailNotVerified``), or on an anonymous vote whose
    /// human verification was missing or rejected
    /// (``VoteWarning/isShipNotifyVerificationFailed``). Built-in
    /// ``FeatureRequestsView`` flows never send that field, so they never
    /// receive one; the field is decoded for callers that opt in via
    /// ``FeedbackClient/castVote(featureRequestId:userToken:shipNotifyEmail:turnstileToken:)``
    /// or that post votes through their own transport. Branch on
    /// ``VoteWarning/code`` (see the per-code predicates).
    public let warning: VoteWarning?

    /// Creates a vote result.
    /// - Parameters:
    ///   - voted: The user's vote state after the operation.
    ///   - voteCount: The request's authoritative vote count after the operation.
    ///   - importedVotes: Historical votes copied from an external source provider at import time, if any.
    ///   - warning: Non-fatal server warning, if any.
    public init(voted: Bool, voteCount: Int, importedVotes: Int? = nil, warning: VoteWarning? = nil) {
        self.voted = voted
        self.voteCount = voteCount
        self.importedVotes = importedVotes
        self.warning = warning
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Older deployments answer `voted`; the OpenAPI schema names it
        // `hasVoted`. Accept both.
        voted = try container.decodeIfPresent(Bool.self, forKey: .voted)
            ?? container.decodeIfPresent(Bool.self, forKey: .hasVoted)
            ?? false
        voteCount = try container.decodeIfPresent(Int.self, forKey: .voteCount) ?? 0
        importedVotes = try container.decodeIfPresent(Int.self, forKey: .importedVotes)
        warning = try container.decodeIfPresent(VoteWarning.self, forKey: .warning)
    }

    private enum CodingKeys: String, CodingKey {
        case voted, hasVoted, voteCount, importedVotes, warning
    }
}

// MARK: - List response

/// Response to ``FeedbackClient/fetchFeatureRequests(userToken:limit:offset:versionId:query:cursor:)``.
public struct ListFeatureRequestsResult: Decodable, Sendable {
    /// One page of requests matching the query and filters.
    public let requests: [FeatureRequestItem]
    /// Total number of matching requests, independent of pagination.
    public let total: Int
    /// Whether another page exists. Only meaningful for cursor-based
    /// requests (see ``nextCursor``); `false` when the server omits it.
    public let hasMore: Bool
    /// Opaque keyset cursor for the next page; pass it back as the `cursor`
    /// parameter instead of building deep offsets. `nil` on the last page.
    public let nextCursor: String?

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requests = try container.decode([FeatureRequestItem].self, forKey: .requests)
        total = try container.decodeIfPresent(Int.self, forKey: .total) ?? 0
        hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        nextCursor = try container.decodeIfPresent(String.self, forKey: .nextCursor)
    }

    init(requests: [FeatureRequestItem], total: Int, hasMore: Bool, nextCursor: String?) {
        self.requests = requests
        self.total = total
        self.hasMore = hasMore
        self.nextCursor = nextCursor
    }

    private enum CodingKeys: String, CodingKey {
        case requests, total, hasMore, nextCursor
    }
}

// MARK: - Single request response

/// Response to ``FeedbackClient/fetchFeatureRequest(id:userToken:appKey:)`` (`GET /api/v1/feature-requests/{id}`).
public struct FeatureRequestResponse: Decodable, Equatable, Sendable {
    /// The requested feature request.
    public let request: FeatureRequestItem

    /// Creates a single feature request response envelope.
    /// - Parameter request: The requested feature request.
    public init(request: FeatureRequestItem) {
        self.request = request
    }
}

/// Convenience alias matching the SDK result naming convention.
public typealias SingleFeatureRequestResult = FeatureRequestResponse
