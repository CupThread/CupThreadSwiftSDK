import Foundation
import Testing
@testable import CupThreadFeedback

/// Regression coverage for issue #660: production call sites create ephemeral
/// `ChangelogSubscriptionStore(appKey:)` instances that all target the same
/// Keychain item, legacy `UserDefaults` key, and process-wide memory cache, so
/// their Keychain/defaults/cache transitions must serialize on a process-wide
/// lock — an instance-scoped lock let an erase race a read that re-persisted
/// the erased email.
@Suite("ChangelogSubscriptionStoreCrossInstance")
struct SubscriptionStoreCrossInstanceTests {
    // MARK: Cross-instance serialization (issue #660)

    /// Storage double that flags any two overlapping storage operations, with
    /// a short delay widening the window so an unserialized race is reliably
    /// observed.
    private final class OverlapDetectingStorage: ChangelogSubscriptionStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var activeOperations = 0
        private var storedValue: String?
        private(set) var overlapped = false

        private func enter() {
            lock.lock()
            activeOperations += 1
            if activeOperations > 1 {
                overlapped = true
            }
            lock.unlock()
            usleep(200)
        }

        private func exit() {
            lock.lock()
            activeOperations -= 1
            lock.unlock()
        }

        func load() -> String? {
            enter()
            defer { exit() }
            lock.lock()
            defer { lock.unlock() }
            return storedValue
        }

        func save(_ value: String) {
            enter()
            defer { exit() }
            lock.lock()
            defer { lock.unlock() }
            storedValue = value
        }

        func delete() {
            enter()
            defer { exit() }
            lock.lock()
            defer { lock.unlock() }
            storedValue = nil
        }
    }

    @Test func crossInstanceOperationsAreSerializedByTheProcessWideLock() async throws {
        let storage = OverlapDetectingStorage()
        // Production call sites create a fresh store per read, so distinct
        // instances sharing one backing item must serialize against each
        // other (issue #660).
        let writer = ChangelogSubscriptionStore(appKey: "app_cross_instance", storage: storage, legacyUserDefaults: nil)
        let reader = ChangelogSubscriptionStore(appKey: "app_cross_instance", storage: storage, legacyUserDefaults: nil)
        let cleaner = ChangelogSubscriptionStore(appKey: "app_cross_instance", storage: storage, legacyUserDefaults: nil)

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<24 {
                group.addTask {
                    switch index % 3 {
                    case 0:
                        writer.persist(record: ChangelogSubscriptionRecord(email: "user\(index)@example.com", state: .confirmed))
                    case 1:
                        _ = reader.subscriptionRecord()
                    default:
                        _ = cleaner.clear()
                    }
                }
            }
        }

        #expect(
            !storage.overlapped,
            "distinct ChangelogSubscriptionStore instances must not run storage operations concurrently"
        )
    }

    @Test func subscriptionStoreLockIsProcessWide() throws {
        var directory = URL(fileURLWithPath: #filePath)
        var source: String?
        for _ in 0..<6 {
            directory.deleteLastPathComponent()
            let candidate = directory.appendingPathComponent("Sources/CupThreadFeedback/ChangelogSubscriptionStore.swift")
            if FileManager.default.fileExists(atPath: candidate.path) {
                source = try String(contentsOf: candidate, encoding: .utf8)
                break
            }
        }
        let file = try #require(source)
        #expect(
            file.contains("private static let processLock = NSLock()"),
            "the subscription store's lock must be shared by every instance (issue #660)"
        )
        #expect(
            !file.contains("private let lock = NSLock()\n\n    var userDefaults"),
            "an instance-scoped lock cannot serialize ephemeral store instances (issue #660)"
        )
    }

}
