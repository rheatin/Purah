// Sources/PurahCore/Updater/AppReleaseInfo.swift
import Foundation

public struct AppReleaseInfo: Codable, Sendable, Equatable {
    public let version: String
    public let releaseDate: Date
    public let releaseNotes: String
    public let downloadURL: URL
    public let isMandatory: Bool

    /// Lowercase hex SHA-256 of the archive at `downloadURL`, when the release
    /// publishes one.
    ///
    /// `release.sh` has always written a `sha256` into `release-info.json` and
    /// GitHub reports a per-asset `digest`, but nothing read either — the field
    /// was parsed away and the download went straight to the installer. A
    /// truncated or tampered archive therefore only failed later, inside a
    /// script that had already made the app quit. Optional because an older
    /// release, or a manifest we cannot verify, must still be *reported* to the
    /// user; it just cannot be installed automatically.
    public let sha256: String?

    /// The signing certificate this release was published with, as the SHA-1
    /// of its DER leaf certificate.
    ///
    /// macOS binds Calendar/Reminders/Microphone grants to that certificate, so
    /// a release signed by a *different* one cannot safely replace an installed
    /// copy: the swap would succeed and every grant would re-prompt. The
    /// updater compares this with its own certificate before downloading, and
    /// older manifests that omit it keep working.
    public let signingCertFingerprint: String?

    /// Per-language release notes, keyed by BCP-47-ish language tag
    /// (`"en"`, `"zh-Hans"`, `"zh-Hant"`, or a bare `"zh"`).
    ///
    /// Optional so an older `release-info.json` — and any release that only
    /// ever wrote one note — still decodes. `releaseNotes` stays the fallback
    /// for every language, which is what makes adding this field additive
    /// rather than a manifest format change.
    public let localizedReleaseNotes: [String: String]?

    public init(
        version: String,
        releaseDate: Date = Date(),
        releaseNotes: String,
        downloadURL: URL,
        isMandatory: Bool = false,
        sha256: String? = nil,
        localizedReleaseNotes: [String: String]? = nil,
        signingCertFingerprint: String? = nil
    ) {
        self.version = version
        self.releaseDate = releaseDate
        self.releaseNotes = releaseNotes
        self.downloadURL = downloadURL
        self.isMandatory = isMandatory
        self.sha256 = sha256.map { $0.lowercased() }
        self.localizedReleaseNotes = localizedReleaseNotes
        self.signingCertFingerprint = signingCertFingerprint.map { $0.lowercased() }
    }

    /// A manifest missing `isMandatory` or `releaseDate` is still a release we
    /// can compare and offer; failing the whole check over a cosmetic field
    /// would turn a working update into an error dialog.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(String.self, forKey: .version)
        releaseDate = try container.decodeIfPresent(Date.self, forKey: .releaseDate) ?? Date()
        releaseNotes = try container.decodeIfPresent(String.self, forKey: .releaseNotes) ?? ""
        downloadURL = try container.decode(URL.self, forKey: .downloadURL)
        isMandatory = try container.decodeIfPresent(Bool.self, forKey: .isMandatory) ?? false
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)?.lowercased()
        localizedReleaseNotes = try container.decodeIfPresent(
            [String: String].self,
            forKey: .localizedReleaseNotes
        )
        signingCertFingerprint = try container.decodeIfPresent(
            String.self,
            forKey: .signingCertFingerprint
        )?.lowercased()
    }

    /// The published certificate digest, if it is genuinely usable: 40 hex
    /// characters, nothing else. A manifest with a truncated or non-hex value
    /// is treated as having published none, so a malformed field cannot force
    /// every client into a manual install.
    public var normalizedSigningCertFingerprint: String? {
        guard let signingCertFingerprint else { return nil }
        let trimmed = signingCertFingerprint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count == 40,
              trimmed.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return trimmed
    }

    /// Release notes in the language the app is showing, falling back along the
    /// chain a person would expect rather than to an empty panel.
    ///
    /// A note that is only whitespace counts as missing: `release.sh` writes an
    /// entry for every file it was given, and an empty file must not win over a
    /// translated sibling. Keys are compared case-insensitively so a manifest
    /// written as `"EN"` or `"zh-hans"` still matches.
    public func releaseNotes(for language: AppLanguage) -> String {
        let available = normalizedLocalizedNotes()
        for key in Self.localizedNoteKeys(for: language) {
            if let note = available[key] {
                return note
            }
        }
        return releaseNotes
    }

    /// Most specific tag first, then broader ones, then English, then the base
    /// `releaseNotes` field (the caller's final fallback).
    static func localizedNoteKeys(for language: AppLanguage) -> [String] {
        switch language {
        case .english:
            return ["en"]
        case .chinese:
            return ["zh-hans", "zh", "en"]
        case .traditionalChinese:
            return ["zh-hant", "zh-hans", "zh", "en"]
        case .system:
            // The caller resolves `.system` before asking (LocalizationManager
            // knows the OS preference). Answering with the base field keeps a
            // direct caller from guessing wrong.
            return []
        }
    }

    /// Whitespace-only entries removed, keys lowercased, original text kept.
    private func normalizedLocalizedNotes() -> [String: String] {
        guard let localizedReleaseNotes else { return [:] }
        var result: [String: String] = [:]
        for (rawKey, rawValue) in localizedReleaseNotes {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty,
                  !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            result[key] = rawValue
        }
        return result
    }

    /// A digest we can compare against: 64 hex characters, nothing else.
    public var normalizedSHA256: String? {
        guard let sha256 else { return nil }
        let trimmed = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count == 64,
              trimmed.allSatisfy({ $0.isHexDigit }) else { return nil }
        return trimmed
    }
}
