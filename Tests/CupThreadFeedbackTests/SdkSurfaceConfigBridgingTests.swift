import Foundation
import SwiftUI
import Testing
@testable import CupThreadFeedback
#if canImport(AppKit)
import AppKit
#endif

/// Regression coverage for issue #646: a surface presented standalone (no
/// ancestor ``CupThreadTheme``) must observe the configuration its own
/// surface gate resolves. SwiftUI environment values injected by a modifier
/// applied inside a view's `body` are invisible to that body, so the gate
/// publishes the resolved config through ``SdkSurfaceConfigPreferenceKey``
/// and the surface mirrors it into state.
@Suite("SdkSurfaceConfigBridging", .serialized)
@MainActor
struct SdkSurfaceConfigBridgingTests {
    private static let host = "surface-config-bridge.example.com"

    /// An isolated client whose config endpoint answers with anonymous access
    /// disabled, so a resolved config is distinguishable from `nil` by its
    /// permission switches.
    private func makeIsolatedClient(appKey: String) throws -> FeedbackClient {
        var payload = makeConfigJSON()
        payload["appKey"] = appKey
        payload["allowAnonymousFeedback"] = false
        payload["allowAnonymousRoadmap"] = false
        payload["sdk"] = [
            "theme": "system",
            "features": ["feedback": true, "featureRequests": true, "roadmap": true, "changelog": true]
        ]
        let responseData = try encodeJSON(payload)
        let protectionData = try encodeJSON(["optionalImagesDisabled": false])
        MockURLProtocol.setHandler(forHost: Self.host) { request in
            if request.url?.path.contains("resource-protection") == true {
                return (makeHTTPResponse(), protectionData)
            }
            return (makeHTTPResponse(), responseData)
        }

        let suiteName = "test.surfacebridge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = AppConfigStore(
            ttl: AppConfigStore.defaultTTL,
            lastGood: SdkConfigCache(
                appKey: appKey,
                storage: UserDefaultsConfigStorage(userDefaults: defaults)
            )
        )
        return makeClient(
            baseURL: URL(string: "https://\(Self.host)")!,
            appKey: appKey,
            configStore: store
        )
    }

    @Test func containerPublishesResolvedConfigToTheWrappedSurfaceBody() async throws {
        let client = try makeIsolatedClient(appKey: "app_bridge_standalone")
        let probe = SurfaceProbe()

        // Warm the config + protection caches first: the surface loader then
        // resolves synchronously at init, so the test does not depend on
        // SwiftUI task scheduling inside a bare test host.
        _ = try await client.fetchAppConfig()
        _ = await client.resolveOptionalImagesDisabled(forceRefresh: true)

        #if canImport(AppKit)
        let host = NSHostingView(rootView: BridgedSurfaceProbe(client: client, probe: probe))
        host.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        // Pump the main run loop until the gate resolves and the preference
        // reaches the probe (the loader fetch is asynchronous).
        let deadline = Date().addingTimeInterval(5)
        while probe.resolvedConfig == nil && Date() < deadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }

        // The wrapped content sees the gate's injected environment value...
        #expect(probe.inheritedEnvironmentConfig?.allowsAnonymousFeedback == false)
        // ...and the surface's own body — which sits *above* that injection
        // point — observes the same config through the preference channel.
        let resolved = try #require(probe.resolvedConfig)
        #expect(resolved.allowsAnonymousFeedback == false)
        #expect(resolved.allowsAnonymousRoadmap == false)
        #endif
    }

    @Test func everyPublicSurfaceWrapsItsBodyInTheSurfaceContainer() {
        let client = makeClient()
        let token = "11111111-2222-4333-8444-555555555555"

        // The gate must wrap the surface's own body: applying `.sdkSurface`
        // at the bottom of the body (the pre-#646 shape) leaves the body's
        // environment reads above the injection point.
        #expect(viewTreeContainsTypeName(FeedbackComposerView(client: client).body, prefix: "SdkSurfaceContainer"))
        #expect(viewTreeContainsTypeName(FeatureRequestsView(client: client, userToken: token).body, prefix: "SdkSurfaceContainer"))
        #expect(viewTreeContainsTypeName(RoadmapBoardView(client: client, userToken: token).body, prefix: "SdkSurfaceContainer"))
        #expect(viewTreeContainsTypeName(WhatsNewView(client: client, userToken: token).body, prefix: "SdkSurfaceContainer"))
    }
}

/// Observable sink for the probe views; written from `onPreferenceChange` and
/// `onAppear` callbacks, both of which run on the main actor.
@MainActor
final class SurfaceProbe {
    var resolvedConfig: PublicAppConfig?
    var inheritedEnvironmentConfig: PublicAppConfig?
}

/// Mirrors the production surface wiring: the gate wraps the content and the
/// surface's own body state receives the resolved config through the
/// preference key.
private struct BridgedSurfaceProbe: View {
    let client: FeedbackClient
    let probe: SurfaceProbe

    @State private var surfaceConfig: PublicAppConfig?

    var body: some View {
        SdkSurfaceContainer(client: client, feature: .feedback) {
            ProbeContent(probe: probe)
        }
        .onPreferenceChange(SdkSurfaceConfigPreferenceKey.self) { config in
            surfaceConfig = config
            probe.resolvedConfig = config
        }
    }
}

/// Reads the environment the gate injects *below* the surface body: the
/// resolved config descendants (and the surface's rendered content) use.
private struct ProbeContent: View {
    let probe: SurfaceProbe
    @Environment(\.sdkAppConfig) private var sdkAppConfig

    var body: some View {
        Color.clear.onAppear {
            probe.inheritedEnvironmentConfig = sdkAppConfig
        }
    }
}

/// `viewTreeContains` matching by type name, for generic wrapper views whose
/// concrete specialization cannot be named in a test.
func viewTreeContainsTypeName(_ node: Any, prefix: String) -> Bool {
    if String(describing: type(of: node)).hasPrefix(prefix) {
        return true
    }
    return Mirror(reflecting: node).children.contains { child in
        viewTreeContainsTypeName(child.value, prefix: prefix)
    }
}
