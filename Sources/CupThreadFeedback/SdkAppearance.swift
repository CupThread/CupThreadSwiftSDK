// swiftlint:disable file_length
import SwiftUI

// MARK: - Feature flags

/// Surfaces a developer can hide from the native SDK via the console.
public enum SdkFeature: String, Sendable {
    /// The structured feedback form (``FeedbackComposerView``).
    case feedback
    /// The feature request list (``FeatureRequestsView``).
    case featureRequests
    /// The roadmap board (``RoadmapBoardView``).
    case roadmap
    /// The changelog surfaces (``WhatsNewView``, ``ChangelogOverlayView``).
    case changelog

    var unavailableTitle: String {
        switch self {
        case .feedback: return CupThreadStrings.tr("cupthread.features.unavailable_feedback")
        case .featureRequests: return CupThreadStrings.tr("cupthread.features.unavailable_requests")
        case .roadmap: return CupThreadStrings.tr("cupthread.features.unavailable_roadmap")
        case .changelog: return CupThreadStrings.tr("cupthread.features.unavailable_updates")
        }
    }
}

/// Per-surface visibility. Missing keys decode as enabled so older servers stay compatible.
///
/// Mirrors the console's feature switches; SDK views consult it through
/// ``SdkFeature`` and show an "unavailable" placeholder when a surface is off.
public struct SdkFeatures: Codable, Equatable, Sendable {
    /// Whether the feedback form is available.
    public var feedback: Bool
    /// Whether the feature request list is available.
    public var featureRequests: Bool
    /// Whether the roadmap board is available.
    public var roadmap: Bool
    /// Whether the changelog surfaces are available.
    public var changelog: Bool

    /// Every surface enabled — the fallback when the server omits the block.
    public static let allEnabled = SdkFeatures(
        feedback: true,
        featureRequests: true,
        roadmap: true,
        changelog: true
    )

    /// Creates a feature set with every flag explicitly set.
    /// - Parameters:
    ///   - feedback: Whether the feedback form is available.
    ///   - featureRequests: Whether the feature request list is available.
    ///   - roadmap: Whether the roadmap board is available.
    ///   - changelog: Whether the changelog surfaces are available.
    public init(
        feedback: Bool = true,
        featureRequests: Bool = true,
        roadmap: Bool = true,
        changelog: Bool = true
    ) {
        self.feedback = feedback
        self.featureRequests = featureRequests
        self.roadmap = roadmap
        self.changelog = changelog
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        feedback = try container.decodeIfPresent(Bool.self, forKey: .feedback) ?? true
        featureRequests = try container.decodeIfPresent(Bool.self, forKey: .featureRequests) ?? true
        roadmap = try container.decodeIfPresent(Bool.self, forKey: .roadmap) ?? true
        changelog = try container.decodeIfPresent(Bool.self, forKey: .changelog) ?? true
    }

    /// Returns whether the given surface is enabled.
    /// - Parameter feature: The surface to look up.
    /// - Returns: The flag for `feature`.
    public func isEnabled(_ feature: SdkFeature) -> Bool {
        switch feature {
        case .feedback: return feedback
        case .featureRequests: return featureRequests
        case .roadmap: return roadmap
        case .changelog: return changelog
        }
    }
}

// MARK: - Overlay copy

/// Console-configured copy for the latest-changelog overlay.
///
/// All five fields come from the CupThread console, so the overlay copy can
/// change without an app release. Missing keys fall back to
/// ``ChangelogOverlayConfig/defaults``.
public struct ChangelogOverlayConfig: Codable, Equatable, Sendable {
    /// Navigation title of the overlay sheet; defaults to `"What's New"`.
    public var title: String
    /// Optional line shown under the title; empty hides it.
    public var subtitle: String
    /// How many newest entries to show; clamped to 1...10. Defaults to 3.
    public var entryCount: Int
    /// Label of the bottom primary button; defaults to `"Continue"`.
    public var primaryButton: String
    /// Label of the leading close button; defaults to `"Close"`.
    public var closeButton: String

    public static let defaults = ChangelogOverlayConfig(
        title: "What's New",
        subtitle: "",
        entryCount: 3,
        primaryButton: "Continue",
        closeButton: "Close"
    )

