import Foundation
import Testing
@testable import CupThreadFeedback

// MARK: - Challenge settlement on dismissal (#539)

/// Pins the settlement contract behind `.turnstileChallengeSheet(_:)`: every
/// presented challenge must be answered exactly once, including when SwiftUI
/// dismisses the sheet without invoking Verified or Cancel. Before #539 that
/// interactive path dropped the only reference to the spooled photo and left
/// `FeedbackAttachmentStateMachine` parked in `.uploading`, so Send stayed
/// disabled until the user found the row's cancel button.
@Suite("Turnstile challenge dismissal")
struct TurnstileChallengeDismissalTests {
    static let presentation = TurnstileChallengePresentation(
        challenge: .feedback(appKey: "app_dismissal"),
        url: URL(string: "https://app.cupthread.test/turnstile/verify")!
    )

    /// The state machine is a value type; a box lets the MainActor challenge
    /// closures mutate the same instance the test inspects.
    @MainActor
    private final class MachineBox {
        var state = FeedbackAttachmentStateMachine()
    }

    private static func makeChallenge(
        resume: @escaping @MainActor (String) -> Void = { _ in },
        cancel: @escaping @MainActor () -> Void = {}
    ) -> PendingTurnstileChallenge {
        PendingTurnstileChallenge(
            presentation: presentation,
            resume: resume,
            cancel: cancel
        )
    }

    // MARK: Interactive dismissal

    @Test @MainActor func interactiveDismissalCancelsTheChallengeAndHealsTheUpload() async throws {
        // The cancel closure mirrors `presentUploadChallenge` exactly: delete
        // the spooled file, then let the machine record the terminal failure.
        let fileURL = try await PhotoAttachmentHelper.makeTempUploadFile(
            Data(repeating: 0x42, count: 512),
            fileExtension: "jpg",
            id: UUID()
        )
        let machine = MachineBox()
        let uploadId = machine.state.startUpload()
        var cancelCount = 0

        let challenge = Self.makeChallenge(
            resume: { _ in
                Issue.record("A dismissal must not resume the rejected call")
            },
            cancel: {
                cancelCount += 1
                PhotoAttachmentHelper.removeTempUploadFile(at: fileURL)
                if machine.state.activeUploadId == uploadId {
                    _ = machine.state.uploadFailed(
                        id: uploadId,
                        error: FeedbackClientError.turnstileRequired(message: nil, requestId: nil)
                    )
                }
            }
        )

        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        // `sheet(item:)` nils the binding on a swipe-down without calling the
        // sheet's own buttons; the presented content's disappearance is the
        // only hook that still runs.
        settlement.settleOnDismiss(for: challenge.id)?.cancel()

        #expect(cancelCount == 1)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path()))
        #expect(!machine.state.isUploading)

        let draft = FeedbackDraft(title: "Title", description: "Description", platform: .ios)
        #expect(machine.state.canSubmit(draft: draft))
        #expect(machine.state.currentErrorMessage != nil)
    }

    @Test @MainActor func dismissalAfterAnExplicitResolutionIsANoOp() {
        let challenge = Self.makeChallenge()
        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        settlement.resolve(challenge)
        #expect(settlement.settleOnDismiss(for: challenge.id) == nil)
    }

    @Test @MainActor func dismissalWithoutAPresentationIsANoOp() {
        var settlement = TurnstileChallengeSettlement()
        #expect(settlement.settleOnDismiss(for: UUID()) == nil)
    }

    @Test @MainActor func unknownDismissalIdentityLeavesTheChallengeOwned() {
        let challenge = Self.makeChallenge()
        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        #expect(settlement.settleOnDismiss(for: UUID()) == nil)
        #expect(settlement.settleOnDismiss(for: challenge.id) != nil)
    }

    @Test @MainActor func registrationKeepsTheFirstChallengeWhenASecondProducerArrives() {
        // A submission can still be in flight while a photo upload starts.
        // Replacing the registered challenge would drop the first attempt's
        // cleanup, so registration keeps the owner and the producers refuse
        // to present a second challenge (#539).
        var firstCancelCount = 0
        var secondCancelCount = 0
        var settlement = TurnstileChallengeSettlement()
        let first = Self.makeChallenge(cancel: { firstCancelCount += 1 })
        let second = Self.makeChallenge(cancel: { secondCancelCount += 1 })
        settlement.register(first)
        settlement.register(second)

        settlement.settleOnDismiss(for: first.id)?.cancel()

        #expect(firstCancelCount == 1)
        #expect(secondCancelCount == 0)
        #expect(settlement.settleOnDismiss(for: second.id) == nil)
    }

