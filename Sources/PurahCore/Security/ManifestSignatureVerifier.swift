// Sources/PurahCore/Security/ManifestSignatureVerifier.swift
import Foundation
import CryptoKit

/// Controls how `ManifestSignatureVerifier` handles manifests that omit an
/// Ed25519 signature.
public enum ManifestSignaturePolicy: Sendable, Equatable {
    /// Fail closed: a configured Ed25519 public key and a valid signature are
    /// mandatory. Missing, malformed, wrong-key, or tampered signatures are
    /// strictly rejected.
    case requireSignature
    /// Transition/rollout mode: whenever a signature is present (embedded or
    /// detached), it must verify cleanly against the configured public key;
    /// legacy unsigned manifests without a signature field are permitted.
    case verifyIfPresent
}

/// Failures raised while verifying Ed25519 signatures on remote JSON manifests
/// (`release-info.json` and `Purah-Market/catalog.json`).
public enum ManifestSignatureError: LocalizedError, Sendable, Equatable {
    case invalidManifestFormat
    case missingPublicKey
    case invalidPublicKey
    case missingSignature
    case malformedSignature
    case invalidSignature

    public var errorDescription: String? {
        switch self {
        case .invalidManifestFormat:
            return "Manifest is not a valid JSON object and cannot be verified."
        case .missingPublicKey:
            return "Manifest signature could not be verified because no trusted Ed25519 public key is configured."
        case .invalidPublicKey:
            return "Configured Ed25519 public key is malformed."
        case .missingSignature:
            return "Manifest is missing a required Ed25519 signature."
        case .malformedSignature:
            return "Manifest carries a malformed Ed25519 signature."
        case .invalidSignature:
            return "Manifest Ed25519 signature verification failed; the payload may have been tampered with."
        }
    }
}

/// Verifies Ed25519 (`Curve25519.Signing`) signatures on remote JSON manifests
/// such as `release-info.json` and `Purah-Market/catalog.json`.
///
/// Mirrors (`ReleaseMirror`) are untrusted third-party proxies: signing the
/// canonical JSON payload ensures a rogue mirror cannot alter download URLs,
/// SHA-256 digests, or catalog entries without invalidating the signature.
public struct ManifestSignatureVerifier: Sendable, Equatable {
    public static let defaultSignatureField = "signature"

    /// Optional embedded Ed25519 public keys (32-byte raw representation,
    /// base64-encoded). Once release/catalog signing keys are provisioned in CI,
    /// setting these pins automatically switches `defaultRelease` and
    /// `defaultCatalog` to `.requireSignature`.
    public static let pinnedReleasePublicKeyBase64: String? = nil
    public static let pinnedCatalogPublicKeyBase64: String? = nil

    public let publicKeyRawRepresentation: Data?
    public let policy: ManifestSignaturePolicy
    public let signatureField: String

    public var publicKey: Curve25519.Signing.PublicKey? {
        guard let raw = publicKeyRawRepresentation else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    public init(
        publicKey: Curve25519.Signing.PublicKey,
        policy: ManifestSignaturePolicy = .requireSignature,
        signatureField: String = defaultSignatureField
    ) {
        self.publicKeyRawRepresentation = publicKey.rawRepresentation
        self.policy = policy
        self.signatureField = signatureField
    }

    public init(
        publicKeyBase64: String,
        policy: ManifestSignaturePolicy = .requireSignature,
        signatureField: String = defaultSignatureField
    ) throws {
        guard let raw = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
            throw ManifestSignatureError.invalidPublicKey
        }
        self.publicKeyRawRepresentation = key.rawRepresentation
        self.policy = policy
        self.signatureField = signatureField
    }

    public init(
        publicKey: Curve25519.Signing.PublicKey? = nil,
        policy: ManifestSignaturePolicy,
        signatureField: String = defaultSignatureField
    ) {
        self.publicKeyRawRepresentation = publicKey?.rawRepresentation
        self.policy = policy
        self.signatureField = signatureField
    }

    /// Default verifier for `release-info.json`.
    /// Enforces `.requireSignature` whenever `pinnedReleasePublicKeyBase64` is
    /// populated; otherwise uses explicit `.verifyIfPresent` rollout mode.
    public static var defaultRelease: ManifestSignatureVerifier {
        if let pinned = pinnedReleasePublicKeyBase64,
           let verifier = try? ManifestSignatureVerifier(publicKeyBase64: pinned, policy: .requireSignature) {
            return verifier
        }
        return ManifestSignatureVerifier(publicKey: nil, policy: .verifyIfPresent)
    }

