// Sources/PurahCore/Permissions/SigningIdentityChangeNotice.swift
import Foundation

/// Detects the one launch where the app's signing identity changed, so the
/// person is told why macOS is about to ask for Calendar/Reminders again.
///
/// TCC binds a grant to the designated requirement. For the ad-hoc builds up to
/// v0.9.1 that requirement is the cdhash, which no build ever recorded; the
/// first certificate-signed release therefore looks like a brand-new app and
/// the system re-prompts. Nothing in the app can carry the grant across, but it
/// can stop the prompt from looking like a bug.
///
/// Deliberately silent on a fresh install: `hasRunBefore` is false there, and a
/// first launch has no permission to lose.
public enum SigningIdentityChangeNotice {
    static let lastFingerprintKey = "purah.lastSigningCertificateFingerprint"

    public enum Outcome: String, Equatable, Sendable {
        /// Same identity as last launch, or a fresh install.
        case none
        /// The certificate changed (a deliberate fleet migration).
        case identityChanged
        /// The previous build was ad-hoc and this one carries a certificate.
        case migratedFromAdHoc
    }

    /// Pure decision, so the launch path and the tests cannot drift.
    public static func evaluate(
        currentFingerprint: String?,
        previousFingerprint: String?,
        hasRunBefore: Bool
    ) -> Outcome {
        guard hasRunBefore else { return .none }
        switch (previousFingerprint, currentFingerprint) {
        case (.none, .some(_)):
            // The old build recorded nothing because it had no certificate.
            return .migratedFromAdHoc
        case let (.some(previous), .some(current)) where previous != current:
            return .identityChanged
        case (.some, nil):
            // A certificate-signed build was replaced by an ad-hoc one. That is
            // a downgrade, not a migration, and the installer refuses it; the
            // notice still fires so the re-prompt has an explanation.
            return .identityChanged
        default:
            return .none
        }
    }

    /// Records the current fingerprint and reports what the next UI should say.
    @discardableResult
    public static func noteLaunch(
        currentFingerprint: String?,
        hasRunBefore: Bool,
        defaults: UserDefaults
    ) -> Outcome {
        let previous = defaults.string(forKey: lastFingerprintKey)
        let outcome = evaluate(
            currentFingerprint: currentFingerprint,
            previousFingerprint: previous,
            hasRunBefore: hasRunBefore
        )
        if let currentFingerprint {
            defaults.set(currentFingerprint, forKey: lastFingerprintKey)
        } else {
            defaults.removeObject(forKey: lastFingerprintKey)
        }
        return outcome
    }
}
