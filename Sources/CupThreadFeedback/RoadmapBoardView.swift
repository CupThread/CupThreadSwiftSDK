// swiftlint:disable file_length
// One surface per file: the view's @State must stay file-private, so the
// body is organized by MARK sections rather than split across files to fit
// the size budget (same policy as the oversized test suites, .swiftlint.yml).
import SwiftUI

// MARK: - RoadmapBoardView

/// A native roadmap board grouped by public columns.
///
/// Layout adapts per device: iPhone shows a sticky chip bar with a full-width
/// paged list (swipe horizontally to change column); iPad, macOS, and visionOS
/// show the horizontal board; tvOS shows focus-friendly sections.
///
/// Cards are informational (title, description, version, vote count); voting
/// happens in `FeatureRequestsView`, matching the web surface.
public struct RoadmapBoardView: View {
    public let client: FeedbackClient
    public let userToken: String
    /// Optional console configuration override (previews/tests); `nil` falls
    /// back to the `sdkAppConfig` environment value.
    let configOverride: PublicAppConfig?

    @State private var groups: [RoadmapGroup] = []
    /// First-load lifecycle and stale-write generation tracking (issue #274).
    @State private var loadState = RoadmapBoardLoadState()
    var isLoading: Bool { loadState.isLoading }
    var hasLoadedOnce: Bool { loadState.hasLoadedOnce }
    @State private var selectedGroupID: String?
    @State private var searchText = ""
    /// The search query that produced the currently loaded roadmap groups.
    @State private var lastExecutedQuery = ""
    /// Deduplicates admission-denial notices so repeated keystrokes during
    /// cooldown do not continuously re-trigger or restart the notice banner.
    @State private var hasEmittedAdmissionNotice = false
    /// Transient notice for a failed reload whose groups stay on screen
    /// (a reload failure never wipes already-rendered content).
    @State private var reloadNotice: String?
    /// Whether a request sent right now could carry the signed-in identity's
    /// bearer token (resolved on every load — issue #297). `false` until the
    /// first load resolved it, so an undecided verdict never renders the
    /// permission placeholder for a signed-in user.
    @State private var isAuthenticated = false
    /// Whether `isAuthenticated` has been resolved at least once. Before that,
    /// a locked-down config must not produce a permission verdict: the board
    /// keeps its loading skeleton instead.
    @State private var hasResolvedAuthentication = false
    /// The server answered `401 authentication_required` on a fetch whose
    /// preflight passed (e.g. the token expired between the check and the
    /// send): the permission placeholder replaces the board. The verdict
    /// belongs to one load cycle and is cleared when the next one starts
    /// (BUG-42, issue #523). A reference latch keeps the verdict observable
    /// from view-level tests, which cannot read `@State` writes (issue #533).
    @State private var serverRejection = ServerRejectionLatch()
    @Environment(\.sdkAppConfig) private var sdkAppConfig
    /// The configuration the surface gate resolved for this presentation
    /// (issue #646). Without an ancestor ``CupThreadTheme`` the environment
    /// value stays `nil` inside this body — the gate injects below it — so the
    /// gate publishes its resolved config through
    /// ``SdkSurfaceConfigPreferenceKey`` and this state mirrors it.
    @State private var surfaceConfig: PublicAppConfig?

    private var activeConfig: PublicAppConfig? {
        configOverride ?? sdkAppConfig ?? surfaceConfig
    }

    private var isRoadmapPermitted: Bool {
        roadmapLoadPlan(
            config: activeConfig,
            supportsAuthentication: isAuthenticated
        ) == .load
    }

    /// Whether the permission verdict can be decided: either anonymous roadmap
    /// access is allowed (the verdict cannot depend on authentication) or the
    /// resolved access state is in.
    private var isRoadmapVerdictResolved: Bool {
        hasResolvedAuthentication || (activeConfig?.allowsAnonymousRoadmap ?? true)
    }

    /// Whether the board must render the permission placeholder: the
    /// preflight denied a locked-down board, or the server's 401 overrode a
    /// permitted one.
    var isRoadmapPermissionBlocked: Bool {
        isSurfacePermissionBlocked(
            verdictResolved: isRoadmapVerdictResolved,
            permitted: isRoadmapPermitted,
            rejectedByServer: serverRejection.isRejected
        )
    }

