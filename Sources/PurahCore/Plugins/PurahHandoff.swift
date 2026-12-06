// Sources/PurahCore/Plugins/PurahHandoff.swift
import Foundation

/// Semantic data kind transferred between Purah pods (built-in, C-ABI `.dylib`, or JS).
public enum PurahHandoffKind: String, Codable, Sendable, CaseIterable, Hashable {
    case text
    case url
    case file
    case image
    case color
}

/// A named capability a pod advertises to accept cross-pod handoffs (and rail drops).
public struct PurahHandoffTarget: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let acceptedKinds: [PurahHandoffKind]
    public let autoExpandDrawer: Bool

    public init(
        id: String,
        title: String,
        systemImage: String = "arrow.turn.up.right",
        acceptedKinds: [PurahHandoffKind],
        autoExpandDrawer: Bool = true
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.acceptedKinds = acceptedKinds
        self.autoExpandDrawer = autoExpandDrawer
    }

    enum CodingKeys: String, CodingKey {
        case id, title, systemImage, acceptedKinds, autoExpandDrawer
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        systemImage = try container.decodeIfPresent(String.self, forKey: .systemImage) ?? "arrow.turn.up.right"
        let rawKinds = try container.decodeIfPresent([String].self, forKey: .acceptedKinds) ?? []
        acceptedKinds = rawKinds.compactMap { PurahHandoffKind(rawValue: $0) }
        autoExpandDrawer = try container.decodeIfPresent(Bool.self, forKey: .autoExpandDrawer) ?? true
    }

    public func accepts(_ kind: PurahHandoffKind) -> Bool {
        acceptedKinds.contains(kind)
    }
}

/// Wire payload routed from one pod (or rail drop) to another pod.
///
/// Always pass untrusted payloads through `validated()` at the host boundary to
/// enforce the 256 KiB text ceiling, file-count cap, and absolute path hygiene.
public struct PurahHandoffPayload: Codable, Equatable, Sendable {
    public static let maximumTextBytes = 256 * 1024
    public static let maximumFilePaths = 64
    public static let maximumMetadataEntries = 16
    public static let maximumMetadataBytes = 16 * 1024

