import Foundation
import SwiftUI
import Testing
@testable import CupThreadFeedback
#if canImport(AppKit)
import AppKit
#endif

/// Regression coverage for issue #650: inside a managing ``CupThreadTheme``,
/// neither `OptionalImageProtectionModifier` nor `SdkSurfaceModifier` may
/// shadow the theme's reactive `optionalImagesDisabled` value with an
/// unobserved loader snapshot. Both modifiers used to read the injected
/// loader's property once and re-inject it forever, so a runtime protection
/// flip (or a cold start that resolved after first render) left descendants
/// loading optional images.
@Suite("ResourceProtectionReactivePropagation", .serialized)
@MainActor
struct ResourceProtectionReactiveTests {
    private static let host = "resource-protection-reactive.example.com"

    // MARK: Reactive propagation through a managing theme (issue #650)

    /// Mutable, thread-safe flag the mock protection endpoint reads.
    private final class ProtectionFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Bool

        init(_ value: Bool) { stored = value }

        var value: Bool {
            get {
                lock.lock()
                defer { lock.unlock() }
                return stored
            }
            set {
                lock.lock()
                defer { lock.unlock() }
                stored = newValue
            }
        }
    }

    /// Records the `optionalImagesDisabled` environment value it renders with.
    private final class ProtectionProbe {
        var disabled: Bool?
    }

    private struct ProtectionProbeView: View {
        let probe: ProtectionProbe
        @Environment(\.optionalImagesDisabled) private var optionalImagesDisabled

        var body: some View {
            Color.clear
                .onAppear { probe.disabled = optionalImagesDisabled }
                .onChange(of: optionalImagesDisabled) { _, newValue in
                    probe.disabled = newValue
                }
        }
    }

    /// Configures the shared mock host: the config endpoint always answers the
    /// same configuration, the protection endpoint answers `flag.value`.
    private func makeHostClient(appKey: String, store: AppConfigStore) -> FeedbackClient {
        CupThreadFeedbackTests.makeClient(
            baseURL: URL(string: "https://\(Self.host)")!,
            appKey: appKey,
            configStore: store
        )
    }

    private func setProtectionHandler(_ flag: ProtectionFlag) throws {
        let configData = try encodeJSON(makeConfigJSON())
        MockURLProtocol.setHandler(forHost: Self.host) { request in
            if request.url?.path == "/api/v1/public/resource-protection" {
                return (makeHTTPResponse(), try encodeJSON(["optionalImagesDisabled": flag.value]))
            }
            return (makeHTTPResponse(), configData)
        }
    }

    #if canImport(AppKit)
    /// Hosts `root` in an off-screen window and pumps the main actor until
    /// `probe.disabled` reaches `expected` or the deadline passes.
    private func pumpUntilProbeReaches(
        _ expected: Bool,
        probe: ProtectionProbe,
        hosting: NSHostingView<some View>
    ) async {
        let deadline = Date().addingTimeInterval(5)
        while probe.disabled != expected && Date() < deadline {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
    #endif

    @Test func themePropagatesProtectionFlipThroughOptionalImageProtectionModifier() async throws {
        #if canImport(AppKit)
        let flag = ProtectionFlag(false)
        try setProtectionHandler(flag)
        let appKey = "app_protection_flip_modifier"
        let suiteName = "\(appKey)-\(UUID().uuidString)"
        let cache = SdkConfigCache(
            appKey: appKey,
            storage: UserDefaultsConfigStorage(userDefaults: UserDefaults(suiteName: suiteName)!)
        )
        let store = AppConfigStore(lastGood: cache)
        let client = makeHostClient(appKey: appKey, store: store)
        let loader = SdkConfigLoader(client: client, store: store)
        await loader.load()
        #expect(loader.optionalImagesDisabled == false)

        let probe = ProtectionProbe()
        let root = CupThreadTheme(client: client, configLoader: loader) {
            ProtectionProbeView(probe: probe)
                .optionalImageProtection(client: client)
        }
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        await pumpUntilProbeReaches(false, probe: probe, hosting: hosting)
        #expect(probe.disabled == false)

        // Protection flips on with the PublicAppConfig unchanged: the
        // modifier must stop shadowing the theme's reactive value.
        flag.value = true
        await loader.refresh()
        await pumpUntilProbeReaches(true, probe: probe, hosting: hosting)
        #expect(probe.disabled == true)
        #endif
    }

    @Test func themePropagatesProtectionFlipThroughSdkSurfaceModifier() async throws {
        #if canImport(AppKit)
        let flag = ProtectionFlag(false)
        try setProtectionHandler(flag)
        let appKey = "app_protection_flip_surface"
        let suiteName = "\(appKey)-\(UUID().uuidString)"
        let cache = SdkConfigCache(
            appKey: appKey,
            storage: UserDefaultsConfigStorage(userDefaults: UserDefaults(suiteName: suiteName)!)
        )
        let store = AppConfigStore(lastGood: cache)
        let client = makeHostClient(appKey: appKey, store: store)
        let loader = SdkConfigLoader(client: client, store: store)
        await loader.load()
        #expect(loader.optionalImagesDisabled == false)

        let probe = ProtectionProbe()
        let root = CupThreadTheme(client: client, configLoader: loader) {
            ProtectionProbeView(probe: probe)
                .sdkSurface(client: client, feature: .feedback)
        }
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        await pumpUntilProbeReaches(false, probe: probe, hosting: hosting)
        #expect(probe.disabled == false)

        // Same config, protection enabled at runtime: the surface modifier
        // must re-inject the theme's new value instead of its stale snapshot.
        flag.value = true
        await loader.refresh()
        await pumpUntilProbeReaches(true, probe: probe, hosting: hosting)
        #expect(probe.disabled == true)
        #endif
    }

    @Test func surfaceModifierReadsTheEnvironmentValueNotTheLoaderSnapshot() throws {
        var directory = URL(fileURLWithPath: #filePath)
        var source: String?
        for _ in 0..<6 {
            directory.deleteLastPathComponent()
            let candidate = directory
                .appendingPathComponent("Sources/CupThreadFeedback/SdkAppearance.swift")
            if FileManager.default.fileExists(atPath: candidate.path) {
                source = try String(contentsOf: candidate, encoding: .utf8)
                break
            }
        }
        let appearance = try #require(source)
        #expect(
            !appearance.contains("injectedLoader?.optionalImagesDisabled"),
            "an unobserved loader snapshot must not shadow the theme's reactive value (issue #650)"
        )
        #expect(
            appearance.contains(#"@Environment(\.optionalImagesDisabled)"#),
            "the surface modifier must depend on the injected environment value (issue #650)"
        )
    }

}