    /// Whether the placeholder can offer a retry: the client-side preflight
    /// permits access, so only a stale server rejection is blocking the
    /// board. A preflight denial cannot be resolved by another request
    /// (BUG-42, issue #523).
    var canRetryServerRejection: Bool {
        serverRejection.isRejected && isRoadmapPermitted
    }

    /// The placeholder's retry closure, present only when another request can
    /// change the verdict (see ``canRetryServerRejection``). It enters the
    /// normal load path, whose start-of-cycle reset clears the rejection.
    var permissionRetryAction: (@MainActor () async -> Void)? {
        guard canRetryServerRejection else { return nil }
        return { await refreshRoadmap() }
    }

    /// The query actually sent to the server: trimmed to match the throttle's
    /// duplicate detection and capped to
    /// ``FeatureRequestSearchLimits/maxQueryLength`` (#610), so the throttle
    /// key, the wire term on every cursor page, and `lastExecutedQuery` always
    /// describe the same request — an over-long paste or deep-link term is
    /// searched as the prefix the live contract accepts instead of spending
    /// an admission slot on a guaranteed rejection.
    private var sentSearchText: String {
        FeatureRequestSearchLimits.sanitizedQuery(searchText) ?? ""
    }

    /// Whether this instance already rendered the results for its current
    /// search key. The throttle's duplicate gate is shared for the lifetime
    /// of the client, so a fresh instance must not honor a skip armed by a
    /// previous presentation or by an in-flight search that was superseded
    /// (issue #529).
    var hasRenderedCurrentSearchKey: Bool {
        SearchDuplicateSkipPolicy.decision(
            hasLoadedOnce: loadState.hasLoadedOnce,
            lastExecutedKey: "roadmap|\(lastExecutedQuery)",
            currentKey: searchThrottleKey
        ) == .honor
    }

    /// Restarts the load lifecycle whenever the config's anonymous-roadmap
    /// switch or the search query changes (issue #274). Keyed on the resolved
    /// permission verdict, the task cancelled and restarted itself: its first
    /// act — `resolveAuthenticationAccess()` — flips `isAuthenticated`, which
    /// flipped the verdict and therefore the key mid-flight (issue #365). The
    /// switch is external to the task (the task cannot mutate it), so a
    /// locked-down board resolves authentication inside one stable-key run
    /// and loads — or settles denied — exactly once. A switch-stable config
    /// refresh keeps the key — and the in-flight load — unchanged.
    var loadTaskKey: String {
        makeRoadmapLoadTaskKey(
            allowsAnonymousRoadmap: activeConfig?.allowsAnonymousRoadmap ?? true,
            query: sentSearchText
        )
    }

    #if canImport(UIKit)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// Creates the roadmap board.
    /// - Parameters:
    ///   - client: The shared ``FeedbackClient``.
    ///   - userToken: Anonymous token identifying this user; drives
    ///     `hasVoted`/`isOwnRequest` badges on the cards.
    ///   - initialSearchText: Search text pre-filled before first load.
    public init(client: FeedbackClient, userToken: String, initialSearchText: String = "") {
        self.client = client
        self.userToken = userToken
        self.configOverride = nil
        _searchText = State(initialValue: initialSearchText)
        _lastExecutedQuery = State(initialValue: "")
    }

    /// Internal initializer for tests and previews with preloaded groups.
    ///
    /// - Parameters:
    ///   - configOverride: Console configuration override; `nil` falls back to
    ///     the `sdkAppConfig` environment value.
    ///   - preResolvedAuthentication: Injects the resolved access verdict for
    ///     view-level tests — `nil` leaves the verdict unsettled so the board
    ///     resolves in `.task` (the production presentation), while
    ///     `true`/`false` inject a settled verdict without awaiting `.task`.
    ///   - lastExecutedQueryOverride: The query whose results the preloaded
    ///     groups represent; defaults to `initialSearchText`. Lets tests model
    ///     a board still showing an older query's results while the search
    ///     field holds a newer one (issue #529).
    init(
        client: FeedbackClient,
        userToken: String,
        initialSearchText: String = "",
        initialGroups: [RoadmapGroup]?,
        configOverride: PublicAppConfig? = nil,
        preResolvedAuthentication: Bool? = nil,
        lastExecutedQueryOverride: String? = nil,
        rejectedByServer: Bool = false,
        serverRejection: ServerRejectionLatch? = nil
    ) {
        self.client = client
        self.userToken = userToken
        self.configOverride = configOverride
        _searchText = State(initialValue: initialSearchText)
        _lastExecutedQuery = State(initialValue: lastExecutedQueryOverride ?? initialSearchText)
        if let initialGroups {
            _groups = State(initialValue: initialGroups)
            _loadState = State(initialValue: RoadmapBoardLoadState(isLoading: false, hasLoadedOnce: true))
        }
        let latch = serverRejection ?? ServerRejectionLatch()
        if rejectedByServer { latch.rejectList() }
        _serverRejection = State(initialValue: latch)
        _isAuthenticated = State(initialValue: preResolvedAuthentication ?? false)
        _hasResolvedAuthentication = State(initialValue: preResolvedAuthentication != nil)
    }

