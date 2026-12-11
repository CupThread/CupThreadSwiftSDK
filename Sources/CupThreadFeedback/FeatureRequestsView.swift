// swiftlint:disable file_length
// One surface per file: the view's @State must stay file-private, so the
// body is organized by MARK sections rather than split across files to fit
// the size budget (same policy as the oversized test suites, .swiftlint.yml).
#if canImport(UIKit)
import UIKit
#endif
import SwiftUI

// MARK: - FeatureRequestsView

/// Browse, vote on, and submit feature requests.
///
/// iPhone, iPad, macOS, and visionOS show a card list with optimistic voting;
/// tvOS uses a focus-friendly `List`. Voting on your own requests is disabled,
/// matching the web surface.
public struct FeatureRequestsView: View {
    public let client: FeedbackClient
    public let userToken: String

    @State private var listState = FeatureRequestsListState()
    /// Load lifecycle (in-flight flag, first-verdict flag, generation). Only a
    /// completed verdict of the newest, non-cancelled load resolves it — a
    /// cancelled or superseded load writes nothing (issue #286).
    @State private var loadState = FeatureRequestsLoadState()
    @State private var loadError: String?
    @State private var isComposePresented = false
    @State private var showSubmittedBanner = false
    @State private var activeSheet: FeatureRequestsActiveSheet?

    @State private var searchText = ""
    /// Version-filter options and their load outcome (issue #285): a failed
    /// load keeps the menu reachable with a retry instead of disabling it.
    @State private var versionFilterState = VersionFilterLoadState()
    @State private var selectedVersionID: String?
    @State private var isLoadingNextPage = false
    /// Failure of the latest cursor-page ("load more") attempt. Distinct from
    /// `loadError`, which is the initial-load failure: the loaded pages stay
    /// on screen and the load-more row turns into an explicit retry.
    @State private var pageError: String?
    @State private var voteNotice: String?
    /// Transient notice for a failed reload whose results stay on screen
    /// (a reload failure never wipes already-rendered content).
    @State private var reloadNotice: String?
    /// Deduplicates admission-denial notices so repeated keystrokes during
    /// cooldown do not continuously re-trigger or restart the notice banner.
    @State private var hasEmittedAdmissionNotice = false
    /// Per-item counters incremented once a vote is *confirmed* by the
    /// server; drives the pill's success bounce/haptic so a reverted
    /// (failed) vote never fires success cues.
    @State private var voteSuccessPulses: [String: Int] = [:]
    /// Whether a request sent right now could carry the signed-in identity's
    /// bearer token. Resolved at the start of every load (issue #297, #361) — the
    /// user can sign in or out while the list is presented. Fail-closed until
    /// then: list content only renders after the first load anyway.
    @State private var isAuthenticated = false
    @State private var hasResolvedAuthentication = false
    /// The server answered `401 authentication_required` on a fetch whose
    /// preflight passed (e.g. the token expired between the check and the
    /// send): the permission placeholder replaces the list (issue #363).
    /// A verdict belongs to one load cycle and is cleared when the next one
    /// starts (BUG-42, issue #523).
    @State private var serverRejection = ServerRejectionLatch()

    @Environment(\.sdkAppConfig) private var sdkAppConfig
    /// The configuration the surface gate resolved for this presentation
    /// (issue #646). Without an ancestor ``CupThreadTheme`` the environment
    /// value stays `nil` inside this body — the gate injects below it — so the
    /// gate publishes its resolved config through
    /// ``SdkSurfaceConfigPreferenceKey`` and this state mirrors it.
    @State private var surfaceConfig: PublicAppConfig?
    private let configOverride: PublicAppConfig?

    var activeConfig: PublicAppConfig? {
        configOverride ?? sdkAppConfig ?? surfaceConfig
    }

    /// Whether the roadmap / feature requests are permitted to load: anonymous
    /// roadmap access is allowed, or the client can produce a bearer token for
    /// the current user (`nil` config fails open; the server stays authoritative).
    var isRoadmapPermitted: Bool {
        roadmapLoadPlan(
            config: activeConfig,
            supportsAuthentication: isAuthenticated
        ) == .load
    }