    public init(
        title: String = defaults.title,
        subtitle: String = defaults.subtitle,
        entryCount: Int = defaults.entryCount,
        primaryButton: String = defaults.primaryButton,
        closeButton: String = defaults.closeButton
    ) {
        self.title = title
        self.subtitle = subtitle
        self.entryCount = min(10, max(1, entryCount))
        self.primaryButton = primaryButton
        self.closeButton = closeButton
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? Self.defaults.title
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? Self.defaults.subtitle
        entryCount = min(10, max(1, try container.decodeIfPresent(Int.self, forKey: .entryCount) ?? Self.defaults.entryCount))
        primaryButton = try container.decodeIfPresent(String.self, forKey: .primaryButton) ?? Self.defaults.primaryButton
        closeButton = try container.decodeIfPresent(String.self, forKey: .closeButton) ?? Self.defaults.closeButton
    }
}

// MARK: - Theme presets

/// Named skins selectable in the developer console.
///
/// Each preset pairs a color-scheme preference with an accent color used as
/// the SDK `tint`. `.system` follows the host app's appearance.
public enum SdkTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark
    case midnight
    case ocean
    case forest
    case sunset
    case candy

    /// Stable identity for `Identifiable`; equal to `rawValue`.
    public var id: String { rawValue }

    /// Human-readable name, e.g. `"Midnight"`.
    public var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        case .midnight: return "Midnight"
        case .ocean: return "Ocean"
        case .forest: return "Forest"
        case .sunset: return "Sunset"
        case .candy: return "Candy"
        }
    }

    /// Accent applied as the SDK `tint`.
    public var accentColor: Color { Color(hex: spec.accent) }

    /// `nil` follows the host color scheme.
    public var preferredColorScheme: ColorScheme? {
        switch spec.appearance {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    fileprivate var spec: ThemeSpec {
        switch self {
        case .system: return ThemeSpec(appearance: .system, accent: "#2563EB")
        case .light: return ThemeSpec(appearance: .light, accent: "#2563EB")
        case .dark: return ThemeSpec(appearance: .dark, accent: "#60A5FA")
        case .midnight: return ThemeSpec(appearance: .dark, accent: "#818CF8")
        case .ocean: return ThemeSpec(appearance: .system, accent: "#0D9488")
        case .forest: return ThemeSpec(appearance: .system, accent: "#16A34A")
        case .sunset: return ThemeSpec(appearance: .system, accent: "#EA580C")
        case .candy: return ThemeSpec(appearance: .system, accent: "#DB2777")
        }
    }
}

private struct ThemeSpec {
    enum Appearance { case system, light, dark }
    let appearance: Appearance
    let accent: String
}

// MARK: - Combined appearance

/// Theme, feature flags, and overlay copy from `GET /api/v1/public/config/{appKey}`.
///
/// Attached to the view hierarchy by ``CupThreadTheme``; views read it from
/// the environment to apply the console configuration. Decoding falls back to
/// ``SdkAppearance/defaults`` for missing blocks so older servers keep working.
public struct SdkAppearance: Codable, Equatable, Sendable {
    /// Console-selected theme preset.
    public var theme: SdkTheme
    /// Per-surface visibility switches.
    public var features: SdkFeatures
    /// Copy and entry count for the latest-changelog overlay.
    public var changelogOverlay: ChangelogOverlayConfig

    /// System theme, all features enabled, default overlay copy.
    public static let defaults = SdkAppearance(
        theme: .system,
        features: .allEnabled,
        changelogOverlay: .defaults
    )

    /// Creates an appearance with explicit values.
    /// - Parameters:
    ///   - theme: Theme preset; defaults to `.system`.
    ///   - features: Feature switches; defaults to all enabled.
    ///   - changelogOverlay: Overlay copy; defaults to `.defaults`.
    public init(
        theme: SdkTheme = .system,
        features: SdkFeatures = .allEnabled,
        changelogOverlay: ChangelogOverlayConfig = .defaults
    ) {
        self.theme = theme
        self.features = features
        self.changelogOverlay = changelogOverlay
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = try container.decodeIfPresent(String.self, forKey: .theme) {
            theme = SdkTheme(rawValue: raw) ?? .system
        } else {
            theme = .system
        }
        features = try container.decodeIfPresent(SdkFeatures.self, forKey: .features) ?? .allEnabled
        changelogOverlay = try container.decodeIfPresent(ChangelogOverlayConfig.self, forKey: .changelogOverlay) ?? .defaults
    }
}

// MARK: - Environment + chrome

private struct SdkAppearanceKey: EnvironmentKey {
    static let defaultValue: SdkAppearance? = nil
}

private struct SdkConfigStatusKey: EnvironmentKey {
    static let defaultValue: SdkConfigStatus? = nil
}

private struct SdkConfigLoaderKey: EnvironmentKey {
    static let defaultValue: SdkConfigLoader? = nil
}

private struct SdkAppConfigKey: EnvironmentKey {
    static let defaultValue: PublicAppConfig? = nil
}

private struct OptionalImagesDisabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var sdkAppearance: SdkAppearance? {
        get { self[SdkAppearanceKey.self] }
        set { self[SdkAppearanceKey.self] = newValue }
    }

    var sdkConfigStatus: SdkConfigStatus? {
        get { self[SdkConfigStatusKey.self] }
        set { self[SdkConfigStatusKey.self] = newValue }
    }

    var sdkConfigLoader: SdkConfigLoader? {
        get { self[SdkConfigLoaderKey.self] }
        set { self[SdkConfigLoaderKey.self] = newValue }
    }

    /// The full public app configuration from the last successful config
    /// fetch, or `nil` when none has resolved in this session. Surfaces read
    /// the permission switches (`allowsAnonymousVote` and friends) from here
    /// for UX preflight gating; `nil` means unknown, which surfaces treat as
    /// unrestricted and leave enforcement to the server.
    var sdkAppConfig: PublicAppConfig? {
        get { self[SdkAppConfigKey.self] }
        set { self[SdkAppConfigKey.self] = newValue }
    }

    /// Whether optional managed images should stay local and unfetched.
    ///
    /// SDK views derive this from ``FeedbackClient/fetchResourceProtection()``.
    /// The default is `false`, so an unconfigured or unknown state preserves
    /// normal image loading and relies on the server's own response handling.
    var optionalImagesDisabled: Bool {
        get { self[OptionalImagesDisabledKey.self] }
        set { self[OptionalImagesDisabledKey.self] = newValue }
    }
}

