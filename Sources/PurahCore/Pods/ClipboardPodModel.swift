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

    /// Generates CSS `rgb(...)` / `rgba(...)` color literal for web and design workflows.
    public var cssColorSnippet: String? {
        switch type {
        case .color(_, let r, let g, let b, let a):
            let rInt = min(max(Int((r * 255.0).rounded()), 0), 255)
            let gInt = min(max(Int((g * 255.0).rounded()), 0), 255)
            let bInt = min(max(Int((b * 255.0).rounded()), 0), 255)
            if a < 0.999 {
                return String(format: "rgba(%d, %d, %d, %.2f)", rInt, gInt, bInt, a)
            } else {
                return "rgb(\(rInt), \(gInt), \(bInt))"
            }
        default:
            return nil
        }
    }

    /// Allocation-light compact relative age token (`"now"`, `"3m"`, `"2h"`, `"4d"`, `"2w"`),
    /// avoiding `RelativeDateTimeFormatter` churn during 120Hz scroll sweeps.
    public func relativeAgeLabel(relativeTo now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(timestamp)))
        if elapsed < 60 {
            return "now"
        } else if elapsed < 3_600 {
            return "\(elapsed / 60)m"
        } else if elapsed < 86_400 {
            return "\(elapsed / 3_600)h"
        } else if elapsed < 604_800 {
            return "\(elapsed / 86_400)d"
        } else {
            return "\(elapsed / 604_800)w"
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
            if str.utf8.count <= 16_384 {
                return str
            }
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
    /// Pre-trimmed, pre-lowercased query prepared once before scanning a collection of targets.
    public struct PreparedQuery: Sendable {
        public let cleanQuery: String
        let asciiBytes: [UInt8]?

        public var isEmpty: Bool { cleanQuery.isEmpty }

        public init(_ query: String) {
            let parsedASCII: [UInt8]? = {
                func scan(_ buffer: UnsafeBufferPointer<UInt8>) -> [UInt8]? {
                    let count = buffer.count
                    guard count > 0, let ptr = buffer.baseAddress else { return [] }
                    var start = 0
                    while start < count {
                        let b = ptr[start]
                        if b >= 0x80 { return nil }
                        if !FuzzySearchEngine.isASCIIWhitespace(b) { break }
                        start &+= 1
                    }
                    var end = count
                    while end > start {
                        let b = ptr[end &- 1]
                        if b >= 0x80 { return nil }
                        if !FuzzySearchEngine.isASCIIWhitespace(b) { break }
                        end &-= 1
                    }
                    let trimmedCount = end &- start
                    guard trimmedCount > 0 else { return [] }
                    var lowerBytes: [UInt8] = []
                    lowerBytes.reserveCapacity(trimmedCount)
                    var i = start
                    while i < end {
                        let b = ptr[i]
                        if b >= 0x80 { return nil }
                        lowerBytes.append(FuzzySearchEngine.asciiLower(b))
                        i &+= 1
                    }
                    return lowerBytes
                }

                if let result = query.utf8.withContiguousStorageIfAvailable({ scan($0) }) {
                    return result
                }
                let contiguous = ContiguousArray(query.utf8)
                return contiguous.withUnsafeBufferPointer { scan($0) }
            }()

            if let ascii = parsedASCII {
                self.asciiBytes = ascii
                self.cleanQuery = ascii.isEmpty ? "" : String(decoding: ascii, as: UTF8.self)
            } else {
                self.asciiBytes = nil
                self.cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
        }
    }

    @inline(__always)
    fileprivate static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || (b >= 0x09 && b <= 0x0D)
    }

    @inline(__always)
    fileprivate static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }

    /// Evaluates whether `query` fuzzy-matches `target` and returns (matched, score).
    /// Higher score indicates higher relevance.
    public static func match(query: String, in target: String) -> (matched: Bool, score: Int) {
        match(prepared: PreparedQuery(query), in: target)
    }

    /// Evaluates whether a pre-prepared `PreparedQuery` fuzzy-matches `target` and returns (matched, score).
    /// Uses a zero-allocation UTF-8 byte fast path for ASCII queries.
    public static func match(prepared: PreparedQuery, in target: String) -> (matched: Bool, score: Int) {
        guard !prepared.isEmpty else { return (true, 0) }

        if let qBytes = prepared.asciiBytes {
            if let result = target.utf8.withContiguousStorageIfAvailable({ buffer in
                matchASCII(queryBytes: qBytes, in: buffer)
            }) {
                return result
            }
            let contiguous = ContiguousArray(target.utf8)
            return contiguous.withUnsafeBufferPointer { buffer in
                matchASCII(queryBytes: qBytes, in: buffer)
            }
        }

        // Non-ASCII path (CJK / accented queries):
        // 1. Case-insensitive substring check without allocating a full lowercased copy on non-matches.
        let cleanQuery = prepared.cleanQuery
        if let range = target.range(of: cleanQuery, options: .caseInsensitive) {
            let distance = target[..<range.lowerBound].utf8.count
            return (true, 2000 - min(distance * 2, 1000))
        }

        // 2. Bounded Unicode subsequence fuzzy match.
        let cleanTarget = String(target.purahSafeUTF8Prefix(maxBytes: 4_096)).lowercased()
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

    @inline(__always)
    private static func findByte(
        _ byte: UInt8,
        in base: UnsafePointer<UInt8>,
        from start: Int,
        end: Int
    ) -> Int? {
        let len = end &- start
        guard len > 0 else { return nil }
        guard let found = memchr(base.advanced(by: start), Int32(byte), len) else {
            return nil
        }
        return UnsafeRawPointer(found) - UnsafeRawPointer(base)
    }

    @inline(__always)
    private static func findCaseInsensitiveByte(
        lower: UInt8,
        upper: UInt8,
        in base: UnsafePointer<UInt8>,
        from start: Int,
        end: Int
    ) -> Int? {
        let len = end &- start
        guard len > 0 else { return nil }
        let loHit = memchr(base.advanced(by: start), Int32(lower), len)
        if upper == lower {
            guard let loHit else { return nil }
            return UnsafeRawPointer(loHit) - UnsafeRawPointer(base)
        }
        let loOffset: Int? = loHit.map { UnsafeRawPointer($0) - UnsafeRawPointer(base) }
        let upperEnd = loOffset ?? end
        let upperLen = upperEnd &- start
        if upperLen > 0, let hiHit = memchr(base.advanced(by: start), Int32(upper), upperLen) {
            return UnsafeRawPointer(hiHit) - UnsafeRawPointer(base)
        }
        return loOffset
    }

    private static func matchASCII(
        queryBytes: [UInt8],
        in targetBuffer: UnsafeBufferPointer<UInt8>
    ) -> (matched: Bool, score: Int) {
        let qCount = queryBytes.count
        let tCount = targetBuffer.count
        guard qCount > 0 else { return (true, 0) }
        guard qCount <= tCount, let tPtr = targetBuffer.baseAddress else { return (false, 0) }

        return queryBytes.withUnsafeBufferPointer { qBuffer in
            guard let qPtr = qBuffer.baseAddress else { return (true, 0) }

            // Subsequence pass using SIMD-backed memchr.
            // Because every exact substring is also a subsequence, a miss here
            // immediately proves neither Step 1 nor Step 2 can match.
            var searchFrom = 0
            var firstHit = -1
            var prevHit = -2
            var consecutiveMatches = 0
            var subScore = 0

            var qi = 0
            while qi < qCount {
                let qb = qPtr[qi]
                let qbUpper = (qb >= 97 && qb <= 122) ? (qb &- 32) : qb
                guard let hit = findCaseInsensitiveByte(
                    lower: qb,
                    upper: qbUpper,
                    in: tPtr,
                    from: searchFrom,
                    end: tCount
                ) else {
                    return (false, 0)
                }
                if qi == 0 {
                    firstHit = hit
                } else if hit != prevHit &+ 1 {
                    consecutiveMatches = 0
                }
                subScore &+= 10 &+ (consecutiveMatches &* 8)
                consecutiveMatches &+= 1
                prevHit = hit
                searchFrom = hit &+ 1
                qi &+= 1
            }

            // Contiguous match starting at the first occurrence of q[0] is guaranteed earliest exact match.
            if prevHit &- firstHit == qCount &- 1 {
                return (true, 2000 - min(firstHit * 2, 1000))
            }

            // Step 1: Exact case-insensitive substring scan starting at `firstHit`.
            let q0 = qPtr[0]
            let q0Upper = (q0 >= 97 && q0 <= 122) ? (q0 &- 32) : q0
            let maxExactEnd = tCount &- qCount &+ 1
            var nextLower = findByte(q0, in: tPtr, from: firstHit, end: maxExactEnd)
            var nextUpper = (q0Upper != q0) ? findByte(q0Upper, in: tPtr, from: firstHit, end: maxExactEnd) : nil

            while nextLower != nil || nextUpper != nil {
                let pos: Int
                if let lo = nextLower, let hi = nextUpper {
                    if lo < hi {
                        pos = lo
                        nextLower = findByte(q0, in: tPtr, from: lo &+ 1, end: maxExactEnd)
                    } else {
                        pos = hi
                        nextUpper = findByte(q0Upper, in: tPtr, from: hi &+ 1, end: maxExactEnd)
                    }
                } else if let lo = nextLower {
                    pos = lo
                    nextLower = findByte(q0, in: tPtr, from: lo &+ 1, end: maxExactEnd)
                } else if let hi = nextUpper {
                    pos = hi
                    nextUpper = findByte(q0Upper, in: tPtr, from: hi &+ 1, end: maxExactEnd)
                } else {
                    break
                }

                var j = 1
                while j < qCount {
                    let tb = tPtr[pos &+ j]
                    let tl = (tb >= 65 && tb <= 90) ? (tb &+ 32) : tb
                    if tl != qPtr[j] {
                        break
                    }
                    j &+= 1
                }
                if j == qCount {
                    return (true, 2000 - min(pos * 2, 1000))
                }
            }

            // Step 2: Subsequence fuzzy match score.
            return (true, subScore)
        }
    }
}