    /// Whether the permission verdict can be decided: either anonymous roadmap
    /// access is allowed (the verdict cannot depend on authentication) or the
    /// resolved access state is in.
    var isRoadmapVerdictResolved: Bool {
        hasResolvedAuthentication || (activeConfig?.allowsAnonymousRoadmap ?? true)
    }

    /// Whether the view must render the permission placeholder: the
    /// preflight denied a locked-down roadmap, or the server's 401 overrode a
    /// permitted one (issue #363).
    var isRoadmapPermissionBlocked: Bool {
        isSurfacePermissionBlocked(
            verdictResolved: isRoadmapVerdictResolved,
            permitted: isRoadmapPermitted,
            rejectedByServer: serverRejection.isRejected
        )
    }

    /// Whether the placeholder can offer a retry: the client-side preflight
    /// permits access, so only a stale server rejection is blocking the
    /// surface. A preflight denial cannot be resolved by another request.
    var canRetryServerRejection: Bool {
        serverRejection.isRejected && isRoadmapPermitted
    }

    /// The placeholder's retry closure, present only when another request can
    /// change the verdict (see ``canRetryServerRejection``).
    var permissionRetryAction: (@MainActor () async -> Void)? {
        guard canRetryServerRejection else { return nil }
        return { await refreshFeatureRequests() }
    }

    /// Whether the compose sheet and toolbar should offer the composer rather
    /// than the denial placeholder: anonymous submission is allowed by the
    /// console, or the client can produce a bearer token for the current user
    /// (`nil` config fails open; the server stays authoritative).
    var canCompose: Bool {
        (activeConfig?.allowsAnonymousFeedback ?? true) || isAuthenticated
    }

    /// Whether the decision to allow or deny composition has settled (issue #361):
    /// either anonymous feedback is permitted (verdict does not depend on auth)
    /// or authentication resolution has completed.
    var isComposeAccessResolved: Bool {
        hasResolvedAuthentication || (activeConfig?.allowsAnonymousFeedback ?? true)
    }

    /// Identity key for the version filter loading task (issue #285, #361).
    /// Re-evaluates when anonymous-roadmap configuration changes or when
    /// authentication resolves to permit authorized version reads.
    var versionFilterTaskKey: String {
        "\(isAuthenticated)|\(activeConfig?.allowsAnonymousRoadmap ?? true)"
    }

    var items: [FeatureRequestItem] {
        listState.items
    }

    private var votingIds: Set<String> {
        listState.votingIds
    }

    // Lifecycle accessors for the rendering branches (and view-level tests).
    var isLoading: Bool { loadState.isLoading }
    var hasLoadedOnce: Bool { loadState.hasLoadedOnce }
    var loadGeneration: Int { loadState.loadGeneration }
    /// Whether the post-submit success banner is presented (issue #270).
    var isSubmittedBannerVisible: Bool { showSubmittedBanner }

    /// The query actually sent to the server: trimmed to match the throttle's
    /// duplicate detection and capped to
    /// ``FeatureRequestSearchLimits/maxQueryLength`` (#610), so the throttle
    /// key, the wire term, and the card highlight always describe the same
    /// request — an over-long paste or deep-link term is searched as the
    /// prefix the live contract accepts instead of spending an admission
    /// slot on a guaranteed rejection.
    private var sentSearchText: String {
        FeatureRequestSearchLimits.sanitizedQuery(searchText) ?? ""
    }

    /// Creates the feature requests list.
    /// - Parameters:
    ///   - client: The shared ``FeedbackClient``.
    ///   - userToken: Anonymous token identifying this user; drives
    ///     `hasVoted` state, own-request detection, and voting.
    ///   - autoPresentCompose: Shows the submission sheet immediately on first
    ///     appearance — e.g. when the view is opened from a "Request a feature"
    ///     deep link.
    ///   - initialSearchText: Search text pre-filled before first load.
    public init(
        client: FeedbackClient,
        userToken: String,
        autoPresentCompose: Bool = false,
        initialSearchText: String = ""
    ) {
        self.client = client
        self.userToken = userToken
        self.configOverride = nil
        _isComposePresented = State(initialValue: autoPresentCompose)
        _searchText = State(initialValue: initialSearchText)
    }