    public var body: some View {
        SdkSurfaceContainer(client: client, feature: .roadmap) {
            Group {
                if isRoadmapPermissionBlocked {
                    SdkPermissionDeniedView(
                        titleKey: "cupthread.permission.roadmap_title",
                        descriptionKey: "cupthread.permission.roadmap_description",
                        retryAction: permissionRetryAction
                    )
                } else {
                #if os(tvOS)
                boardList
                #elseif os(iOS)
                if horizontalSizeClass == .compact {
                    pagedBoard
                } else {
                    boardScroll
                }
                #else
                boardScroll
                #endif
                }
            }
            .navigationTitle(CupThreadStrings.tr("cupthread.roadmap.title"))
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $searchText, prompt: Text(CupThreadStrings.tr("cupthread.roadmap.search_prompt")))
            .overlay(alignment: .top) {
                if let reloadNotice {
                    InlineNoticeBanner(message: reloadNotice)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .task(id: loadTaskKey) {
                await resolveAuthenticationAccess()
                guard !Task.isCancelled else { return }
                guard isRoadmapPermitted else {
                    settlePermissionDeniedState()
                    return
                }
                guard !sentSearchText.isEmpty else {
                    // Plain listing: unrate-limited, so no debounce/throttle.
                    hasEmittedAdmissionNotice = false
                    await client.searchThrottle.resetLastAdmittedKey()
                    await load()
                    return
                }
                // Debounce keystrokes: each change restarts this task, cancelling
                // the previous sleep; the shared throttle spaces query-bearing
                // fetches below the 30/min per-IP budget and skips duplicates.
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                // A cancelled wait reaches no verdict (superseded keystroke or
                // dismissed surface): leave the content and every state flag as
                // they are.
                guard let verdict = await client.searchThrottle.admissionVerdict(key: searchThrottleKey) else { return }
                guard verdict == .admitted else {
                    // Another instance armed the shared duplicate gate for this
                    // key, or an earlier admitted search was superseded before it
                    // rendered. This board has no verdict for the key, so
                    // skipping would leave the search unexecuted; clear the gate
                    // and load (issue #529).
                    if await recoversFromDuplicateSkip(verdict) {
                        await load()
                        return
                    }
                    guard let outcome = SearchAdmissionOutcome.outcome(
                        for: verdict,
                        hasExistingContent: !groups.isEmpty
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
                        loadState.settleAdmissionDenied(message: message)
                    }
                    return
                }
                // Admission already recorded this query's fetch slot (CONC-9).
                await load(alreadyAdmitted: true)
            }
            .task(id: reloadNotice) {
                guard reloadNotice != nil else { return }
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    reloadNotice = nil
                }
            }
        }
        .onPreferenceChange(SdkSurfaceConfigPreferenceKey.self) { surfaceConfig = $0 }
    }

    /// The single source of truth for what the board renders; every layout
    /// switches over it so loading, error, empty, and content states agree.
    private var displayState: RoadmapBoardDisplayState {
        makeBoardDisplayState(
            isLoading: loadState.isLoading,
            hasLoadedOnce: loadState.hasLoadedOnce,
            loadError: loadState.loadError,
            searchText: lastExecutedQuery,
            groups: groups
        )
    }

    /// While searching, columns without matches are hidden so the pager only
    /// shows relevant columns. Derived from ``displayState`` so the filter
    /// lives in exactly one place.
    private var visibleGroups: [RoadmapGroup] {
        if case let .board(groups) = displayState { return groups }
        return []
    }

    // MARK: iPhone — sticky column chips + paged full-width lists

