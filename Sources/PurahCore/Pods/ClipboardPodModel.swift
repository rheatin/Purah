// Sources/PurahCore/Pods/ClipboardPodModel.swift
import CryptoKit
import Foundation

public extension String {
    /// Returns a UTF-8 prefix of at most `maxBytes` bytes in O(1) time without splitting
    /// a multi-byte UTF-8 scalar or scanning the full string.
    func purahSafeUTF8Prefix(maxBytes: Int) -> Substring {
        guard maxBytes > 0 else { return self[startIndex..<startIndex] }
        let utf8View = self.utf8
        guard utf8View.count > maxBytes else { return self[startIndex..<endIndex] }
        var cut = utf8View.index(utf8View.startIndex, offsetBy: maxBytes)
        // Walk back at most 3 UTF-8 continuation bytes (10xxxxxx) to land on a scalar start boundary.
        while cut > utf8View.startIndex && (utf8View[cut] & 0b1100_0000) == 0b1000_0000 {
            cut = utf8View.index(before: cut)
        }
        let scalarIdx = cut.samePosition(in: self.unicodeScalars) ?? self.unicodeScalars.startIndex
        return self[startIndex..<scalarIdx]
    }

    /// Returns a UTF-8 suffix of at most `maxBytes` bytes in O(1) time without splitting
    /// a multi-byte UTF-8 scalar or scanning the full string.
    func purahSafeUTF8Suffix(maxBytes: Int) -> Substring {
        guard maxBytes > 0 else { return self[endIndex..<endIndex] }
        let utf8View = self.utf8
        guard utf8View.count > maxBytes else { return self[startIndex..<endIndex] }
        var cut = utf8View.index(utf8View.endIndex, offsetBy: -maxBytes)
        // Walk forward past at most 3 UTF-8 continuation bytes (10xxxxxx) to land on a scalar start boundary.
        while cut < utf8View.endIndex && (utf8View[cut] & 0b1100_0000) == 0b1000_0000 {
            cut = utf8View.index(after: cut)
        }
        let scalarIdx = cut.samePosition(in: self.unicodeScalars) ?? self.unicodeScalars.endIndex
        return self[scalarIdx..<endIndex]
    }
}

public enum ClipboardContentType: Codable, Sendable, Equatable {
    case text(String)
    case color(hex: String, red: Double, green: Double, blue: Double, alpha: Double)
    case image(filePath: String, thumbnailPath: String, pixelWidth: Int, pixelHeight: Int, byteSize: Int)

    public var summary: String {
        switch self {
        case .text(let str):
            let bounded = str.purahSafeUTF8Prefix(maxBytes: 512)
            let trimmed = bounded.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Empty Text" : String(trimmed.prefix(32))
        case .color(let hex, _, _, _, _):
            return hex.uppercased()
        case .image(_, _, let w, let h, let bytes):
            let kb = max(bytes / 1024, 1)
            return "\(w)×\(h) (\(kb) KB)"
        }
    }

    public var isColor: Bool {
        if case .color = self { return true }
        return false
    }

    public var isImage: Bool {
        if case .image = self { return true }
        return false
    }

    public var colorHex: String? {
        if case .color(let hex, _, _, _, _) = self {
            return hex
        }
        return nil
    }
}

public struct ClipboardItem: Identifiable, Codable, Sendable, Equatable, PurahStorableItem {
    public let id: String
    public let type: ClipboardContentType
    public let timestamp: Date
    public var isFavorite: Bool
    /// When a large text clip (> 32 KB UTF-8) is spilled to `Clipboard/assets/`,
    /// holds the relative asset filename (e.g. `"text_<uuid>.txt"`) while `type`
    /// keeps only a bounded 8 KB inline preview.
    public var textAssetFileName: String?
    /// Full UTF-8 byte count of the original text when spilled to disk.
    public var fullTextByteCount: Int?
    /// Full-content SHA-256 hex digest captured from the complete text prior to spilling
    /// to disk so identical re-copies deduplicate in O(1) while interior edits past 8 KB
    /// remain mathematically distinct.
    public var fullTextSHA256: String?

    public var isPinned: Bool {
        get { isFavorite }
        set { isFavorite = newValue }
    }

    public init(
        id: String = UUID().uuidString,
        type: ClipboardContentType,
        timestamp: Date = Date(),
        isFavorite: Bool = false,
        textAssetFileName: String? = nil,
        fullTextByteCount: Int? = nil,
        fullTextSHA256: String? = nil
    ) {
        self.id = id
        self.type = type
        self.timestamp = timestamp
        self.isFavorite = isFavorite
        self.textAssetFileName = textAssetFileName
        self.fullTextByteCount = fullTextByteCount
        self.fullTextSHA256 = fullTextSHA256
    }

    public init(
        id: String = UUID().uuidString,
        type: ClipboardContentType,
        timestamp: Date = Date(),
        isPinned: Bool,
        textAssetFileName: String? = nil,
        fullTextByteCount: Int? = nil,
        fullTextSHA256: String? = nil
    ) {
        self.init(
            id: id,
            type: type,
            timestamp: timestamp,
            isFavorite: isPinned,
            textAssetFileName: textAssetFileName,
            fullTextByteCount: fullTextByteCount,
            fullTextSHA256: fullTextSHA256
        )
    }