    @Test @MainActor func lateDismissalFromAResolvedChallengeDoesNotCancelTheNextOne() {
        // After Verified, the retry can publish a new challenge before the
        // previous sheet's lifecycle callback runs. The late callback must be
        // ignored rather than cancelling the new attempt and deleting its
        // freshly spooled file.
        var firstCancelCount = 0
        var secondCancelCount = 0
        var settlement = TurnstileChallengeSettlement()
        let first = Self.makeChallenge(cancel: { firstCancelCount += 1 })
        let second = Self.makeChallenge(cancel: { secondCancelCount += 1 })

        settlement.register(first)
        settlement.resolve(first)
        settlement.register(second)

        #expect(settlement.settleOnDismiss(for: first.id) == nil)
        #expect(firstCancelCount == 0)
        #expect(secondCancelCount == 0)

        // The second challenge is still owned and settles through its own hook.
        settlement.resolve(second)
        #expect(settlement.settleOnDismiss(for: second.id) == nil)
        #expect(firstCancelCount == 0)
        #expect(secondCancelCount == 0)
    }

    // MARK: Explicit paths run cancel/resume exactly once

    @Test @MainActor func explicitCancelResolvesBeforeTheDismissalHook() {
        var cancelCount = 0
        var resumeCount = 0
        let challenge = Self.makeChallenge(
            resume: { _ in resumeCount += 1 },
            cancel: { cancelCount += 1 }
        )
        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        // The toolbar Cancel button: resolve, dismiss, then answer.
        settlement.resolve(challenge)
        challenge.cancel()
        // The dismissal that follows still fires the content's hook.
        #expect(settlement.settleOnDismiss(for: challenge.id) == nil)

        #expect(cancelCount == 1)
        #expect(resumeCount == 0)
    }

    @Test @MainActor func verifiedResolvesBeforeTheDismissalHook() {
        var cancelCount = 0
        var resumeCount = 0
        let challenge = Self.makeChallenge(
            resume: { _ in resumeCount += 1 },
            cancel: { cancelCount += 1 }
        )
        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        settlement.resolve(challenge)
        challenge.resume("tok-single-use")
        #expect(settlement.settleOnDismiss(for: challenge.id) == nil)

        #expect(resumeCount == 1)
        #expect(cancelCount == 0)
    }

    // MARK: Exactly-once settlement (issue #649)

    @Test @MainActor func resolveClaimsTheSettlementOnlyOnce() {
        var settlement = TurnstileChallengeSettlement()
        let challenge = Self.makeChallenge()
        settlement.register(challenge)

        let firstClaim = settlement.resolve(challenge)
        #expect(firstClaim)
        // A duplicate bridge token or a second terminal callback must not
        // claim the same challenge again.
        let secondClaim = settlement.resolve(challenge)
        #expect(!secondClaim)
    }

    @Test @MainActor func lateVerifiedAfterCancelIsIgnored() {
        // Cancel runs first; the widget mints and posts its token while the
        // sheet is still animating away. The late token must not resume the
        // cancelled submission or delete-then-reuse a spooled file.
        var resumeCount = 0
        var cancelCount = 0
        let challenge = Self.makeChallenge(
            resume: { _ in resumeCount += 1 },
            cancel: { cancelCount += 1 }
        )
        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        // The modifier's onCancel closure.
        if settlement.resolve(challenge) {
            challenge.cancel()
        }
        // The modifier's onVerified closure, arriving late.
        if settlement.resolve(challenge) {
            challenge.resume("tok-late")
        }

        #expect(cancelCount == 1)
        #expect(resumeCount == 0)
        // The dismissal that follows stays a no-op.
        #expect(settlement.settleOnDismiss(for: challenge.id) == nil)
    }

    @Test @MainActor func lateCancelAfterVerifiedIsIgnored() {
        var resumeCount = 0
        var cancelCount = 0
        let challenge = Self.makeChallenge(
            resume: { _ in resumeCount += 1 },
            cancel: { cancelCount += 1 }
        )
        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        if settlement.resolve(challenge) {
            challenge.resume("tok-single-use")
        }
        if settlement.resolve(challenge) {
            challenge.cancel()
        }

        #expect(resumeCount == 1)
        #expect(cancelCount == 0)
    }

    @Test @MainActor func resolveBeforeRegistrationStillClaimsExactlyOnce() {
        // The bridge can deliver a token before the sheet's `onAppear`
        // registers the challenge: the claim must not depend on registration,
        // and the later registration must not make the challenge settleable
        // again.
        var resumeCount = 0
        var cancelCount = 0
        let challenge = Self.makeChallenge(
            resume: { _ in resumeCount += 1 },
            cancel: { cancelCount += 1 }
        )
        var settlement = TurnstileChallengeSettlement()

        let earlyClaim = settlement.resolve(challenge)
        #expect(earlyClaim)
        challenge.resume("tok-early")
        settlement.register(challenge)
        let secondClaim = settlement.resolve(challenge)
        #expect(!secondClaim)
        #expect(settlement.settleOnDismiss(for: challenge.id) == nil)
        settlement.settleOnDismiss(for: challenge.id)?.cancel()

        #expect(resumeCount == 1)
        #expect(cancelCount == 0)
    }

