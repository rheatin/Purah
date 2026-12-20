// Sources/PurahCore/Pods/QuickNotePodModel.swift
import Foundation

public struct NoteContent: Codable, Sendable, Equatable {
    public var text: String
    public var lastModified: Date

    public init(
        text: String = "# Purah Quick Scratchpad\n- Verify macOS liquid edge sensors\n- Calibrate display geometry",
        lastModified: Date = Date()
    ) {
        self.text = text
        self.lastModified = lastModified
    }
}

// MARK: - Text metrics

/// The one word counter. The drawer's footer and the document model both show
/// it, and two copies drift the moment one is changed.
public enum NoteText {
    /// CJK-aware word count: each CJK ideograph / kana / Hangul syllable counts
    /// as one word, while contiguous Latin/alphanumeric sequences count as one
    /// word per token (ignoring standalone Markdown/punctuation syntax).
    public static func wordCount(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let scalars = Array(text.unicodeScalars)
        var count = 0
        var inWord = false

        for index in scalars.indices {
            let scalar = scalars[index]
            if isCJKWordScalar(scalar) {
                if inWord {
                    count += 1
                    inWord = false
                }
                count += 1
            } else if isNonCJKWordScalar(scalar) {
                inWord = true
            } else if inWord,
                      isWordInternalConnector(scalar),
                      index + 1 < scalars.count,
                      isNonCJKWordScalar(scalars[index + 1]) {
                // Keep contractions (don't), hyphenated words (edge-rail), and
                // decimal version numbers (6.2) as a single word token.
                continue
            } else if inWord {
                count += 1
                inWord = false
            }
        }

        if inWord {
            count += 1
        }
        return count
    }

    /// Fast single-pass count of GFM task list items (`- [ ]`, `- [x]`, `* [ ]`, `+ [ ]`)
    /// so the Quick Notes status bar can display live task completion progress.
    public static func checklistCounts(in text: String) -> (completed: Int, total: Int) {
        guard text.contains("[") else { return (0, 0) }
        var completed = 0
        var total = 0
        text.enumerateLines { line, _ in
            var idx = line.startIndex
            while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
                idx = line.index(after: idx)
            }
            guard idx < line.endIndex else { return }
            let bullet = line[idx]
            guard bullet == "-" || bullet == "*" || bullet == "+" else { return }
            let afterBullet = line.index(after: idx)
            guard afterBullet < line.endIndex && (line[afterBullet] == " " || line[afterBullet] == "\t") else { return }
            var bracketIdx = line.index(after: afterBullet)
            while bracketIdx < line.endIndex && (line[bracketIdx] == " " || line[bracketIdx] == "\t") {
                bracketIdx = line.index(after: bracketIdx)
            }
            guard bracketIdx < line.endIndex && line[bracketIdx] == "[" else { return }
            let stateIdx = line.index(after: bracketIdx)
            guard stateIdx < line.endIndex else { return }
            let stateChar = line[stateIdx]
            guard stateChar == " " || stateChar == "x" || stateChar == "X" else { return }
            let closeIdx = line.index(after: stateIdx)
            guard closeIdx < line.endIndex && line[closeIdx] == "]" else { return }
            let afterClose = line.index(after: closeIdx)
            guard afterClose == line.endIndex || line[afterClose] == " " || line[afterClose] == "\t" else { return }
            total += 1
            if stateChar == "x" || stateChar == "X" {
                completed += 1
            }
        }
        return (completed, total)
    }

    private static func isCJKWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF,   // CJK Unified Ideographs Extension A
             0x4E00...0x9FFF,   // CJK Unified Ideographs
             0xF900...0xFAFF,   // CJK Compatibility Ideographs
             0x20000...0x2EBEF, // CJK Unified Ideographs Extensions B–F
             0x3040...0x309F,   // Hiragana
             0x30A0...0x30FF,   // Katakana
             0x31F0...0x31FF,   // Katakana Phonetic Extensions
             0xAC00...0xD7AF:   // Hangul Syllables
            return true
        default:
            return false
        }
    }

    private static func isNonCJKWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        guard !isCJKWordScalar(scalar) else { return false }
        return scalar.properties.isAlphabetic || CharacterSet.decimalDigits.contains(scalar)
    }

    private static func isWordInternalConnector(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0027, // '
             0x2019, // ’
             0x002D, // -
             0x002E: // .
            return true
        default:
            return false
        }
    }
}

