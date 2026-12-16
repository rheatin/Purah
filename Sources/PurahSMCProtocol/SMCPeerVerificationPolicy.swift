import Foundation

public struct SMCPeerVerificationConfig: Sendable, Equatable {
    public static let sha256DigestByteCount = 32

    public let requiredAppIdentifier: String
    public let expectedLeafCertificateSHA256: Data?
    /// Fail-closed by default (`false`). Only explicitly configured ad-hoc debug
    /// environments may opt in to accepting peers when the expected certificate
    /// fingerprint is absent.
    public let allowMissingExpectedCertificateFingerprint: Bool

    public init(
        requiredAppIdentifier: String = SMCHelperConstants.requiredClientIdentifier,
        expectedLeafCertificateSHA256: Data?,
        allowMissingExpectedCertificateFingerprint: Bool = false
    ) {
        self.requiredAppIdentifier = requiredAppIdentifier
        self.expectedLeafCertificateSHA256 = expectedLeafCertificateSHA256
        self.allowMissingExpectedCertificateFingerprint = allowMissingExpectedCertificateFingerprint
    }
}

public struct SMCPeerSigningSnapshot: Sendable, Equatable {
    public let auditTokenPID: Int32
    public let signingIdentifier: String?
    public let meetsCodeValidityRequirement: Bool
    public let leafCertificateSHA256: Data?

    public init(
        auditTokenPID: Int32,
        signingIdentifier: String?,
        meetsCodeValidityRequirement: Bool,
        leafCertificateSHA256: Data?
    ) {
        self.auditTokenPID = auditTokenPID
        self.signingIdentifier = signingIdentifier
        self.meetsCodeValidityRequirement = meetsCodeValidityRequirement
        self.leafCertificateSHA256 = leafCertificateSHA256
    }
}

public enum SMCPeerVerificationFailure: String, Sendable, Equatable {
    case auditTokenUnavailable
    case invalidAuditToken
    case guestCodeLookupFailed
    case codeValidityFailed
    case identifierMismatch
    case missingExpectedCertificateFingerprint
    case invalidExpectedCertificateFingerprint
    case missingPeerCertificateFingerprint
    case certificateFingerprintMismatch
}

public enum SMCPeerVerificationDecision: Sendable, Equatable {
    case allowed
    case rejected(SMCPeerVerificationFailure)

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

public enum SMCPeerVerifierPolicy: Sendable {
    /// Builds the default verification config for `PurahSMCHelper`.
    ///
    /// On release builds (`isDebugBuild == false`), missing expected leaf
    /// certificate fingerprints ALWAYS fail closed. On debug builds, missing
    /// fingerprints are allowed only when the helper binary itself is explicitly
    /// ad-hoc signed (never when self code inspection fails).
    public static func makeDefaultConfig(
        selfLeafCertificateSHA256: Data?,
        selfIsAdHocSigned: Bool,
        isDebugBuild: Bool,
        requiredAppIdentifier: String = SMCHelperConstants.requiredClientIdentifier
    ) -> SMCPeerVerificationConfig {
        let allowMissing = isDebugBuild && selfLeafCertificateSHA256 == nil && selfIsAdHocSigned
        return SMCPeerVerificationConfig(
            requiredAppIdentifier: requiredAppIdentifier,
            expectedLeafCertificateSHA256: selfLeafCertificateSHA256,
            allowMissingExpectedCertificateFingerprint: allowMissing
        )
    }

    public static func evaluate(
        peer: SMCPeerSigningSnapshot,
        config: SMCPeerVerificationConfig
    ) -> SMCPeerVerificationDecision {
        guard peer.auditTokenPID > 0 else {
            return .rejected(.invalidAuditToken)
        }
        guard peer.meetsCodeValidityRequirement else {
            return .rejected(.codeValidityFailed)
        }
        guard peer.signingIdentifier == config.requiredAppIdentifier else {
            return .rejected(.identifierMismatch)
        }

        if let expected = config.expectedLeafCertificateSHA256 {
            guard expected.count == SMCPeerVerificationConfig.sha256DigestByteCount else {
                return .rejected(.invalidExpectedCertificateFingerprint)
            }
            guard let actual = peer.leafCertificateSHA256,
                  actual.count == SMCPeerVerificationConfig.sha256DigestByteCount else {
                return .rejected(.missingPeerCertificateFingerprint)
            }
            guard actual == expected else {
                return .rejected(.certificateFingerprintMismatch)
            }
            return .allowed
        }

        guard config.allowMissingExpectedCertificateFingerprint else {
            return .rejected(.missingExpectedCertificateFingerprint)
        }
        return .allowed
    }
}