    /// Single canonical set of image file extensions shared across handoff, shelf, and drop routing.
    public static let imageFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg"
    ]

    public let kind: PurahHandoffKind
    public let text: String?
    public let url: String?
    public let filePaths: [String]?
    public let colorHex: String?
    public let title: String?
    public let sourcePluginId: String?
    public let metadata: [String: String]?

    public init(
        kind: PurahHandoffKind,
        text: String? = nil,
        url: String? = nil,
        filePaths: [String]? = nil,
        colorHex: String? = nil,
        title: String? = nil,
        sourcePluginId: String? = nil,
        metadata: [String: String]? = nil
    ) {
        self.kind = kind
        self.text = text
        self.url = url
        self.filePaths = filePaths
        self.colorHex = colorHex
        self.title = title
        self.sourcePluginId = sourcePluginId
        self.metadata = metadata
    }

    // MARK: - Convenience Factories

    public static func text(
        _ text: String,
        title: String? = nil,
        sourcePluginId: String? = nil,
        metadata: [String: String]? = nil
    ) -> PurahHandoffPayload {
        PurahHandoffPayload(
            kind: .text,
            text: text,
            title: title,
            sourcePluginId: sourcePluginId,
            metadata: metadata
        )
    }

    public static func url(
        _ url: String,
        title: String? = nil,
        sourcePluginId: String? = nil,
        metadata: [String: String]? = nil
    ) -> PurahHandoffPayload {
        PurahHandoffPayload(
            kind: .url,
            text: url,
            url: url,
            title: title,
            sourcePluginId: sourcePluginId,
            metadata: metadata
        )
    }

    public static func files(
        _ paths: [String],
        kind: PurahHandoffKind = .file,
        title: String? = nil,
        sourcePluginId: String? = nil,
        metadata: [String: String]? = nil
    ) -> PurahHandoffPayload {
        PurahHandoffPayload(
            kind: kind == .image ? .image : .file,
            filePaths: paths,
            title: title,
            sourcePluginId: sourcePluginId,
            metadata: metadata
        )
    }

    public static func color(
        _ colorHex: String,
        title: String? = nil,
        sourcePluginId: String? = nil
    ) -> PurahHandoffPayload {
        PurahHandoffPayload(
            kind: .color,
            text: colorHex,
            colorHex: colorHex,
            title: title,
            sourcePluginId: sourcePluginId
        )
    }

    /// Returns a copy with `sourcePluginId` stamped by the host (prevents spoofing).
    public func withSourcePluginId(_ pluginId: String) -> PurahHandoffPayload {
        PurahHandoffPayload(
            kind: kind,
            text: text,
            url: url,
            filePaths: filePaths,
            colorHex: colorHex,
            title: title,
            sourcePluginId: pluginId,
            metadata: metadata
        )
    }

    /// Primary human-readable string representation for text-accepting targets.
    public var displayText: String? {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        if let url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return url
        }
        if let colorHex, !colorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return colorHex
        }
        if let filePaths, !filePaths.isEmpty {
            return filePaths.joined(separator: "\n")
        }
        return nil
    }

    /// Validates and normalizes the payload at the host handoff boundary.
    /// Returns `nil` if the payload violates size, path traversal, or emptiness rules.
    public func validated() -> PurahHandoffPayload? {
        if let text, text.utf8.count > Self.maximumTextBytes {
            return nil
        }
        if let title, title.utf8.count > 4096 {
            return nil
        }
        if let metadata {
            guard metadata.count <= Self.maximumMetadataEntries else { return nil }
            let metadataBytes = metadata.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
            guard metadataBytes <= Self.maximumMetadataBytes else { return nil }
        }

        let normalizedFiles: [String]?
        if let rawPaths = filePaths {
            guard rawPaths.count <= Self.maximumFilePaths else { return nil }
            var cleaned: [String] = []
            cleaned.reserveCapacity(rawPaths.count)
            for raw in rawPaths {
                guard let safe = Self.validatedAbsolutePath(raw) else { return nil }
                cleaned.append(safe)
            }
            normalizedFiles = cleaned.isEmpty ? nil : cleaned
        } else {
            normalizedFiles = nil
        }

        let normalizedURL: String?
        if let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            guard rawURL.utf8.count <= 8192,
                  let parsed = URL(string: rawURL),
                  let scheme = parsed.scheme, !scheme.isEmpty else {
                return nil
            }
            normalizedURL = rawURL
        } else {
            normalizedURL = nil
        }

        let normalizedColor: String?
        if let rawColor = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines), !rawColor.isEmpty {
            guard rawColor.utf8.count <= 64 else { return nil }
            normalizedColor = rawColor
        } else {
            normalizedColor = nil
        }

        switch kind {
        case .text:
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
        case .url:
            guard normalizedURL != nil else { return nil }
        case .file, .image:
            guard let normalizedFiles, !normalizedFiles.isEmpty else { return nil }
        case .color:
            guard normalizedColor != nil else { return nil }
        }

        return PurahHandoffPayload(
            kind: kind,
            text: text,
            url: normalizedURL,
            filePaths: normalizedFiles,
            colorHex: normalizedColor,
            title: title,
            sourcePluginId: sourcePluginId,
            metadata: metadata
        )
    }

    /// Rejects relative paths, NUL bytes, and `..` traversal components before normalizing.
    public static func validatedAbsolutePath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 4096,
              trimmed.hasPrefix("/"),
              !trimmed.contains("\0") else {
            return nil
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains("..") else {
            return nil
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }
}

/// Outbound envelope sent by external C-ABI and JavaScript plugins via `handoff_send`.
public struct PurahHandoffSendEnvelope: Codable, Equatable, Sendable {
    public let payload: PurahHandoffPayload
    public let targetPluginId: String
    public let targetId: String?

    public init(payload: PurahHandoffPayload, targetPluginId: String, targetId: String? = nil) {
        self.payload = payload
        self.targetPluginId = targetPluginId
        self.targetId = targetId
    }
}