    /// Generates idiomatic SwiftUI Color source code for developers
    public var swiftUIColorSnippet: String? {
        switch type {
        case .color(let hex, let r, let g, let b, let a):
            if a < 0.999 {
                let rStr = String(format: "%.3f", r)
                let gStr = String(format: "%.3f", g)
                let bStr = String(format: "%.3f", b)
                let aStr = String(format: "%.2f", a)
                return "Color(red: \(rStr), green: \(gStr), blue: \(bStr), opacity: \(aStr))"
            } else {
                return "Color(hex: \"\(hex.uppercased())\")"
            }
        default:
            return nil
        }
    }

    public var plainTextToCopy: String {
        switch type {
        case .text(let str):
            return str
        case .color(let hex, _, _, _, _):
            return hex.uppercased()
        case .image(let path, _, _, _, _):
            return path
        }
    }

    /// Identity used only for history deduplication.
    ///
    /// `plainTextToCopy` is what the person sees and what search indexes, but a
    /// color whose hex happens to read like text is a different clip. The type
    /// prefix keeps those apart while preserving same-type deduplication.
    var deduplicationKey: String {
        switch type {
        case .text(let value):
            if let sha256 = fullTextSHA256, !sha256.isEmpty {
                if sha256.hasPrefix("text-sha256:") {
                    return sha256
                }
                let byteCount = fullTextByteCount ?? value.utf8.count
                return "text-sha256:\(byteCount):\(sha256)"
            }
            if value.utf8.count > 4_096 {
                return Self.largeTextDeduplicationKey(for: value)
            }
            return "text:\(value)"
        case .color(let hex, let red, let green, let blue, let alpha):
            return "color:\(hex.uppercased()):\(red):\(green):\(blue):\(alpha)"
        case .image(let path, _, _, _, _):
            return "image:\(path)"
        }
    }

    static func largeTextSHA256Hex(for value: String) -> (byteCount: Int, hex: String) {
        var copy = value
        let (byteCount, digest): (Int, SHA256.Digest) = copy.withUTF8 { buf in
            var hasher = SHA256()
            hasher.update(bufferPointer: UnsafeRawBufferPointer(buf))
            return (buf.count, hasher.finalize())
        }
        let hexChars: [UInt8] = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        return (byteCount, String(decoding: out, as: UTF8.self))
    }

    static func largeTextDeduplicationKey(for value: String) -> String {
        let (byteCount, digestHex) = largeTextSHA256Hex(for: value)
        return "text-sha256:\(byteCount):\(digestHex)"
    }

    /// Full searchable text representation for fuzzy query indexing
    public var searchableContent: String {
        switch type {
        case .text(let str):
            return String(str.purahSafeUTF8Prefix(maxBytes: 16_384))
        case .color(let hex, let r, let g, let b, _):
            let rInt = Int(r * 255)
            let gInt = Int(g * 255)
            let bInt = Int(b * 255)
            let cleanHex = hex.replacingOccurrences(of: "#", with: "")
            return "\(hex) \(cleanHex) rgb(\(rInt), \(gInt), \(bInt)) rgb(\(rInt),\(gInt),\(bInt)) color"
        case .image(let path, _, let w, let h, _):
            let filename = URL(fileURLWithPath: path).lastPathComponent
            let ext = URL(fileURLWithPath: path).pathExtension
            return "\(filename) \(ext) \(w)x\(h) \(w) \(h) image photo png"
        }
    }
}

// MARK: - High-Performance Fuzzy Search Matching Engine
public enum FuzzySearchEngine: Sendable {
    /// Evaluates whether `query` fuzzy-matches `target` and returns (matched, score).
    /// Higher score indicates higher relevance.
    public static func match(query: String, in target: String) -> (matched: Bool, score: Int) {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanQuery.isEmpty else { return (true, 0) }
        let cleanTarget = target.lowercased()

        // 1. Exact substring match (prioritize matches appearing earlier)
        if let range = cleanTarget.range(of: cleanQuery) {
            let distance = cleanTarget.distance(from: cleanTarget.startIndex, to: range.lowerBound)
            return (true, 2000 - min(distance * 2, 1000))
        }

        // 2. Word prefix matches (e.g. query "pur" matches word "Purah" in "Project Purah")
        let words = cleanTarget.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        for (idx, word) in words.enumerated() {
            if word.hasPrefix(cleanQuery) {
                return (true, 1500 - idx * 10)
            }
        }

        // 3. Subsequence fuzzy matching (all query characters appear in target in order)
        var queryIdx = cleanQuery.startIndex
        var targetIdx = cleanTarget.startIndex
        var consecutiveMatches = 0
        var score = 0

        while queryIdx < cleanQuery.endIndex && targetIdx < cleanTarget.endIndex {
            if cleanQuery[queryIdx] == cleanTarget[targetIdx] {
                score += 10 + (consecutiveMatches * 8)
                consecutiveMatches += 1
                queryIdx = cleanQuery.index(after: queryIdx)
            } else {
                consecutiveMatches = 0
            }
            targetIdx = cleanTarget.index(after: targetIdx)
        }

        let isFullyMatched = (queryIdx == cleanQuery.endIndex)
        return (isFullyMatched, isFullyMatched ? score : 0)
    }
}