// MARK: - Surface gating

/// How a feature-gated surface should render for the current config status.
enum SdkSurfaceResolution: Equatable {
    /// The configuration resolved (fetched, or restored from cache) — render
    /// with this appearance.
    case resolved(SdkAppearance)
    /// The first fetch is still in flight; hold the surface back instead of
    /// assuming it is enabled.
    case waiting
    /// The fetch failed and no cached configuration exists — fail closed.
    case unavailable
}

/// Decides how a feature-gated surface renders for the current config status.
/// A status injected by a managing ``CupThreadTheme`` wins over the surface's
/// own loader, so a themed hierarchy never fetches or gates twice.
func sdkSurfaceResolution(injected: SdkConfigStatus?, local: SdkConfigStatus?) -> SdkSurfaceResolution {
    switch injected ?? local ?? .loading {
    case .ready(let appearance): return .resolved(appearance)
    case .failed(let cached?, _): return .resolved(cached)
    case .loading: return .waiting
    case .failed(nil, _): return .unavailable
    }
}

/// Wraps host content in the console-selected SDK theme.
///
/// On first appearance the container fetches the app configuration and applies
/// the console theme (tint + color scheme) to everything inside. Nest your
/// `NavigationStack` in it once, near the root:
///
/// ```swift
/// CupThreadTheme(client: client) {
///     NavigationStack {
///         RoadmapBoardView(client: client, userToken: token)
///     }
/// }
/// ```
///
/// Configuration semantics (see ``SdkConfigStatus``): a successful fetch is
/// persisted per app key, a later failed fetch keeps the last successful
/// configuration in force, and a failure with no cache never enables all
/// features — SDK surfaces stay unavailable until a retry succeeds. Host
/// content still renders with default theming while the configuration is
/// unavailable.
///
/// Individual SDK views already enforce feature flags on their own; this
/// container exists so *host* content surrounding them matches the theme.
public struct CupThreadTheme<Content: View>: View {
    /// The client used to fetch the console configuration.
    public let client: FeedbackClient
    /// The wrapped host content.
    public let content: Content