    /// Default verifier for `Purah-Market/catalog.json`.
    /// Enforces `.requireSignature` whenever `pinnedCatalogPublicKeyBase64` is
    /// populated; otherwise uses explicit `.verifyIfPresent` rollout mode.
    public static var defaultCatalog: ManifestSignatureVerifier {
        if let pinned = pinnedCatalogPublicKeyBase64,
           let verifier = try? ManifestSignatureVerifier(publicKeyBase64: pinned, policy: .requireSignature) {
            return verifier
        }
        return ManifestSignatureVerifier(publicKey: nil, policy: .verifyIfPresent)
    }

    // MARK: - Canonicalization & Signing

    /// Produces a deterministic canonical JSON byte representation of a
    /// top-level JSON object with `signatureField` removed, plus the extracted
    /// embedded base64 signature string if present.
    public static func canonicalPayload(
        from manifestData: Data,
        signatureField: String = defaultSignatureField
    ) throws -> (canonicalData: Data, embeddedSignatureBase64: String?) {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: manifestData, options: [])
        } catch {
            throw ManifestSignatureError.invalidManifestFormat
        }
        guard var dict = jsonObject as? [String: Any] else {
            throw ManifestSignatureError.invalidManifestFormat
        }

        var embeddedSignature: String?
        if let rawSig = dict.removeValue(forKey: signatureField) {
            guard let sigString = rawSig as? String else {
                throw ManifestSignatureError.malformedSignature
            }
            let trimmed = sigString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw ManifestSignatureError.malformedSignature
            }
            embeddedSignature = trimmed
        }

        let canonicalData: Data
        do {
            canonicalData = try JSONSerialization.data(
                withJSONObject: dict,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            throw ManifestSignatureError.invalidManifestFormat
        }
        return (canonicalData, embeddedSignature)
    }

    /// Signs a JSON object manifest by computing its canonical payload and
    /// embedding the base64-encoded Ed25519 signature under `signatureField`.
    public static func sign(
        manifestData: Data,
        privateKey: Curve25519.Signing.PrivateKey,
        signatureField: String = defaultSignatureField
    ) throws -> Data {
        let jsonObject = try JSONSerialization.jsonObject(with: manifestData, options: [])
        guard var dict = jsonObject as? [String: Any] else {
            throw ManifestSignatureError.invalidManifestFormat
        }
        dict.removeValue(forKey: signatureField)

        let canonical = try JSONSerialization.data(
            withJSONObject: dict,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        let signature = try privateKey.signature(for: canonical)
        dict[signatureField] = signature.base64EncodedString()

        return try JSONSerialization.data(
            withJSONObject: dict,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    /// Produces a detached base64-encoded Ed25519 signature over raw `payload` bytes.
    public static func signDetached(
        payload: Data,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> String {
        let signature = try privateKey.signature(for: payload)
        return signature.base64EncodedString()
    }

    // MARK: - Verification

    /// Verifies `manifestData` using either an explicit detached base64
    /// signature (signed over raw `manifestData`) or an embedded `signatureField`
    /// inside the JSON object (signed over its canonical payload).
    public func verify(
        manifestData: Data,
        detachedSignatureBase64: String? = nil
    ) throws {
        // 1. Detached signature verification over raw payload bytes
        if let detached = detachedSignatureBase64 {
            let trimmed = detached.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let signatureBytes = Data(base64Encoded: trimmed),
                  signatureBytes.count == 64 else {
                throw ManifestSignatureError.malformedSignature
            }
            guard let key = publicKey else {
                throw ManifestSignatureError.missingPublicKey
            }
            guard key.isValidSignature(signatureBytes, for: manifestData) else {
                throw ManifestSignatureError.invalidSignature
            }
            return
        }

        // 2. Embedded signature verification over canonical JSON object
        let canonicalData: Data
        let embeddedSignature: String?
        do {
            (canonicalData, embeddedSignature) = try Self.canonicalPayload(
                from: manifestData,
                signatureField: signatureField
            )
        } catch ManifestSignatureError.invalidManifestFormat {
            // In unpinned rollout mode with no key configured, let the caller's
            // JSON decoder report malformed JSON with its own domain error.
            if policy == .verifyIfPresent && publicKeyRawRepresentation == nil {
                return
            }
            throw ManifestSignatureError.invalidManifestFormat
        }

        if let sigBase64 = embeddedSignature {
            guard let key = publicKey else {
                throw ManifestSignatureError.missingPublicKey
            }
            guard let signatureBytes = Data(base64Encoded: sigBase64),
                  signatureBytes.count == 64 else {
                throw ManifestSignatureError.malformedSignature
            }
            guard key.isValidSignature(signatureBytes, for: canonicalData) else {
                throw ManifestSignatureError.invalidSignature
            }
            return
        }

        // No signature present in manifest
        switch policy {
        case .requireSignature:
            guard publicKey != nil else {
                throw ManifestSignatureError.missingPublicKey
            }
            throw ManifestSignatureError.missingSignature
        case .verifyIfPresent:
            return
        }
    }
}
