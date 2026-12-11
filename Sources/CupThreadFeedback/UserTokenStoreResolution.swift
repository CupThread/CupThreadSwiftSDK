import Foundation
import Security

/// The identity a data-erasure call should address, resolved read-only
/// (issue #656). Unlike ``UserTokenStore/token``, resolution never mints or
/// persists a replacement identity and never serves the process-wide
/// ephemeral memo: the caller decides what to do when no real identity can
/// be resolved instead of silently erasing a token the server has never seen.
enum StoredIdentityState: Sendable, Equatable {
    /// The store's persisted token, to erase.
    case found(String)
    /// An adoptable legacy identity a first ``UserTokenStore/token`` read
    /// would adopt, to erase. Distinguished from ``found(_:)`` because the
    /// read-only resolution performed no adoption: after a successful
    /// server erasure the caller must forfeit legacy adoption (see
    /// ``UserTokenStore/forfeitLegacyAdoptionAfterErasure()``) or the next
    /// ``token`` read would resurrect the erased, server-revoked identity.
    case adoptableLegacy(String)
    /// No identity exists anywhere the store can resolve — nothing to mint,
    /// nothing to send.
    case notFound
    /// The backing store or a legacy adoption source could not be read; the
    /// real identity may still exist and must not be guessed.
    case inaccessible(OSStatus)
}

/// Outcome of probing the legacy adoption sources read-only. Shared by
/// ``UserTokenStore/token``'s one-shot adoption and the erasure resolution so
/// both always answer from the same gates.
enum LegacyIdentityProbe: Sendable, Equatable {
    /// No legacy identity is adoptable: adoption (and erasure resolution)
    /// ends with "nothing to adopt".
    case none
    /// Adoption already completed (the committed adoption flag says the
    /// legacy identity was absorbed earlier) or was forfeited — either way,
    /// the store's own (possibly re-minted) identity is authoritative and
    /// the legacy sources must not be consulted again.
    case adoptionCompleted
    /// A legacy source is present but could not be read; adopting or
    /// erasing would guess at an identity that may exist.
    case inaccessible(OSStatus)
    /// A legacy identity the store would adopt on its next ``token`` read.
    case adoptable(String)
}

extension UserTokenStore {
    /// Read-only resolution of the identity a data-erasure call addresses
    /// (issue #656).
    ///
    /// The resolution mirrors ``UserTokenStore/token`` minus the writes: the
    /// persisted token wins, an empty stored item carries no identity, and a
    /// stored-but-unreadable item reports ``StoredIdentityState/inaccessible(_:)``
    /// instead of minting (SEC-7). Legacy adoption sources are consulted
    /// read-only — an upgrade install whose first ``token`` read would adopt
    /// the global legacy identity erases that same identity here — and an
    /// unreadable source reports inaccessible rather than guessing. A store
    /// whose legacy adoption was forfeited (issue #648) reports `notFound`:
    /// the legacy identity is already erased and must never be addressed
    /// again. No read on this path mints, persists, or tombstones anything.
    ///
    /// Synchronized against the same process-wide lock as ``token`` and
    /// ``reset()`` so a concurrent erasure cannot interleave with an
    /// adoption or a reset mid-resolution.
    func storedIdentityForErasure() -> StoredIdentityState {
        Self.processLock.lock()
        defer { Self.processLock.unlock() }

        switch storage.loadResult() {
        case .found(let stored) where !stored.isEmpty:
            return .found(stored)
        case .inaccessible(let status):
            return .inaccessible(status)
        // An empty stored item carries no identity, exactly as the minting
        // path treats it.
        case .found, .notFound:
            break
        }

        switch probeLegacyIdentity() {
        case .adoptable(let inherited):
            return .adoptableLegacy(inherited)
        case .inaccessible(let status):
            return .inaccessible(status)
        case .none, .adoptionCompleted:
            return .notFound
        }
    }

    /// Read-only probe of the legacy adoption gates: the Keychain forfeit
    /// tombstone (issue #648), the adoption flag, the Keychain-held global
    /// identity, and the pre-Keychain `UserDefaults` plaintext, in the same
    /// order ``adoptLegacyIdentityOnce()`` applies them. Performs no writes
    /// — unlike the adoption path, nothing is persisted, deleted, or flagged.
    func probeLegacyIdentity() -> LegacyIdentityProbe {
        // The Keychain forfeit tombstone (issue #648) is checked first, ahead
        // of the `UserDefaults` adoption flag, exactly as the `token` path
        // applied it before this probe was shared: a confirmed reset
        // forfeits adoption outright and survives uninstall/reinstall,
        // while an unreadable tombstone cannot prove the forfeiture did
        // not happen, so adoption (and erasure) is suspended rather than
        // risking the resurrection of an erased, server-revoked identity.
        if let legacyAdoptionForfeitStore {
            switch legacyAdoptionForfeitStore.loadResult() {
            case .found:
                return .adoptionCompleted
            case .inaccessible(let status):
                return .inaccessible(status)
            case .notFound:
                break
            }
        }

        if let adoptionDefaults, let adoptionFlagKey,
           adoptionDefaults.bool(forKey: adoptionFlagKey) {
            return .adoptionCompleted
        }

        if let legacyGlobalStore {
            switch legacyGlobalStore.loadResult() {
            case .found(let inherited) where !inherited.isEmpty:
                return .adoptable(inherited)
            case .inaccessible(let status):
                return .inaccessible(status)
            case .found, .notFound:
                break
            }
        }

        if let legacyUserDefaults,
           let legacyKey,
           let inherited = legacyUserDefaults.string(forKey: legacyKey),
           !inherited.isEmpty {
            return .adoptable(inherited)
        }

        return .none
    }
}