    @Test @MainActor func staleCallbackCannotClearANewerChallenge() {
        var firstResumeCount = 0
        var secondCancelCount = 0
        var settlement = TurnstileChallengeSettlement()
        let first = Self.makeChallenge()
        let second = Self.makeChallenge(cancel: { secondCancelCount += 1 })

        settlement.register(first)
        let firstClaim = settlement.resolve(first)
        #expect(firstClaim)
        settlement.register(second)

        // A late callback for the settled challenge must neither claim
        // anything nor touch the newer presentation.
        let staleClaim = settlement.resolve(first)
        #expect(!staleClaim)
        #expect(settlement.settleOnDismiss(for: first.id) == nil)
        // The newer challenge is still owned by the settlement.
        let secondClaim = settlement.resolve(second)
        #expect(secondClaim)
        #expect(firstResumeCount == 0)
        #expect(secondCancelCount == 0)
    }

    @Test @MainActor func duplicateVerifiedMessagesResumeOnce() {
        var resumeCount = 0
        let challenge = Self.makeChallenge(resume: { _ in resumeCount += 1 })
        var settlement = TurnstileChallengeSettlement()
        settlement.register(challenge)

        for _ in 0..<3 where settlement.resolve(challenge) {
            challenge.resume("tok-single-use")
        }
        #expect(resumeCount == 1)
    }

    // MARK: Wiring

    /// Reads a SDK source file relative to this test file, walking up to the
    /// package root (Swift Testing `#filePath` lands deep in DerivedData).
    private static func source(_ name: String) throws -> String {
        var directory = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            directory.deleteLastPathComponent()
            let candidate = directory
                .appendingPathComponent("Sources", isDirectory: true)
                .appendingPathComponent("CupThreadFeedback", isDirectory: true)
                .appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try String(contentsOf: candidate, encoding: .utf8)
            }
        }
        throw CocoaError(.fileNoSuchFile)
    }

    @Test func modifierSettlesDismissalAndRegistersThePresentedChallenge() throws {
        let modifier = try Self.source("TurnstileChallengeModifier.swift")

        #expect(
            modifier.contains("settlement.register(challenge)"),
            "the presented challenge must be registered so a swipe can settle it (#539)"
        )
        #expect(
            modifier.contains("settlement.settleOnDismiss(for: challenge.id)?.cancel()"),
            "the presented content must settle its own challenge on disappearance (#539)"
        )
        #expect(
            !modifier.contains("onDismiss: settleOnDismiss"),
            "a sheet-wide dismissal hook cannot tell which challenge disappeared (#539)"
        )
        #expect(
            modifier.contains("guard settlement.resolve(challenge) else { return }"),
            "both terminal closures must check the exactly-once claim before answering (#649)"
        )
        #expect(
            modifier.contains("if pending?.id == challenge.id {"),
            "a late callback must not clear a newer pending challenge (#649)"
        )
    }

    @Test func sheetRefusesInteractiveDismissal() throws {
        let sheet = try Self.source("TurnstileChallengeSheet.swift")

        #expect(
            sheet.contains(".interactiveDismissDisabled()"),
            "a swipe-down must not strand the caller's pending challenge (#539)"
        )
        #expect(
            sheet.contains("guard !hasSettled else { return }"),
            "the sheet must ignore terminal callbacks after it has settled (#649)"
        )
        #expect(
            sheet.contains(".disabled(hasSettled)"),
            "the Cancel button must be disabled once the sheet has settled (#649)"
        )
    }

    @Test func composerRefusesASecondChallengeWhileOneIsPending() throws {
        let composer = try Self.source("FeedbackComposerView.swift")
        let submissionHelper = try #require(composer.range(of: "private func presentChallengeIfNeeded"))
        let uploadHelper = try #require(
            composer.range(of: "private func presentUploadChallenge", range: submissionHelper.upperBound..<composer.endIndex)
        )
        let submissionBody = composer[submissionHelper.upperBound..<uploadHelper.lowerBound]

        #expect(
            submissionBody.contains("guard pendingChallenge == nil else { return false }"),
            "a gated submission must not replace an upload's pending challenge (#539)"
        )

        let recordHelper = try #require(
            composer.range(of: "private func recordUploadFailure", range: uploadHelper.upperBound..<composer.endIndex)
        )
        let uploadBody = composer[uploadHelper.upperBound..<recordHelper.lowerBound]

        #expect(
            uploadBody.contains("guard pendingChallenge == nil else {"),
            "a gated upload must not replace a submission's pending challenge (#539)"
        )
        #expect(uploadBody.contains(
            "PhotoAttachmentHelper.removeTempUploadFile(at: prepared.fileURL)"
        ))
        #expect(uploadBody.contains("recordUploadFailure(error, uploadId: uploadId)"))
    }
}