    private let injectedLoader: SdkConfigLoader?
    @StateObject private var ownedLoader: SdkConfigLoader

    /// Creates the theme container.
    /// - Parameters:
    ///   - client: The shared ``FeedbackClient`` used to fetch the console
    ///     configuration on first appearance.
    ///   - configLoader: An optional host-owned ``SdkConfigLoader``. Pass one
    ///     to observe ``SdkConfigLoader/status`` or trigger manual retries
    ///     with ``SdkConfigLoader/load()``; when `nil` the container creates
    ///     its own loader.
    ///   - content: The content to theme, collected by a result builder.
    public init(
        client: FeedbackClient,
        configLoader: SdkConfigLoader? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.client = client
        self.content = content()
        self.injectedLoader = configLoader
        _ownedLoader = StateObject(wrappedValue: SdkConfigLoader(client: client))
    }

    public var body: some View {
        if let injectedLoader {
            ThemedRoot(loader: injectedLoader, content: content)
        } else {
            ThemedRoot(loader: ownedLoader, content: content)
        }
    }
}

@MainActor
private struct ThemedRoot<Content: View>: View {
    @ObservedObject var loader: SdkConfigLoader
    let content: Content

    private var appearance: SdkAppearance {
        switch loader.status {
        case .ready(let resolved): return resolved
        case .failed(let cached?, _): return cached
        case .loading, .failed(nil, _): return .defaults
        }
    }

    var body: some View {
        content
            .tint(appearance.theme.accentColor)
            .preferredColorScheme(appearance.theme.preferredColorScheme)
            .environment(\.sdkAppearance, appearance)
            .environment(\.sdkConfigStatus, loader.status)
            .environment(\.sdkConfigLoader, loader)
            .environment(\.sdkAppConfig, loader.config)
            .environment(\.optionalImagesDisabled, loader.optionalImagesDisabled)
            .safeWebOpenURL()
            .task { await loader.load() }
    }
}

struct SdkSurfaceModifier: ViewModifier {
    let client: FeedbackClient
    let feature: SdkFeature

    func body(content: Content) -> some View {
        SdkSurfaceContainer(client: client, feature: feature) { content }
    }
}

/// The `PublicAppConfig` the surface gate resolved, bubbled up through a
/// preference so the surface view's own `body` can read it.
///
/// SwiftUI environment values injected by a modifier applied *inside* a view's
/// `body` are invisible to that same `body`: `@Environment(\.sdkAppConfig)`
/// only sees values from ancestor views. A surface that both applies the gate
/// and reads the config therefore needs the resolved value handed back up;
/// this preference key is that channel (issue #646).
struct SdkSurfaceConfigPreferenceKey: PreferenceKey {
    static let defaultValue: PublicAppConfig? = nil

    static func reduce(value: inout PublicAppConfig?, nextValue: () -> PublicAppConfig?) {
        value = nextValue() ?? value
    }
}

/// Feature gate + theme + configuration container for the public SDK surfaces.
///
/// Mirrors ``SdkSurfaceModifier``'s behavior (an injected `CupThreadTheme`
/// status wins over the owned loader, disabled features show the placeholder,
/// the console theme is applied, and the resolved configuration is injected
/// into the environment for descendants), and additionally publishes the
/// resolved ``PublicAppConfig`` through
/// ``SdkSurfaceConfigPreferenceKey`` so the wrapped surface's own `body` can
/// use it even when no ancestor `CupThreadTheme` supplied the environment
/// value (issue #646).
struct SdkSurfaceContainer<Content: View>: View {
    let feature: SdkFeature

    @Environment(\.sdkConfigStatus) private var injectedStatus
    @Environment(\.sdkConfigLoader) private var injectedLoader
    @Environment(\.sdkAppConfig) private var injectedConfig
    /// The parent hierarchy's reactive protection value. Reading the
    /// environment value (not the injected loader's property) makes this
    /// modifier re-evaluate when a managing ``CupThreadTheme`` flips it
    /// (issue #650).
    @Environment(\.optionalImagesDisabled) private var injectedOptionalImagesDisabled
    @StateObject private var loader: SdkConfigLoader

