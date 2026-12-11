import SwiftUI

// MARK: - Pending challenge presentation (#53 Phase 2)

/// A human-verification challenge the SDK is presenting, plus the action that
/// resumes the rejected call once the widget mints a token.
struct PendingTurnstileChallenge: Identifiable {
    let id = UUID()
    let presentation: TurnstileChallengePresentation
    /// Resumes the rejected call with the freshly minted single-use token.
    let resume: @MainActor (String) -> Void
    /// Restores the surface's localized turnstile guidance when the user
    /// dismisses the sheet without verifying — the call stays unsent.
    let cancel: @MainActor () -> Void
}

/// Settles a presented challenge exactly once across the sheet's terminal
/// paths: verified, explicit Cancel, and a dismissal that ran neither (#539).
///
/// SwiftUI's `sheet(item:)` nils the binding on an interactive swipe-down
/// without invoking the sheet's buttons, so the modifier registers the
/// presented challenge here and lets the presented content's `onDisappear`
/// run its `cancel` closure. The button paths resolve the registration first,
/// which turns the dismissal that follows into a no-op and keeps `cancel` to
/// one invocation.
struct TurnstileChallengeSettlement {
    private var outstanding: PendingTurnstileChallenge?
    /// Challenges already settled by this presentation cycle. A bridge
    /// callback can arrive before the sheet's `onAppear` registers the
    /// challenge, so the claim cannot rely on the registration alone
    /// (issue #649).
    private var settledIDs: Set<PendingTurnstileChallenge.ID> = []

    /// Records the challenge the sheet is currently presenting.
    ///
    /// Registration never replaces an active challenge: the creator must
    /// refuse to present a second challenge while one is pending, or the
    /// first challenge's `cancel` closure would be dropped unrun.
    mutating func register(_ challenge: PendingTurnstileChallenge) {
        guard outstanding == nil, !settledIDs.contains(challenge.id) else { return }
        outstanding = challenge
    }

    /// Claims the challenge for one terminal action, returning `true` only to
    /// the first caller. Every other path — a Cancel tap, a late bridge token
    /// during the dismissal animation, a duplicate `success` message — must
    /// check the claim before running `resume`/`cancel`, so at most one of
    /// them ever runs (issue #649).
    @discardableResult
    mutating func resolve(_ challenge: PendingTurnstileChallenge) -> Bool {
        guard !settledIDs.contains(challenge.id) else { return false }
        // A callback may only claim a challenge this settlement owns or has
        // not registered yet; a different outstanding challenge belongs to a
        // newer presentation and must not be settled by a stale callback.
        if let outstanding, outstanding.id != challenge.id { return false }
        outstanding = nil
        claim(challenge.id)
        return true
    }

    /// The presented content went away. Settles only the challenge whose
    /// sheet actually disappeared: a retry can publish the next challenge
    /// before the previous sheet's lifecycle callback runs, and that late
    /// callback must not cancel the newer attempt.
    mutating func settleOnDismiss(for id: PendingTurnstileChallenge.ID) -> PendingTurnstileChallenge? {
        guard let outstanding, outstanding.id == id else { return nil }
        self.outstanding = nil
        claim(id)
        return outstanding
    }

    /// Records `id` as settled, keeping the history small: a surface lives
    /// for the app's lifetime, so the set is capped rather than growing with
    /// every presented challenge.
    private mutating func claim(_ id: PendingTurnstileChallenge.ID) {
        if settledIDs.count >= 32 {
            settledIDs.removeAll()
        }
        settledIDs.insert(id)
    }
}

extension View {
    /// Presents ``TurnstileChallengeSheet`` for a pending rejection.
    ///
    /// A no-op where WebKit is unavailable (tvOS): ``FeedbackClient`` never
    /// resolves a presentation there, so the binding stays `nil` and the
    /// surface keeps its localized `turnstileRequired` banner.
    func turnstileChallengeSheet(_ pending: Binding<PendingTurnstileChallenge?>) -> some View {
        modifier(TurnstileChallengeSheetModifier(pending: pending))
    }
}

private struct TurnstileChallengeSheetModifier: ViewModifier {
    @Binding var pending: PendingTurnstileChallenge?
    @State private var settlement = TurnstileChallengeSettlement()

    func body(content: Content) -> some View {
        #if canImport(WebKit) && !os(tvOS)
        content.sheet(item: $pending) { challenge in
            TurnstileChallengeSheet(
                challengeURL: challenge.presentation.url,
                onVerified: { token in
                    // Claim the settlement before answering: a late Cancel
                    // tap or a duplicate bridge token must not run a second
                    // terminal action (issue #649).
                    guard settlement.resolve(challenge) else { return }
                    if pending?.id == challenge.id {
                        pending = nil
                    }
                    challenge.resume(token)
                },
                onCancel: {
                    guard settlement.resolve(challenge) else { return }
                    if pending?.id == challenge.id {
                        pending = nil
                    }
                    challenge.cancel()
                }
            )
            .onAppear {
                settlement.register(challenge)
            }
            // The presented content is the identity-scoped dismissal hook:
            // `sheet(item:onDismiss:)` has no item parameter, so a late
            // callback could otherwise cancel a challenge the retry published
            // in the meantime. Settle only the challenge this sheet owns.
            .onDisappear {
                settlement.settleOnDismiss(for: challenge.id)?.cancel()
            }
        }
        #else
        content
        #endif
    }
}