    /// Any change restarts the task; while the user is typing, the leading sleep
    /// debounces server calls (a restart cancels the previous sleep). The key
    /// is the trimmed query plus the version filter — the identity the shared
    /// search throttle uses for duplicate suppression.
    private var filterKey: String {
        "features|\(activeConfig?.allowsAnonymousRoadmap ?? true)|\(sentSearchText)|\(selectedVersionID ?? "")"
    }

    /// Whether this instance already rendered the results for its current
    /// search key. The throttle's duplicate gate is shared for the lifetime
    /// of the client, so a fresh instance must not honor a skip armed by a
    /// previous presentation (issue #529).
    var hasRenderedCurrentSearchKey: Bool {
        SearchDuplicateSkipPolicy.decision(
            hasLoadedOnce: loadState.hasLoadedOnce,
            lastExecutedKey: listState.lastExecutedFilterKey,
            currentKey: filterKey
        ) == .honor
    }

    public var body: some View {
        SdkSurfaceContainer(client: client, feature: .featureRequests) {
            Group {
                if isRoadmapPermissionBlocked {
                    SdkPermissionDeniedView(
                        titleKey: "cupthread.permission.roadmap_title",
                        descriptionKey: "cupthread.permission.roadmap_description",
                        retryAction: permissionRetryAction
                    )
                } else {
                    #if os(tvOS)
                    tvList
                    #else
                    cardScroll
                    #endif
                }
            }
            .navigationTitle(CupThreadStrings.tr("cupthread.features.title"))
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $searchText, prompt: Text(CupThreadStrings.tr("cupthread.features.search_prompt")))
            // Post-submit confirmation as a top overlay (issue #270), mirroring
            // RoadmapBoardView's reloadNotice: it composes above both layouts and
            // every content state, so an empty or failed post-submit reload never
            // replaces the success banner — and tvOS's list, which has no inline
            // banner slot, still shows the confirmation.
            .overlay(alignment: .top) {
                featureRequestsSubmittedBanner(isVisible: showSubmittedBanner)
            }
            .toolbar {
                if !isRoadmapPermissionBlocked {
                    versionFilterToolbarItem
                    composeToolbarItem
                }
            }
            .sheet(isPresented: $isComposePresented) {
                composeSheetContent()
            }
            .sheet(item: $activeSheet) { sheet in
                NavigationStack {
                    switch sheet {
                    case .comments(let item):
                        CommentsView(
                            client: client,
                            userToken: userToken,
                            featureRequestId: item.id,
                            featureRequestTitle: item.title
                        )
                    case .profile(let userId):
                        UserProfileView(client: client, userId: userId)
                    }
                }
            }
            .refreshable {
                guard isRoadmapPermitted else { return }
                await refreshFeatureRequests()
            }
            // Re-keyed on the anonymous-roadmap verdict (issue #285) and
            // authentication resolution (issue #361): versions answers 401/403
            // while anonymous reads are disabled; re-attempt on config transitions
            // or when authentication resolves instead of staying stuck on the
            // first failure.
            .task(id: versionFilterTaskKey) {
                await loadVersions()
            }
            .task(id: filterKey) {
                guard !sentSearchText.isEmpty else {
                    // Plain listing: the backend does not rate-limit it, so no
                    // debounce or throttle admission is needed.
                    hasEmittedAdmissionNotice = false
                    await client.searchThrottle.resetLastAdmittedKey()
                    await loadFeatureRequests()
                    return
                }
                // Debounce keystrokes: each change restarts this task, cancelling
                // the previous sleep before it triggers a server call. The shared
                // throttle then spaces query-bearing fetches below the server's
                // 30/min per-IP search budget and skips duplicate queries.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                // A cancelled wait reaches no verdict (superseded keystroke or
                // dismissed surface): leave the content and every state flag as
                // they are.
                guard let verdict = await client.searchThrottle.admissionVerdict(key: filterKey) else { return }
                guard verdict == .admitted else {
                    // Another instance armed the shared duplicate gate for this
                    // key, or this presentation's predecessor was cancelled
                    // before rendering. This surface has no verdict for the key,
                    // so skipping would strand the first-load skeleton; clear
                    // the gate and load (issue #529).
                    if await recoversFromDuplicateSkip(verdict) {
                        await loadFeatureRequests()
                        return
                    }
                    guard let outcome = SearchAdmissionOutcome.outcome(
                        for: verdict,
                        hasExistingContent: !items.isEmpty
                    ) else { return }
                    switch outcome {
                    case .inlineNotice(let message):
                        if !hasEmittedAdmissionNotice {
                            reloadNotice = message
                            hasEmittedAdmissionNotice = true
                        }
                    case .fullScreenError(let message):
                        // Admission never started a load, so settle the inherited
                        // first-load flags here — otherwise `isLoading &&
                        // !hasLoadedOnce` keeps the skeleton up and masks the
                        // error (issue #418).
                        loadState.settleAdmissionDenied()
                        loadError = message
                    }
                    return
                }
                // Admission already recorded this query's fetch slot (CONC-9).
                await loadFeatureRequests(recordsThrottle: false)
            }
            .task(id: showSubmittedBanner) {
                guard showSubmittedBanner else { return }
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    showSubmittedBanner = false
                }
            }
            .autoClearNotice($voteNotice)
            .autoClearNotice($reloadNotice)
        }
        .onPreferenceChange(SdkSurfaceConfigPreferenceKey.self) { surfaceConfig = $0 }
    }

    // MARK: Content

    private var cardScroll: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                // A settled error outranks the first-load skeleton (issue
                // #418): the skeleton must never mask a full-screen error.
                if let loadError {
                    LoadErrorView(message: loadError) { await refreshFeatureRequests() }
                        .padding(.top, 32)
                } else if isLoading && !hasLoadedOnce {
                    SkeletonCardList()
                } else if items.isEmpty {
                    emptyState
                        .padding(.top, 48)
                } else {
                    if let voteNotice {
                        InlineNoticeBanner(message: voteNotice)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    if let reloadNotice {
                        InlineNoticeBanner(message: reloadNotice)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    ForEach(items) { item in
                        FeatureRequestCard(
                            item: item,
                            highlightQuery: listState.lastExecutedQuery,
                            isVoteInFlight: votingIds.contains(item.id),
                            successPulse: voteSuccessPulses[item.id, default: 0],
                            onSelectCard: { activeSheet = .comments(item) },
                            onSelectUser: { activeSheet = .profile($0) },
                            appConfig: activeConfig,
                            supportsAuthentication: isAuthenticated
                        ) {
                            Task { await toggleVoteOptimistic(for: item) }
                        }
                    }
                    if listState.hasMorePages {
                        LoadMoreRow(
                            pageError: pageError,
                            isLoadingNextPage: isLoadingNextPage,
                            onRetry: { Task { await loadNextPage() } },
                            onNearEnd: { Task { await loadNextPageIfEligible() } }
                        )
                    }
                }
            }
            .padding(16)
        }
    }

    // tvOS: plain list rows keep the focus engine happy.
    private var tvList: some View {
        List {
            // A settled error outranks the first-load skeleton (issue #418).
            if let loadError {
                LoadErrorView(message: loadError) { await refreshFeatureRequests() }
                    .frame(maxWidth: .infinity)
            } else if isLoading && !hasLoadedOnce {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if items.isEmpty {
                Text(emptyStateText)
                    .foregroundStyle(.secondary)
            } else {
                if let voteNotice {
                    InlineNoticeBanner(message: voteNotice)
                }
                if let reloadNotice {
                    InlineNoticeBanner(message: reloadNotice)
                }
                ForEach(items) { item in
                    FeatureRequestCard(
                        item: item,
                        highlightQuery: listState.lastExecutedQuery,
                        isVoteInFlight: votingIds.contains(item.id),
                        successPulse: voteSuccessPulses[item.id, default: 0],
                        onSelectCard: { activeSheet = .comments(item) },
                        onSelectUser: { activeSheet = .profile($0) },
                        appConfig: activeConfig,
                        supportsAuthentication: isAuthenticated
                    ) {
                        Task { await toggleVoteOptimistic(for: item) }
                    }
                    #if !os(tvOS)
                    .listRowSeparator(.hidden)
                    #endif
                }
                if listState.hasMorePages {
                    LoadMoreRow(
                        pageError: pageError,
                        isLoadingNextPage: isLoadingNextPage,
                        onRetry: { Task { await loadNextPage() } },
                        onNearEnd: { Task { await loadNextPageIfEligible() } }
                    )
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .refreshable { await refreshFeatureRequests() }
    }

    private var emptyState: some View {
        FeatureRequestsEmptyState(
            searchText: searchText,
            canCompose: canCompose
        ) {
            isComposePresented = true
        }
    }

    private var emptyStateText: String {
        featureRequestsEmptyStateText(searchText: searchText)
    }

    // MARK: Toolbar

    private var versionFilterToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            VersionFilterMenu(selectedVersionID: $selectedVersionID, state: versionFilterState, onRetry: { Task { await loadVersions() } })
        }
    }

    private var composeToolbarItem: some ToolbarContent {
        featureRequestsComposeToolbar(canCompose: canCompose) {
            isComposePresented = true
        }
    }
}

// MARK: - Version Filter Load

extension FeatureRequestsView {
    /// Resolves authentication and evaluates the roadmap permission verdict
    /// in one step (CONC-15, issue #408): the verdict is computed from the
    /// resolved identity instead of the fail-closed pre-resolution default,
    /// so a load that resolves access itself is gated on the real answer.
    /// Plain return values — rather than `@State` writes — also make the
    /// gate drivable from view-level tests outside a SwiftUI hierarchy.
    @MainActor
    static func resolveRoadmapAccess(
        client: FeedbackClient,
        config: PublicAppConfig?
    ) async -> (supportsAuthentication: Bool, isPermitted: Bool) {
        let supportsAuthentication = await client.resolveAuthenticatedAccess()
        let isPermitted = roadmapLoadPlan(
            config: config,
            supportsAuthentication: supportsAuthentication
        ) == .load
        return (supportsAuthentication, isPermitted)
    }

    /// Loads the version-filter options (issue #285). Internal — rather than
    /// living in the `private` actions extension — so view-level tests can
    /// drive it directly and pin the CONC-15 contract: authentication resolves
    /// *here*, before the permission verdict, instead of depending on the
    /// concurrent search task to resolve it as a side effect.
    @MainActor
    func loadVersions() async {
        // The latest versions request owns the filter state and its verdict; a
        // superseded request must not write either. A list rejection is
        // preserved until a list load starts (BUG-42, issue #523).
        let versionsGenerationAtStart = serverRejection.beginVersionsLoadCycle()
        // A list load started while these versions were in flight owns the
        // surface verdict: its fresh request re-tested the server after this one.
        let listGenerationAtStart = loadGeneration
        let access = await Self.resolveRoadmapAccess(client: client, config: activeConfig)
        isAuthenticated = access.supportsAuthentication
        hasResolvedAuthentication = true
        guard !Task.isCancelled else { return }
        guard access.isPermitted else { return }
        guard serverRejection.isCurrentVersionsLoad(versionsGenerationAtStart) else { return }
        versionFilterState.loadStarted()
        do {
            let versions = try await client.fetchVersions()
            guard serverRejection.isCurrentVersionsLoad(versionsGenerationAtStart) else { return }
            versionFilterState.loadFinished(versions)
        } catch {
            guard serverRejection.isCurrentVersionsLoad(versionsGenerationAtStart) else { return }
            if isSdkPermissionRejection(error) {
                // This request's filter state settles even when a newer list
                // load owns the surface verdict.
                versionFilterState.loadFailed(error)
                guard loadGeneration == listGenerationAtStart else { return }
                serverRejection.rejectVersions()
                return
            }
            versionFilterState.loadFailed(error)
        }
    }
}

// MARK: - Actions

private extension FeatureRequestsView {
    @MainActor
    private func refreshFeatureRequests() async {
        guard isRoadmapPermitted else { return }
        await client.searchThrottle.resetLastAdmittedKey()
        await loadFeatureRequests()
    }

    /// Clears a duplicate skip this instance may not honor, so the caller can
    /// run the load. Returns `true` when a fresh-surface duplicate skip was
    /// recovered; the surface has already rendered the key otherwise and the
    /// skip stays silent (issue #529).
    @MainActor
    private func recoversFromDuplicateSkip(_ verdict: SearchAdmissionVerdict) async -> Bool {
        guard verdict == .duplicateSkipped, !hasRenderedCurrentSearchKey else { return false }
        await client.searchThrottle.resetLastAdmittedKey()
        return true
    }

    @MainActor
    private func loadFeatureRequests(recordsThrottle: Bool = true) async {
        await resolveAuthenticationAccess()
        guard !Task.isCancelled else { return }
        guard isRoadmapPermitted else {
            settlePermissionDeniedState()
            return
        }
        let generationAtStart = loadState.startLoading()
        loadError = nil
        reloadNotice = nil
        pageError = nil
        // Every fresh load re-tests the server verdict, so a stale 401 from a
        // previous cycle cannot keep the surface blocked (BUG-42, issue #523).
        serverRejection.beginListLoadCycle()
        defer {
            // Only a completed verdict of the newest, non-cancelled load may
            // resolve the lifecycle. A cancelled or superseded load never
            // reached one: clearing `isLoading` or setting `hasLoadedOnce`
            // here would fabricate the empty state while the replacement load
            // is still in flight (issue #286).
            loadState.finishLoading(generation: generationAtStart, wasCancelled: Task.isCancelled)
        }
        if recordsThrottle && !sentSearchText.isEmpty {
            await client.searchThrottle.recordQueryFetch(key: filterKey)
        }
        do {
            let result = try await client.fetchFeatureRequests(
                userToken: userToken,
                versionId: selectedVersionID,
                query: sentSearchText.isEmpty ? nil : sentSearchText
            )
            // A newer replacing load (search/version change, pull-to-refresh)
            // superseded this one — applying its page would render the older
            // filter's results. A cancelled load reached no verdict either:
            // the replacement may not have called `startLoading()` yet, so the
            // generation check alone can pass for a dismissed or superseded
            // task.
            guard loadGeneration == generationAtStart, !Task.isCancelled else { return }
            hasEmittedAdmissionNotice = false
            listState.applyPage(
                result,
                replacesExisting: true,
                executedQuery: sentSearchText,
                executedFilterKey: filterKey
            )
        } catch {
            await handleLoadFailure(error, generation: generationAtStart)
        }
    }

    @MainActor
    private func handleLoadFailure(_ error: Error, generation: Int) async {
        guard loadGeneration == generation, !Task.isCancelled else { return }
        if isSdkPermissionRejection(error) {
            // The preflight passed but the server still answered 401 — the
            // token expired (or was revoked) between the check and the
            // send. The signed-out permission placeholder replaces the
            // list instead of the generic error state (issue #297, #363).
            serverRejection.rejectList()
            return
        }
        guard let outcome = SearchReloadOutcome.outcome(for: error, hasExistingContent: !items.isEmpty)
        else { return }
        // A failed replacing load keeps the rendered rows but must retire the
        // page's cursor: it was minted by the filter that just failed, and
        // paging would pair it with the view's current filter (issue #557).
        // Cancellation never reaches this point — the top guard rejects a
        // cancelled task and `SearchReloadOutcome` returns `nil` for a
        // cancellation error — so a cancelled load leaves the predecessor's
        // pagination intact (preserve-content contract, issues #59/#545).
        listState.invalidatePagination()
        if let clientError = error as? FeedbackClientError, case .rateLimited = clientError {
            await client.searchThrottle.enterCooldown()
            hasEmittedAdmissionNotice = true
        }
        switch outcome {
        case .inlineNotice(let message):
            reloadNotice = message
        case .fullScreenError(let message):
            loadError = message
        }
    }

    @MainActor
    private func loadNextPage() async {
        guard isRoadmapPermitted, !isLoadingNextPage, let cursor = listState.nextCursor else { return }
        // The cursor was minted by the last *successful* replacing load's
        // filter. While a replacing load for the current filter is pending or
        // has failed without updating the list, paging here would send the
        // current `q`/`versionId` with the previous filter's cursor and blend
        // mismatched pages (issue #557) — the pending replacing load (retry
        // or the successful `.task(id: filterKey)` rerun) is the path to a
        // matching list.
        guard listState.lastExecutedFilterKey == filterKey else { return }
        // Capture the request identity before the first await: the pager runs
        // in an unstructured task, so a filter edit neither cancels it nor
        // bumps the generation (the debounced replacement only calls
        // `startLoading()` after its sleep). Re-reading the view's filter at
        // the fetch would pair the new query with this (old) cursor.
        let requestFilterKey = filterKey
        let requestQuery = sentSearchText
        let requestVersionID = selectedVersionID
        let generationAtStart = loadGeneration
        isLoadingNextPage = true
        defer { isLoadingNextPage = false }
        do {
            if !requestQuery.isEmpty {
                await client.searchThrottle.recordQueryFetch()
            }
            // The throttle hop is a suspension: revalidate before spending
            // the cursor request on a filter the user has already left.
            guard loadGeneration == generationAtStart,
                  filterKey == requestFilterKey else { return }
            let result = try await client.fetchFeatureRequests(
                userToken: userToken,
                versionId: requestVersionID,
                query: requestQuery.isEmpty ? nil : requestQuery,
                cursor: cursor
            )
            // A newer replacing load (search/version change, pull-to-refresh)
            // superseded this cursor page — appending it would mix filters.
            // The filter key covers the debounce window where the
            // replacement has not reached `startLoading()` yet.
            guard loadGeneration == generationAtStart,
                  filterKey == requestFilterKey else { return }
            pageError = nil
            listState.applyPage(result, replacesExisting: false)
        } catch {
            guard loadGeneration == generationAtStart,
                  filterKey == requestFilterKey, !error.isSdkCancellation else { return }
            if isSdkPermissionRejection(error) {
                serverRejection.rejectList()
                return
            }
            if let clientError = error as? FeedbackClientError, case .rateLimited = clientError {
                await client.searchThrottle.enterCooldown()
            }
            // Deep paging is best-effort; surface the failure at the end of
            // the list without disturbing the loaded pages.
            pageError = FriendlyError.message(for: error)
        }
    }

    /// Loads the next page when the load-more row scrolls into view, unless a
    /// failed attempt is waiting for the explicit retry tap.
    @MainActor
    private func loadNextPageIfEligible() async {
        guard isRoadmapPermitted, listState.hasMorePages, !isLoadingNextPage, pageError == nil else { return }
        await loadNextPage()
    }

    @MainActor
    private func toggleVoteOptimistic(for item: FeatureRequestItem) async {
        guard !FeatureVoteGate.isActionDisabled(
            isOwnRequest: item.isOwnRequest,
            config: activeConfig,
            supportsAuthentication: isAuthenticated
        ) else {
            return
        }
        guard let (originalVoted, originalCount) = listState.applyOptimisticVote(for: item.id) else {
            return
        }

        do {
            let result: VoteResult
            if originalVoted {
                result = try await client.removeVote(featureRequestId: item.id, userToken: userToken)
            } else {
                result = try await client.castVote(featureRequestId: item.id, userToken: userToken)
            }
            let didTransition = listState.reconcileVoteSuccess(
                itemId: item.id,
                voted: result.voted,
                voteCount: result.voteCount,
                originalVoted: originalVoted
            )
            // Success cues fire here, on confirmed state transitions — never on the
            // optimistic flip, nor on an idempotent no-op or reverted failure.
            if didTransition {
                voteSuccessPulses[item.id, default: 0] += 1
            }
        } catch {
            listState.reconcileVoteFailure(
                itemId: item.id,
                originalVoted: originalVoted,
                originalCount: originalCount
            )
            let notice = VoteFailureNotice.notice(for: error)
            guard notice != .silent else { return }
            voteNotice = notice.message
            announceVoteFailure(notice.message)
        }
    }

    /// VoiceOver announcement for a failed vote; the visual banner alone is
    /// easy to miss between the flip and the revert.
    private func announceVoteFailure(_ message: String) {
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: message)
        #endif
    }

    /// Settles the lifecycle on the permission denied path (issue #363): ensures
    /// the list does not get stranded on the first-load skeleton, and invalidates
    /// any in-flight permitted load so its writes are discarded.
    private func settlePermissionDeniedState() {
        loadState.settlePermissionDenied()
        loadError = nil
        reloadNotice = nil
    }

    /// Resolves whether the client can act as the signed-in user right now and
    /// records it for the permission verdict. Runs on every load: the user can
    /// sign in or out while the list is presented.
    @MainActor
    private func resolveAuthenticationAccess() async {
        isAuthenticated = await client.resolveAuthenticatedAccess()
        hasResolvedAuthentication = true
    }
}