/// A note's single label: the name it is filed under and the colour the dot
/// next to the title shows. One note carries at most one tag, so the dot can
/// answer "what kind of note is this" without a second dimension to read.
public struct NoteTag: Identifiable, Codable, Sendable, Hashable {
    public var id: String { name }
    public let name: String
    public let colorHex: String

    public init(name: String, colorHex: String) {
        self.name = name
        self.colorHex = colorHex
    }
}

/// Rich Markdown document managed by Quick Notes with a single tag and star protection.
public struct NoteDocument: Identifiable, Codable, Sendable, Equatable, PurahStorableItem {
    public static let maxDerivedTitleLength = 48

    public let id: String
    public var title: String
    /// Name of the note's tag; empty means untagged.
    public var tag: String
    public var content: String
    public var timestamp: Date
    public var isFavorite: Bool
    /// Relative path inside a mounted external Markdown folder (e.g. `"Work/spec.md"`).
    /// `nil` for built-in managed notes.
    public var externalRelativePath: String?

    public var isPinned: Bool {
        get { isFavorite }
        set { isFavorite = newValue }
    }

    public init(
        id: String = UUID().uuidString,
        title: String = "Untitled Note",
        tag: String = "",
        content: String = "",
        timestamp: Date = Date(),
        isFavorite: Bool = false,
        externalRelativePath: String? = nil
    ) {
        self.id = id
        self.title = title
        self.tag = tag
        self.content = content
        self.timestamp = timestamp
        self.isFavorite = isFavorite
        self.externalRelativePath = externalRelativePath
    }

    /// `tag` and `externalRelativePath` are absent from older stored notes.
    /// Missing keys must never fail decoding of the collection.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        tag = try container.decodeIfPresent(String.self, forKey: .tag) ?? ""
        content = try container.decode(String.self, forKey: .content)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        isFavorite = try container.decode(Bool.self, forKey: .isFavorite)
        externalRelativePath = try container.decodeIfPresent(String.self, forKey: .externalRelativePath)
    }

    /// Derives an appropriate title from the first heading or first line of markdown,
    /// skipping optional YAML frontmatter blocks (`--- ... ---`).
    public static func deriveTitle(from markdown: String, fallback: String = "Untitled Note") -> String {
        let lines = markdown.components(separatedBy: .newlines)
        var startIndex = 0
        if let first = lines.first?.trimmingCharacters(in: .whitespaces), first == "---" {
            if let closingOffset = lines.dropFirst().firstIndex(where: {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return t == "---" || t == "..."
            }) {
                startIndex = closingOffset + 1
            }
        }

        for line in lines[startIndex...] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard !trimmed.hasPrefix("- ") && !trimmed.hasPrefix("* ") && !trimmed.hasPrefix("- [") else { continue }

            // Strip any leading '#', '>', '*', '_', '`', and whitespace characters
            let stripped = trimmed
                .drop(while: { $0 == "#" || $0 == ">" || $0 == "*" || $0 == "_" || $0 == "`" || $0.isWhitespace })
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !stripped.isEmpty {
                return String(stripped.prefix(Self.maxDerivedTitleLength))
            }
        }
        return fallback
    }

    /// Word count of the document content
    public var wordCount: Int {
        NoteText.wordCount(in: content)
    }

    /// Character count of the document content
    public var characterCount: Int {
        content.count
    }
}