    private var pagedBoard: some View {
        VStack(spacing: 0) {
            switch displayState {
            case .loading:
                ScrollView {
                    SkeletonCardList()
                        .padding(16)
                }
            case .error(let message):
                stateContainer(LoadErrorView(message: message) { await refreshRoadmap() })
            case .emptySearch, .emptyBoard:
                stateContainer(emptyState)
            case .board:
                columnChips
                pager
            }
        }
    }

    private var columnChips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(visibleGroups) { group in
                        ColumnChip(
                            name: group.name,
                            count: group.requests.count,
                            isSelected: selectedGroupID == group.id
                        ) {
                            withAnimation(.snappy(duration: 0.25)) {
                                selectedGroupID = group.id
                            }
                        }
                        .id(group.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .onChange(of: selectedGroupID) {
                guard let selectedGroupID else { return }
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(selectedGroupID, anchor: .center)
                }
            }
        }
    }

    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(visibleGroups) { group in
                    columnPage(group)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $selectedGroupID)
        .onChange(of: visibleGroups, initial: true) {
            if selectedGroupID == nil || !visibleGroups.contains(where: { $0.id == selectedGroupID }) {
                selectedGroupID = visibleGroups.first?.id
            }
        }
    }

    private func columnPage(_ group: RoadmapGroup) -> some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ColumnHeader(
                    name: group.name,
                    count: group.requests.count,
                    style: StageStyle.forColumn(group.column)
                )
                .padding(.top, 4)

                if group.requests.isEmpty {
                    EmptyColumnView()
                } else {
                    ForEach(group.requests) { item in
                        RoadmapCard(item: item, highlightQuery: lastExecutedQuery)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable { await refreshRoadmap() }
        .containerRelativeFrame(.horizontal)
    }

    // MARK: iPad / macOS / visionOS — horizontal board cards

    private var boardScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 16) {
                switch displayState {
                case .loading:
                    ForEach(0..<3, id: \.self) { _ in
                        SkeletonColumn()
                    }
                case .error(let message):
                    LoadErrorView(message: message) { await refreshRoadmap() }
                        .frame(maxWidth: .infinity)
                case .emptySearch, .emptyBoard:
                    emptyState
                        .frame(maxWidth: .infinity)
                case .board(let visibleGroups):
                    ForEach(visibleGroups) { group in
                        ColumnCard(group: group, highlightQuery: lastExecutedQuery)
                    }
                }
            }
            .padding(16)
            .frame(minHeight: 200, alignment: .top)
        }
    }

    // tvOS: sections stack vertically for focus-driven navigation.
    private var boardList: some View {
        List {
            switch displayState {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .error(let message):
                LoadErrorView(message: message) { await refreshRoadmap() }
                    .frame(maxWidth: .infinity)
            case .emptySearch, .emptyBoard:
                emptyState
            case .board(let visibleGroups):
                ForEach(visibleGroups) { group in
                    Section(group.name) {
                        ForEach(group.requests) { item in
                            RoadmapCard(item: item, highlightQuery: lastExecutedQuery)
                                #if !os(tvOS)
                                .listRowSeparator(.hidden)
                                #endif
                        }
                        if group.requests.isEmpty {
                            Text(CupThreadStrings.tr("cupthread.roadmap.empty_card"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .refreshable { await refreshRoadmap() }
    }

    // MARK: Shared states

    @ViewBuilder
    private var emptyState: some View {
        if lastExecutedQuery.isEmpty {
            ContentUnavailableView {
                Label(CupThreadStrings.tr("cupthread.roadmap.no_columns_title"), systemImage: "square.grid.3x3")
            } description: {
                Text(CupThreadStrings.tr("cupthread.roadmap.no_columns_description"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView.search(text: lastExecutedQuery)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Actions

extension RoadmapBoardView {
    /// Centers a full-height state view inside the pager's layout slot.
    private func stateContainer<V: View>(_ content: V) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @MainActor
    private func refreshRoadmap() async {
        await client.searchThrottle.resetLastAdmittedKey()
        await load()
    }

    /// Clears a duplicate skip this board may not honor, so the caller can
    /// run the load. Returns `true` when a fresh-surface duplicate skip was
    /// recovered; the board has already rendered the key otherwise and the
    /// skip stays silent (issue #529).
    @MainActor
    private func recoversFromDuplicateSkip(_ verdict: SearchAdmissionVerdict) async -> Bool {
        guard verdict == .duplicateSkipped, !hasRenderedCurrentSearchKey else { return false }
        await client.searchThrottle.resetLastAdmittedKey()
        return true
    }

    @MainActor
    private func load(alreadyAdmitted: Bool = false) async {
        await resolveAuthenticationAccess()
        guard !Task.isCancelled else { return }
        guard isRoadmapPermitted else {
            settlePermissionDeniedState()
            return
        }
        serverRejection.beginListLoadCycle()
        let generation = loadState.startLoading()
        reloadNotice = nil
        defer { loadState.finishLoading(generation: generation, wasCancelled: Task.isCancelled) }
        do {
            // Page through with collectAllRequests so columns load complete data.
            let queryText = sentSearchText
            let query = queryText.isEmpty ? nil : queryText
            if let loaded = try await loadRoadmapGroups(
                client: client,
                userToken: userToken,
                query: query,
                config: activeConfig,
                skipInitialAdmissionRecord: alreadyAdmitted,
                searchThrottleKey: searchThrottleKey(for: queryText)
            ) {
                // A newer load, cancellation, or a permission denial owns the board now.
                guard loadState.isCurrent(generation: generation), !Task.isCancelled else { return }
                groups = loaded
                lastExecutedQuery = queryText
                hasEmittedAdmissionNotice = false
            }
        } catch {
            await handleLoadFailure(error, generation: generation)
        }
    }

    /// Classifies and presents a failed load for `generation`. A cancelled
    /// load (keystroke restart, dismissal) never reached a verdict and a
    /// superseded run must not write — so both keep the board untouched
    /// (issue #274, #187). A server permission rejection swaps in the placeholder;
    /// every other failure becomes a transient notice over existing content
    /// or a full-screen error.
    @MainActor
    private func handleLoadFailure(_ error: Error, generation: Int) async {
        guard loadState.isCurrent(generation: generation),
              !Task.isCancelled,
              let outcome = SearchReloadOutcome.outcome(for: error, hasExistingContent: !groups.isEmpty)
        else { return }
        if isSdkPermissionRejection(error) {
            // The preflight passed but the server still answered 401 — the
            // token expired (or was revoked) between the check and the
            // send. The signed-out permission placeholder replaces the
            // board instead of the generic error state (issue #297).
            serverRejection.rejectList()
            return
        }
        if let clientError = error as? FeedbackClientError, case .rateLimited = clientError {
            await client.searchThrottle.enterCooldown()
            // The rate-limit notice is emitted below; mark it so repeated
            // keystrokes during the cooldown cannot re-trigger it (#269).
            hasEmittedAdmissionNotice = true
        }
        switch outcome {
        case .inlineNotice(let message):
            reloadNotice = message
        case .fullScreenError(let message):
            loadState.handleFailure(message: message, generation: generation)
        }
    }

    /// Settles the lifecycle on the denied path (issue #274): ensures the board
    /// does not get stranded on the first-load skeleton, and invalidates any in-flight
    /// permitted load so its writes are discarded.
    private func settlePermissionDeniedState() {
        loadState.settlePermissionDenied()
        reloadNotice = nil
    }

    /// Resolves whether the client can act as the signed-in user right now and
    /// records it for the permission verdict. Runs on every load: the user can
    /// sign in or out while the board is presented.
    @MainActor
    private func resolveAuthenticationAccess() async {
        isAuthenticated = await client.resolveAuthenticatedAccess()
        hasResolvedAuthentication = true
    }
}

// MARK: - Test support

extension RoadmapBoardView {
    /// Drives the private board load from view-level tests (issue #533). A
    /// view outside a SwiftUI hierarchy cannot persist `@State` writes, so the
    /// injected latch is the observable verdict.
    @MainActor
    func loadForTesting() async {
        await refreshRoadmap()
    }

    /// Drives the failure branch from view-level tests. `loadGeneration` never
    /// advances outside a SwiftUI hierarchy, so its initial value is the
    /// generation the load path would have recorded.
    @MainActor
    func handleLoadFailureForTesting(_ error: Error) async {
        await handleLoadFailure(error, generation: loadState.loadGeneration)
    }
}

private extension RoadmapBoardView {
    /// The throttle key for a query. The `roadmap|` prefix keeps board
    /// searches distinct from the feature-request list's keys.
    func searchThrottleKey(for query: String) -> String {
        "roadmap|\(query)"
    }

    /// The throttle key for the query currently in the search field.
    var searchThrottleKey: String {
        searchThrottleKey(for: sentSearchText)
    }
}