// MARK: - Compose Sheet Presentation

extension FeatureRequestsView {
    @ViewBuilder
    func composeSheetContent() -> some View {
        if canCompose {
            FeatureRequestComposeView(
                client: client,
                userToken: userToken,
                config: activeConfig,
                preResolvedAuthentication: isAuthenticated
            ) {
                isComposePresented = false
                withAnimation(.snappy(duration: 0.3)) {
                    showSubmittedBanner = true
                }
                Task { await loadFeatureRequests() }
            }
        } else if !isComposeAccessResolved {
            NavigationStack {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("cupthread.features.compose_verdict_loading")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(CupThreadStrings.tr("cupthread.common.cancel")) {
                                isComposePresented = false
                            }
                        }
                    }
            }
            .task {
                isAuthenticated = await client.resolveAuthenticatedAccess()
                hasResolvedAuthentication = true
            }
        } else {
            FeatureRequestDenialSheet {
                isComposePresented = false
            }
        }
    }
}

// MARK: - Test support

extension FeatureRequestsView {
    /// Internal initializer for tests with custom state injection.
    init(
        client: FeedbackClient,
        userToken: String,
        listState: FeatureRequestsListState = FeatureRequestsListState(),
        loadState: FeatureRequestsLoadState = FeatureRequestsLoadState(),
        showsSubmittedBanner: Bool = false,
        configOverride: PublicAppConfig? = nil,
        preResolvedAuthentication: Bool? = nil,
        rejectedByServer: Bool = false,
        serverRejection: ServerRejectionLatch? = nil,
        autoPresentCompose: Bool = false,
        initialSearchText: String = ""
    ) {
        self.client = client
        self.userToken = userToken
        self.configOverride = configOverride
        _listState = State(initialValue: listState)
        _loadState = State(initialValue: loadState)
        _showSubmittedBanner = State(initialValue: showsSubmittedBanner)
        _isAuthenticated = State(initialValue: preResolvedAuthentication ?? false)
        _hasResolvedAuthentication = State(initialValue: preResolvedAuthentication != nil)
        let latch = serverRejection ?? ServerRejectionLatch()
        if rejectedByServer { latch.rejectList() }
        _serverRejection = State(initialValue: latch)
        _isComposePresented = State(initialValue: autoPresentCompose)
        _searchText = State(initialValue: initialSearchText)
    }

    /// Drives the private list load from view-level tests (BUG-42). A view
    /// outside a SwiftUI hierarchy cannot persist `@State` writes, so the
    /// injected latch is the observable verdict.
    @MainActor
    func loadFeatureRequestsForTesting() async {
        await loadFeatureRequests()
    }

    /// Drives the list failure branch from view-level tests. `loadGeneration`
    /// never advances outside a SwiftUI hierarchy, so its initial value is
    /// the generation the load path would have recorded.
    @MainActor
    func handleLoadFailureForTesting(_ error: Error) async {
        await handleLoadFailure(error, generation: loadGeneration)
    }

    /// Drives the private cursor-page load from view-level tests (issue #557).
    /// As with `loadFeatureRequestsForTesting`, `@State` writes do not persist
    /// outside a SwiftUI hierarchy — the stub's request log is the observable.
    @MainActor
    func loadNextPageForTesting() async {
        await loadNextPage()
    }
}