    private let content: Content

    init(client: FeedbackClient, feature: SdkFeature, @ViewBuilder content: () -> Content) {
        self.feature = feature
        _loader = StateObject(wrappedValue: SdkConfigLoader(client: client))
        self.content = content()
    }

    var body: some View {
        gatedBody
            .safeWebOpenURL()
            .task {
                guard injectedStatus == nil else { return }
                await loader.load()
            }
    }

    /// The resolved configuration descendants (and the wrapped surface)
    /// observe once the gate has a config: an injected parent config wins,
    /// otherwise the owned loader's latest fetch.
    private var resolvedConfig: PublicAppConfig? {
        injectedConfig ?? loader.config
    }

    @MainActor
    @ViewBuilder
    private var gatedBody: some View {
        switch sdkSurfaceResolution(injected: injectedStatus, local: loader.status) {
        case .resolved(let appearance):
            Group {
                if appearance.features.isEnabled(feature) {
                    content
                } else {
                    FeatureDisabledView(feature: feature)
                }
            }
            .tint(appearance.theme.accentColor)
            .preferredColorScheme(appearance.theme.preferredColorScheme)
            .environment(\.sdkAppearance, appearance)
            .environment(\.sdkAppConfig, resolvedConfig)
            // Inside a managing theme the parent's reactive value wins and is
            // re-injected as-is: shadowing it with an unobserved loader
            // snapshot froze a stale `false` (issue #650). Without a parent,
            // the owned loader supplies the value.
            .environment(
                \.optionalImagesDisabled,
                injectedLoader != nil ? injectedOptionalImagesDisabled : loader.optionalImagesDisabled
            )
            .preference(key: SdkSurfaceConfigPreferenceKey.self, value: resolvedConfig)
        case .waiting:
            SdkConfigWaitingView()
        case .unavailable:
            LoadErrorView(message: CupThreadStrings.tr("cupthread.config.unavailable_description")) {
                await (injectedLoader ?? loader).load()
            }
        }
    }
}

/// Resolves optional-image protection for public entry points that may be
/// presented without an SDK-managed parent. Inside an SDK hierarchy, the
/// already-resolved parent loader wins and the owned observer stays idle.
struct OptionalImageProtectionModifier: ViewModifier {
    let client: FeedbackClient

    @Environment(\.sdkConfigLoader) private var injectedLoader
    @Environment(\.sdkConfigStatus) private var injectedStatus
    @StateObject private var loader: ResourceProtectionLoader

    init(client: FeedbackClient) {
        self.client = client
        _loader = StateObject(wrappedValue: ResourceProtectionLoader(client: client))
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if injectedLoader != nil {
            // A managing hierarchy already publishes a reactive value; do not
            // shadow it with an unobserved loader snapshot (issue #650). While
            // that hierarchy is still resolving, fail closed so a cold view
            // cannot request optional images before resource protection is
            // known — `ThemedRoot` re-renders on resolution and drops this
            // override.
            if injectedStatus == nil || isInjectedStatusLoading {
                content.environment(\.optionalImagesDisabled, true)
            } else {
                content
            }
        } else {
            content
                .environment(\.optionalImagesDisabled, loader.optionalImagesDisabled)
                .task { await loader.resolve() }
        }
    }

    /// Whether the managing hierarchy's loader has not resolved yet.
    private var isInjectedStatusLoading: Bool {
        guard let injectedStatus else { return false }
        if case .loading = injectedStatus { return true }
        return false
    }
}

/// Placeholder shown while the first configuration fetch is in flight.
struct SdkConfigWaitingView: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, minHeight: 120)
            .padding()
    }
}

struct FeatureDisabledView: View {
    let feature: SdkFeature

    var body: some View {
        ContentUnavailableView {
            Label(feature.unavailableTitle, systemImage: "eye.slash")
        } description: {
            Text(CupThreadStrings.tr("cupthread.config.disabled_description"))
        }
        .padding()
    }
}

extension View {
    func sdkSurface(client: FeedbackClient, feature: SdkFeature) -> some View {
        modifier(SdkSurfaceModifier(client: client, feature: feature))
    }

    func optionalImageProtection(client: FeedbackClient) -> some View {
        modifier(OptionalImageProtectionModifier(client: client))
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
