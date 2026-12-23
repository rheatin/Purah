// Sources/PurahUI/DrawerPanels/QuickNotesMarkdownEngine.swift
// The Markdown parser and NSTextStorage styling engine behind Quick Notes.
//
// Split out of `QuickNoteDrawerView.swift`: this half knows nothing about
// SwiftUI views. It turns a note's text into blocks and applies syntax styling
// to the character ranges of an `NSTextStorage`, which makes it testable
// against attributed strings without a running window.
import AppKit
import Foundation
import PurahCore

public extension NSAttributedString.Key {
    /// Marks any inline Markdown code span (short or long) so emphasis passes skip formatting
    /// delimiters such as `*` or `_` inside inline code.
    static let purahInlineCodeSpan = NSAttributedString.Key("purah.inlineCodeSpan")
    /// Marks short inline Markdown code content eligible for a rounded micro-capsule background.
    static let purahInlineCodeCapsule = NSAttributedString.Key("purah.inlineCodeCapsule")
    /// Marks a 5-character inactive checklist prefix (`- [ ]` / `* [x]` / `+ [X]`) for custom vector checkbox drawing.
    /// Value is an `NSNumber` boolean (`false` = unchecked, `true` = checked).
    static let purahChecklistState = NSAttributedString.Key("purah.checklistState")
    /// Marks a 1-character inactive unordered bullet (`-` / `*` / `+`) for custom multi-level vector bullet drawing.
    /// Value is an `NSNumber` integer (`0, 1, 2...` nesting depth).
    static let purahBulletLevel = NSAttributedString.Key("purah.bulletLevel")
}

/// Classifies inline Markdown code spans into Option C visual treatments:
/// short tokens/flags/identifiers render as a 4pt neutral rounded micro-capsule, while
/// longer shell commands and file paths render as clean backgroundless monospaced semantic highlight.
public enum PurahInlineCodeClassifier: Sendable {
    /// Short tokens/flags/identifiers (`<= 38` chars, no newlines, at most 2 spaces) render as a 4pt neutral rounded micro-capsule.
    /// Longer shell commands / file paths (`> 38` chars or 3+ spaces) render as clean backgroundless monospaced semantic highlight.
    public static func shouldUseCapsule(for rawCode: String) -> Bool {
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), trimmed.count <= 38 else { return false }
        let spaceCount = trimmed.reduce(into: 0) { count, ch in if ch == " " { count += 1 } }
        return spaceCount <= 2
    }
}

/// Ink colors for the AppKit Markdown canvas.
///
/// The engine stays theme-agnostic and testable: callers that render inside a
/// themed drawer pass the active theme's ink, while tests and non-themed
/// callers keep the system label colors.
public struct NotesEditorInk: @unchecked Sendable {
    public let primary: NSColor
    public let secondary: NSColor

    public init(primary: NSColor, secondary: NSColor) {
        self.primary = primary
        self.secondary = secondary
    }

    public static let system = NotesEditorInk(primary: .labelColor, secondary: .secondaryLabelColor)
}

/// The four syntax hues drawn inside a fenced code block.
///
/// Exposed as a value so a test can measure each one against every built-in
/// theme's recessed well. The light palette is deliberately darker than a
/// typical editor's: a code well is a tinted surface, not white, and Sheikah
/// Slate's light well (`#CFC9BA`) cost the previous palette its 4.5:1 margin.
public struct CodeSyntaxPalette {
    public let number: NSColor
    public let function: NSColor
    public let keyword: NSColor
    public let string: NSColor
    public let comment: NSColor

    public init(number: NSColor, function: NSColor, keyword: NSColor, string: NSColor, comment: NSColor) {
        self.number = number
        self.function = function
        self.keyword = keyword
        self.string = string
        self.comment = comment
    }
}

public struct NotesEditorTypography: Equatable, Sendable {
    public let preferredFamily: String?
    public let displayFamily: String?
    public let monoFamily: String?
    public let cjkFamily: String?
    public let fallbackDesign: NSFontDescriptor.SystemDesign
    public let bodySize: CGFloat
    public let isCJKLocale: Bool

    public init(
        preferredFamily: String?,
        displayFamily: String? = nil,
        monoFamily: String? = nil,
        cjkFamily: String?,
        fallbackDesign: NSFontDescriptor.SystemDesign,
        bodySize: CGFloat,
        isCJKLocale: Bool = false
    ) {
        self.preferredFamily = preferredFamily
        self.displayFamily = displayFamily
        self.monoFamily = monoFamily
        self.cjkFamily = cjkFamily
        self.fallbackDesign = fallbackDesign
        self.bodySize = bodySize
        self.isCJKLocale = isCJKLocale
    }

    public static let `default` = NotesEditorTypography(
        preferredFamily: nil,
        displayFamily: nil,
        monoFamily: nil,
        cjkFamily: nil,
        fallbackDesign: .default,
        bodySize: 11.5,
        isCJKLocale: false
    )

    public static let system = NotesEditorTypography.default

    @MainActor
    public static func resolve(
        tokens: PurahSurfaceTokens,
        overrideFontFamily: String?,
        bodySize: CGFloat
    ) -> NotesEditorTypography {
        let language = LocalizationManager.shared.resolvedLanguage
        let isCJKLocale = language == .chinese || language == .traditionalChinese
        let trimmedOverride = overrideFontFamily?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strict 3-tier priority:
        // 1. Per-plugin custom font (if non-empty and installed)
        // 2. Active Theme Pack font (body/display/CJK + typographyStyle)
        // 3. macOS system font fallback
        if let trimmedOverride,
           !trimmedOverride.isEmpty,
           PurahFontResolver.isFontInstalled(trimmedOverride) {
            return NotesEditorTypography(
                preferredFamily: trimmedOverride,
                displayFamily: trimmedOverride,
                monoFamily: tokens.typography.monoFontFamily,
                cjkFamily: nil,
                fallbackDesign: tokens.themePack.typographyStyle.nsFontDesign,
                bodySize: bodySize,
                isCJKLocale: false
            )
        }

        let typography = tokens.typography
        let preferredFamily = typography.bodyFontFamily ?? typography.displayFontFamily
        return NotesEditorTypography(
            preferredFamily: preferredFamily,
            displayFamily: typography.displayFontFamily ?? preferredFamily,
            monoFamily: typography.monoFontFamily,
            cjkFamily: typography.cjkFontFamily,
            fallbackDesign: tokens.themePack.typographyStyle.nsFontDesign,
            bodySize: bodySize,
            isCJKLocale: isCJKLocale
        )
    }

    public func bodyFont(sizeDelta: CGFloat = 0, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        PurahFontResolver.resolvedNSFont(
            preferredFamily: preferredFamily,
            cjkFamily: cjkFamily,
            fallbackDesign: fallbackDesign,
            size: max(8.0, bodySize + sizeDelta),
            weight: weight,
            italic: italic,
            isCJKLocale: isCJKLocale
        )
    }

    public func headingFont(level: Int, weight: NSFont.Weight = .bold, italic: Bool = false) -> NSFont {
        let sizeDelta: CGFloat
        switch level {
        case 1: sizeDelta = 3.0
        case 2: sizeDelta = 1.5
        case 3: sizeDelta = 0.5
        default: sizeDelta = 0
        }
        return displayFont(size: bodySize + sizeDelta, weight: weight, italic: italic)
    }

    /// Display-family font at an absolute size.
    ///
    /// The read-only preview picks heading sizes directly instead of through
    /// `headingFont(level:)`, so it needs the same family without the body-size
    /// delta. Without this the preview drew headings in the body family and
    /// Sheikah Slate switched typeface between editor and preview.
    public func displayFont(size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        return PurahFontResolver.resolvedNSFont(
            preferredFamily: displayFamily ?? preferredFamily,
            cjkFamily: cjkFamily,
            fallbackDesign: fallbackDesign,
            size: max(8.0, size),
            weight: weight,
            italic: italic,
            isCJKLocale: isCJKLocale
        )
    }

    public func monoFont(sizeDelta: CGFloat = 0, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        PurahFontResolver.resolvedNSFont(
            preferredFamily: monoFamily ?? "SF Mono",
            cjkFamily: nil,
            fallbackDesign: .monospaced,
            size: bodySize + sizeDelta,
            weight: weight,
            italic: italic,
            isCJKLocale: false
        )
    }

    public func tableCellFont(isHeader: Bool, bold: Bool = false, italic: Bool = false) -> NSFont {
        // Tables sit 0.5pt tighter than prose (11pt at default 11.5pt body) so cells align
        // visually with code spans and keep dense columns readable.
        bodyFont(sizeDelta: -0.5, weight: bold || isHeader ? .bold : .regular, italic: italic)
    }
}

public typealias FencedCodeBlock = QuickNotesMarkdownHelper.FencedCodeBlock
public typealias TableBlock = QuickNotesMarkdownHelper.TableBlock
public typealias TableColumnAlignment = QuickNotesMarkdownHelper.TableColumnAlignment
public typealias RowInsertPlacement = QuickNotesMarkdownHelper.RowInsertPlacement
public typealias ColumnInsertPlacement = QuickNotesMarkdownHelper.ColumnInsertPlacement
public typealias ParsedMarkdownBlocks = QuickNotesMarkdownHelper.ParsedMarkdownBlocks
public typealias OrderedListDelimiter = QuickNotesMarkdownHelper.OrderedListDelimiter
public typealias OrderedListStyle = QuickNotesMarkdownHelper.OrderedListStyle
public typealias ParsedListKind = QuickNotesMarkdownHelper.ParsedListKind
public typealias ParsedListLine = QuickNotesMarkdownHelper.ParsedListLine

/// Plugin-level helper providing pure Markdown editing and live NSTextStorage syntax styling.
public struct QuickNotesMarkdownHelper: Sendable {
    /// Column text alignment parsed from table separator row.
    public enum TableColumnAlignment: Sendable, Equatable {
        case left
        case center
        case right
    }

    /// Relative placement when inserting a new table row.
    public enum RowInsertPlacement: Sendable, Equatable {
        case above
        case below
    }

    /// Relative placement when inserting a new table column.
    public enum ColumnInsertPlacement: Sendable, Equatable {
        case left
        case right
    }

    /// Represents a detected fenced code block (``` ... ```) in a Markdown document.
    public struct FencedCodeBlock: Sendable, Equatable {
        public let fullRange: NSRange
        public let openingLineRange: NSRange
        public let closingLineRange: NSRange?
        public let language: String
        public let isActive: Bool

        public init(
            fullRange: NSRange,
            openingLineRange: NSRange,
            closingLineRange: NSRange?,
            language: String,
            isActive: Bool
        ) {
            self.fullRange = fullRange
            self.openingLineRange = openingLineRange
            self.closingLineRange = closingLineRange
            self.language = language
            self.isActive = isActive
        }
    }

    /// Represents a detected contiguous Markdown table (| a | b |) block.
    public struct TableBlock: Sendable, Equatable {
        public let fullRange: NSRange
        public let rowRanges: [NSRange]
        public let rowsCells: [[String]]
        public let separatorRowIndices: Set<Int>
        public let columnCount: Int
        public let isActive: Bool
        public let activeRowIndices: Set<Int>
        public let columnAlignments: [TableColumnAlignment]

        public init(
            fullRange: NSRange,
            rowRanges: [NSRange],
            rowsCells: [[String]],
            separatorRowIndices: Set<Int>,
            columnCount: Int,
            isActive: Bool,
            activeRowIndices: Set<Int> = [],
            columnAlignments: [TableColumnAlignment] = []
        ) {
            self.fullRange = fullRange
            self.rowRanges = rowRanges
            self.rowsCells = rowsCells
            self.separatorRowIndices = separatorRowIndices
            self.columnCount = columnCount
            self.isActive = isActive
            self.activeRowIndices = activeRowIndices
            self.columnAlignments = columnAlignments
        }
    }

    /// Represents a standalone Markdown image line (`![alt](path)`).
    public struct MarkdownImageReference: Sendable, Equatable {
        public let altText: String
        public let rawPath: String

        public init(altText: String, rawPath: String) {
            self.altText = altText
            self.rawPath = rawPath
        }
    }

    /// Parses a standalone Markdown image line (`![alt](path)` or `![alt](<path>)` with optional title).
    public static func parseStandaloneImage(from line: String) -> MarkdownImageReference? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")") else { return nil }
        let afterBangBracket = trimmed.index(trimmed.startIndex, offsetBy: 2)
        guard let mid = trimmed.range(of: "](", range: afterBangBracket..<trimmed.endIndex) else {
            return nil
        }

        let alt = String(trimmed[afterBangBracket..<mid.lowerBound])
        guard !alt.contains("\n"), !alt.contains("["), !alt.contains("]") else { return nil }

        let destStart = mid.upperBound
        let destEnd = trimmed.index(before: trimmed.endIndex)
        guard destStart < destEnd else { return nil }

        var rawDest = String(trimmed[destStart..<destEnd]).trimmingCharacters(in: .whitespaces)
        guard !rawDest.isEmpty, !rawDest.contains("\n") else { return nil }

        if rawDest.hasPrefix("<"), let closing = rawDest.firstIndex(of: ">") {
            let inside = String(rawDest[rawDest.index(after: rawDest.startIndex)..<closing])
            rawDest = inside.trimmingCharacters(in: .whitespaces)
        } else if let firstSpace = rawDest.firstIndex(where: { $0.isWhitespace }) {
            // Strip optional Markdown title after whitespace, e.g. `img.png "caption"`.
            let remainder = rawDest[firstSpace...].trimmingCharacters(in: .whitespaces)
            if remainder.hasPrefix("\"") || remainder.hasPrefix("'") {
                rawDest = String(rawDest[..<firstSpace])
            }
        }

        guard !rawDest.isEmpty, !rawDest.contains("("), !rawDest.contains(")") else { return nil }
        return MarkdownImageReference(altText: alt, rawPath: rawDest)
    }

    /// Safely resolves a relative local note image path against `assetsDirectory`,
    /// rejecting absolute paths, URL schemes, `..` traversal, percent-encoded traversal,
    /// and symlinks escaping `assetsDirectory`.
    public static func resolveSafeLocalImageURL(
        rawPath: String,
        assetsDirectory: URL,
        requireExists: Bool = true
    ) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              !trimmed.contains("\\"),
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("://") else {
            return nil
        }

        // Reject URI schemes such as `file:`, `http:`, `data:`, `javascript:`.
        if let firstColon = trimmed.firstIndex(of: ":") {
            let schemePrefix = trimmed[..<firstColon]
            if !schemePrefix.contains("/") && !schemePrefix.isEmpty {
                return nil
            }
        }

        let decoded = trimmed.removingPercentEncoding ?? trimmed
        guard !decoded.contains("\0"),
              !decoded.contains("\\"),
              !decoded.hasPrefix("/"),
              !decoded.hasPrefix("~") else {
            return nil
        }

        let rawComponents = trimmed.split(separator: "/")
        let decodedComponents = decoded.split(separator: "/")
        if rawComponents.contains("..") || decodedComponents.contains("..") {
            return nil
        }

        let canonicalRoot = assetsDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let candidate = canonicalRoot
            .appendingPathComponent(decoded)
            .resolvingSymlinksInPath()
            .standardizedFileURL

        guard candidate.path.hasPrefix(rootPrefix) else { return nil }

        if requireExists {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                return nil
            }
        }
        return candidate
    }

    /// Container for all parsed code, table, and horizontal rule blocks in a Markdown document.
    public struct ParsedMarkdownBlocks: Sendable, Equatable {
        public let codeBlocks: [FencedCodeBlock]
        public let tables: [TableBlock]
        public let horizontalRules: [NSRange]

        public init(
            codeBlocks: [FencedCodeBlock],
            tables: [TableBlock],
            horizontalRules: [NSRange] = []
        ) {
            self.codeBlocks = codeBlocks
            self.tables = tables
            self.horizontalRules = horizontalRules
        }
    }

    private static let boldRegex = try? NSRegularExpression(pattern: #"\*\*(.+?)\*\*"#)
    private static let italicRegex = try? NSRegularExpression(pattern: #"(?<!\*)\*(?!\*)([^*\n]+?)(?<!\*)\*(?!\*)"#)
    private static let strikethroughRegex = try? NSRegularExpression(pattern: #"~~(?!\s)((?:[^~\n]|~(?!~))+?)(?<!\s)~~"#)
    private static let inlineCodeBlockRegex = try? NSRegularExpression(pattern: #"```([^`\n]+?)```"#)
    private static let codeRegex = try? NSRegularExpression(pattern: #"(?<!`)`(?!`)([^`\n]+?)(?<!`)`(?!`)"#)

    /// Generates an attributed string for a rendered Markdown table cell, parsing and styling inline bold, italic, and code.
    @MainActor
    public static func attributedTableCell(
        _ rawCell: String,
        isHeader: Bool,
        alignment: TableColumnAlignment,
        accentColor: NSColor,
        typography: NotesEditorTypography = .default,
        ink: NotesEditorInk = .system
    ) -> NSAttributedString {
        guard !rawCell.isEmpty else {
            return NSAttributedString(string: "")
        }

        let attrString = NSMutableAttributedString(string: rawCell)
        let fullRange = NSRange(location: 0, length: (rawCell as NSString).length)

        let pStyle = NSMutableParagraphStyle()
        switch alignment {
        case .left:
            pStyle.alignment = .left
        case .center:
            pStyle.alignment = .center
        case .right:
            pStyle.alignment = .right
        }
        pStyle.lineBreakMode = .byWordWrapping
        pStyle.lineSpacing = 2.0

        let baseFont = typography.tableCellFont(isHeader: isHeader)
        let baseColor = isHeader ? accentColor : ink.primary
        attrString.setAttributes([
            .font: baseFont,
            .foregroundColor: baseColor,
            .paragraphStyle: pStyle
        ], range: fullRange)

        // 1. Inline Code (`code`)
        if let codeRegex {
            let matches = codeRegex.matches(in: attrString.string, range: NSRange(location: 0, length: (attrString.string as NSString).length))
            for match in matches.reversed() {
                guard match.range.length >= 2 else { continue }
                let openRange = NSRange(location: match.range.location, length: 1)
                let closeRange = NSRange(location: match.range.location + match.range.length - 1, length: 1)
                let contentRange = NSRange(location: match.range.location + 1, length: match.range.length - 2)

                if contentRange.length > 0 {
                    let innerCode = (attrString.string as NSString).substring(with: contentRange)
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: typography.monoFont(sizeDelta: -1, weight: .medium),
                        .foregroundColor: accentColor,
                        .purahInlineCodeSpan: true
                    ]
                    if PurahInlineCodeClassifier.shouldUseCapsule(for: innerCode) {
                        attrs[.backgroundColor] = ink.primary.withAlphaComponent(0.075)
                        attrs[.purahInlineCodeCapsule] = true
                    } else {
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                        attrs[.underlineColor] = accentColor.withAlphaComponent(0.30)
                    }
                    attrString.addAttributes(attrs, range: contentRange)
                }

                attrString.deleteCharacters(in: closeRange)
                attrString.deleteCharacters(in: openRange)
            }
        }

        func isInlineCode(at location: Int) -> Bool {
            guard location >= 0 && location < attrString.length else { return false }
            if (attrString.attribute(.purahInlineCodeSpan, at: location, effectiveRange: nil) as? Bool) == true {
                return true
            }
            return attrString.attribute(.backgroundColor, at: location, effectiveRange: nil) != nil
        }

        // 2. Bold (**bold**)
        if let boldRegex {
            let matches = boldRegex.matches(in: attrString.string, range: NSRange(location: 0, length: (attrString.string as NSString).length))
            for match in matches.reversed() {
                guard match.range.length >= 4 else { continue }
                if isInlineCode(at: match.range.location) {
                    continue
                }

                let openRange = NSRange(location: match.range.location, length: 2)
                let closeRange = NSRange(location: match.range.location + match.range.length - 2, length: 2)
                let contentRange = NSRange(location: match.range.location + 2, length: match.range.length - 4)

                if contentRange.length > 0 {
                    attrString.enumerateAttribute(.font, in: contentRange, options: []) { value, subRange, _ in
                        if isInlineCode(at: subRange.location) {
                            return
                        }
                        let existingFont = value as? NSFont ?? baseFont
                        let hasItalic = existingFont.fontDescriptor.symbolicTraits.contains(.italic)
                        let traits: NSFontDescriptor.SymbolicTraits = hasItalic ? [.bold, .italic] : [.bold]
                        let desc = existingFont.fontDescriptor.withSymbolicTraits(traits)
                        let newFont = NSFont(descriptor: desc, size: existingFont.pointSize) ?? NSFontManager.shared.convert(existingFont, toHaveTrait: .boldFontMask)
                        attrString.addAttribute(.font, value: newFont, range: subRange)
                    }
                }

                attrString.deleteCharacters(in: closeRange)
                attrString.deleteCharacters(in: openRange)
            }
        }

        // 3. Italic (*italic*)
        if let italicRegex {
            let italicNeedsSyntheticSlant = !typography
                .tableCellFont(isHeader: isHeader, italic: true)
                .fontDescriptor.symbolicTraits.contains(.italic)
            let matches = italicRegex.matches(in: attrString.string, range: NSRange(location: 0, length: (attrString.string as NSString).length))
            for match in matches.reversed() {
                guard match.range.length >= 2 else { continue }
                if isInlineCode(at: match.range.location) {
                    continue
                }

                let openRange = NSRange(location: match.range.location, length: 1)
                let closeRange = NSRange(location: match.range.location + match.range.length - 1, length: 1)
                let contentRange = NSRange(location: match.range.location + 1, length: match.range.length - 2)

                if contentRange.length > 0 {
                    attrString.enumerateAttribute(.font, in: contentRange, options: []) { value, subRange, _ in
                        if isInlineCode(at: subRange.location) {
                            return
                        }
                        let existingFont = value as? NSFont ?? baseFont
                        let hasBold = existingFont.fontDescriptor.symbolicTraits.contains(.bold) || isHeader
                        let traits: NSFontDescriptor.SymbolicTraits = hasBold ? [.bold, .italic] : [.italic]
                        let desc = existingFont.fontDescriptor.withSymbolicTraits(traits)
                        let newFont = NSFont(descriptor: desc, size: existingFont.pointSize) ?? NSFontManager.shared.convert(existingFont, toHaveTrait: .italicFontMask)
                        attrString.addAttribute(.font, value: newFont, range: subRange)
                        if italicNeedsSyntheticSlant {
                            attrString.addAttribute(.obliqueness, value: 0.16, range: subRange)
                        }
                    }
                }

                attrString.deleteCharacters(in: closeRange)
                attrString.deleteCharacters(in: openRange)
            }
        }

        // 4. Strikethrough (~~text~~)
        if let strikethroughRegex {
            let matches = strikethroughRegex.matches(in: attrString.string, range: NSRange(location: 0, length: (attrString.string as NSString).length))
            for match in matches.reversed() {
                guard match.range.length >= 4 else { continue }
                if isInlineCode(at: match.range.location) {
                    continue
                }

                let openRange = NSRange(location: match.range.location, length: 2)
                let closeRange = NSRange(location: match.range.location + match.range.length - 2, length: 2)
                let contentRange = NSRange(location: match.range.location + 2, length: match.range.length - 4)

                if contentRange.length > 0 {
                    attrString.enumerateAttribute(.font, in: contentRange, options: []) { _, subRange, _ in
                        if isInlineCode(at: subRange.location) {
                            return
                        }
                        attrString.addAttributes([
                            .foregroundColor: ink.secondary,
                            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                            .strikethroughColor: ink.secondary
                        ], range: subRange)
                    }
                }

                attrString.deleteCharacters(in: closeRange)
                attrString.deleteCharacters(in: openRange)
            }
        }

        return attrString
    }

    // Code syntax highlighting regexes
    private static let codeNumberRegex = try? NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?\b"#)
    private static let codeFuncCallRegex = try? NSRegularExpression(pattern: #"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#)
    private static let codeBuiltInModuleRegex = try? NSRegularExpression(pattern: #"\b(?:math|string|table|io|os|coroutine|print|ipairs|pairs|tonumber|tostring|Console|JSON|Math|Object|Array)\b"#)
    private static let codeKeywordRegex = try? NSRegularExpression(pattern: #"\b(?:local|function|for|in|do|end|if|then|else|elseif|while|repeat|until|return|break|and|or|not|nil|true|false|let|var|func|struct|class|enum|protocol|extension|import|public|private|internal|fileprivate|open|static|guard|switch|case|default|where|async|await|try|catch|throw|throws|def|from|as|with|pass|lambda|yield|const|export|interface|type|void|int|float|double|bool|char|self|super|null|undefined)\b"#)
    private static let codeStringRegex = try? NSRegularExpression(pattern: #""[^"\n]*"|'[^'\n]*'"#)
    private static let codeCommentRegex = try? NSRegularExpression(pattern: #"(?:--|//)[^\n]*|(?<!\S)#[^\n]*"#)

    /// The syntax hues for one appearance.
    ///
    /// Comments are not a fixed hue: they are `ink.secondary` nudged a quarter
    /// of the way toward `ink.primary`. A theme's secondary ink is tuned for a
    /// drawer background, and on a tinted code well (Sheikah Slate light) the
    /// unmodified value lands at 3.65:1 — legible enough to look intentional,
    /// too faint to actually read.
    public static func codeSyntaxPalette(isDark: Bool, ink: NotesEditorInk) -> CodeSyntaxPalette {
        CodeSyntaxPalette(
            number: isDark
                ? NSColor(red: 0.82, green: 0.60, blue: 0.40, alpha: 1.0)
                : NSColor(red: 0.40, green: 0.20, blue: 0.02, alpha: 1.0),
            function: isDark
                ? NSColor(red: 0.38, green: 0.69, blue: 0.94, alpha: 1.0)
                : NSColor(red: 0.05, green: 0.26, blue: 0.52, alpha: 1.0),
            keyword: isDark
                ? NSColor(red: 1.0, green: 0.47, blue: 0.78, alpha: 1.0)
                : NSColor(red: 0.50, green: 0.04, blue: 0.30, alpha: 1.0),
            string: isDark
                ? NSColor(red: 0.60, green: 0.76, blue: 0.47, alpha: 1.0)
                : NSColor(red: 0.08, green: 0.30, blue: 0.05, alpha: 1.0),
            comment: blended(ink.secondary, toward: ink.primary, amount: 0.25)
        )
    }

    private static func blended(_ color: NSColor, toward target: NSColor, amount: CGFloat) -> NSColor {
        guard let source = color.usingColorSpace(.sRGB),
              let destination = target.usingColorSpace(.sRGB) else {
            return color
        }
        let t = min(max(amount, 0), 1)
        return NSColor(
            srgbRed: source.redComponent + (destination.redComponent - source.redComponent) * t,
            green: source.greenComponent + (destination.greenComponent - source.greenComponent) * t,
            blue: source.blueComponent + (destination.blueComponent - source.blueComponent) * t,
            alpha: 1
        )
    }

    /// Highlights code syntax inside fenced code blocks with custom palettes for numbers, functions, keywords, strings, and comments.
    @MainActor
    public static func highlightCodeSyntax(
        in textStorage: NSTextStorage,
        range: NSRange,
        fullString: NSString,
        typography: NotesEditorTypography = .default,
        ink: NotesEditorInk = .system,
        isDark: Bool = true
    ) {
        guard range.length > 0 else { return }

        let baseFont = typography.monoFont(sizeDelta: -0.5)
        let keywordFont = typography.monoFont(sizeDelta: -0.5, weight: .semibold)
        let commentFont = typography.monoFont(sizeDelta: -0.5, italic: true)

        let palette = codeSyntaxPalette(isDark: isDark, ink: ink)
        let numberColor = palette.number
        let functionColor = palette.function
        let keywordColor = palette.keyword
        let stringColor = palette.string
        let commentColor = palette.comment

        let searchString = fullString as String

        // 1. Numbers (\b\d+(?:\.\d+)?\b)
        if let codeNumberRegex {
            let matches = codeNumberRegex.matches(in: searchString, range: range)
            for match in matches {
                textStorage.addAttribute(.foregroundColor, value: numberColor, range: match.range)
            }
        }

        // 2. Function Calls & Built-in Modules
        if let codeFuncCallRegex {
            let matches = codeFuncCallRegex.matches(in: searchString, range: range)
            for match in matches {
                textStorage.addAttribute(.foregroundColor, value: functionColor, range: match.range)
            }
        }
        if let codeBuiltInModuleRegex {
            let matches = codeBuiltInModuleRegex.matches(in: searchString, range: range)
            for match in matches {
                textStorage.addAttribute(.foregroundColor, value: functionColor, range: match.range)
            }
        }

        // 3. Keywords
        if let codeKeywordRegex {
            let matches = codeKeywordRegex.matches(in: searchString, range: range)
            for match in matches {
                textStorage.addAttributes([
                    .foregroundColor: keywordColor,
                    .font: keywordFont
                ], range: match.range)
            }
        }

        // 4. Strings
        if let codeStringRegex {
            let matches = codeStringRegex.matches(in: searchString, range: range)
            for match in matches {
                textStorage.addAttributes([
                    .foregroundColor: stringColor,
                    .font: baseFont
                ], range: match.range)
            }
        }

        // 5. Single-line Comments
        if let codeCommentRegex {
            let commentNeedsSyntheticSlant = !commentFont.fontDescriptor.symbolicTraits.contains(.italic)
            let matches = codeCommentRegex.matches(in: searchString, range: range)
            for match in matches {
                var attributes: [NSAttributedString.Key: Any] = [
                    .foregroundColor: commentColor,
                    .font: commentFont
                ]
                if commentNeedsSyntheticSlant {
                    attributes[.obliqueness] = 0.16
                }
                textStorage.addAttributes(attributes, range: match.range)
            }
        }
    }

    /// Returns the same syntax highlighting the live editor draws, as an
    /// attributed string the read-only preview can render without duplicating
    /// the regex rules.
    @MainActor
    public static func highlightedCode(
        _ code: String,
        typography: NotesEditorTypography,
        ink: NotesEditorInk,
        isDark: Bool = true
    ) -> NSAttributedString {
        let nsCode = code as NSString
        let fullRange = NSRange(location: 0, length: nsCode.length)
        let storage = NSTextStorage(string: code)
        storage.setAttributes([
            .font: typography.monoFont(sizeDelta: -0.5),
            .foregroundColor: ink.primary
        ], range: fullRange)
        highlightCodeSyntax(
            in: storage,
            range: fullRange,
            fullString: nsCode,
            typography: typography,
            ink: ink,
            isDark: isDark
        )
        return NSAttributedString(attributedString: storage)
    }

    /// Parses structural fenced code blocks, contiguous table blocks, and horizontal rules across the Markdown document.
    public static func parseBlocks(in string: String, selectedRange: NSRange?) -> ParsedMarkdownBlocks {
        let nsString = string as NSString
        let totalLength = nsString.length
        guard totalLength > 0 else {
            return ParsedMarkdownBlocks(codeBlocks: [], tables: [], horizontalRules: [])
        }

        struct ParsedLineInfo {
            let lineIndex: Int
            let lineString: String
            let fullRange: NSRange
            let trimmedRange: NSRange
            let trimmedText: String
            let leadingSpaces: Int
        }

        var lines: [ParsedLineInfo] = []
        var offset = 0
        while offset < totalLength {
            let lineRange = nsString.lineRange(for: NSRange(location: offset, length: 0))

            var trimmedLength = lineRange.length
            while trimmedLength > 0 {
                let char = nsString.character(at: lineRange.location + trimmedLength - 1)
                if char == 0x0A || char == 0x0D {
                    trimmedLength -= 1
                } else {
                    break
                }
            }
            let trimmedRange = NSRange(location: lineRange.location, length: trimmedLength)
            let textWithoutNewline = nsString.substring(with: trimmedRange)
            let trimmedLeading = textWithoutNewline.drop(while: { $0.isWhitespace })
            let leadingSpaces = textWithoutNewline.utf16.count - trimmedLeading.utf16.count
            let trimmedText = textWithoutNewline.trimmingCharacters(in: .whitespaces)

            lines.append(ParsedLineInfo(
                lineIndex: lines.count,
                lineString: textWithoutNewline,
                fullRange: lineRange,
                trimmedRange: trimmedRange,
                trimmedText: trimmedText,
                leadingSpaces: leadingSpaces
            ))

            offset = lineRange.location + lineRange.length
        }

        func isFenceLine(_ trimmed: String) -> Bool {
            trimmed.hasPrefix("```") && !trimmed.dropFirst(3).contains("```")
        }

        func isTableLine(_ trimmed: String) -> Bool {
            trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 3
        }

        func isTableSeparatorLine(_ trimmed: String) -> Bool {
            guard isTableLine(trimmed) else { return false }
            let inner = trimmed.dropFirst().dropLast()
            return inner.contains("-") && inner.allSatisfy { $0 == "-" || $0 == ":" || $0 == "|" || $0.isWhitespace }
        }

        // 1. Identify fenced code blocks
        var codeBlocks: [FencedCodeBlock] = []
        var currentFenceStart: (lineIndex: Int, openingLineRange: NSRange, fullStart: Int, language: String)? = nil
        var lineIndicesInCodeBlocks = Set<Int>()

        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmedText
            if isFenceLine(trimmed) {
                if let start = currentFenceStart {
                    // Closing fence line
                    let closingLineRange = line.trimmedRange
                    let fullEnd = line.trimmedRange.location + line.trimmedRange.length
                    let fullRange = NSRange(location: start.fullStart, length: fullEnd - start.fullStart)

                    for lIdx in start.lineIndex...idx {
                        lineIndicesInCodeBlocks.insert(lIdx)
                    }

                    let isActive: Bool
                    if let sel = selectedRange, sel.location != NSNotFound {
                        if sel.length == 0 {
                            isActive = sel.location >= fullRange.location && sel.location <= (fullRange.location + fullRange.length)
                        } else {
                            isActive = NSIntersectionRange(fullRange, sel).length > 0
                        }
                    } else {
                        isActive = false
                    }

                    codeBlocks.append(FencedCodeBlock(
                        fullRange: fullRange,
                        openingLineRange: start.openingLineRange,
                        closingLineRange: closingLineRange,
                        language: start.language,
                        isActive: isActive
                    ))
                    currentFenceStart = nil
                } else {
                    // Opening fence line
                    let lang = String(trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces))
                    currentFenceStart = (lineIndex: idx, openingLineRange: line.trimmedRange, fullStart: line.trimmedRange.location, language: lang)
                }
            } else if currentFenceStart != nil {
                lineIndicesInCodeBlocks.insert(idx)
            }
        }

        if let start = currentFenceStart {
            // Unclosed code block
            let fullRange = NSRange(location: start.fullStart, length: totalLength - start.fullStart)
            for lIdx in start.lineIndex..<lines.count {
                lineIndicesInCodeBlocks.insert(lIdx)
            }
            let isActive: Bool
            if let sel = selectedRange, sel.location != NSNotFound {
                if sel.length == 0 {
                    isActive = sel.location >= fullRange.location && sel.location <= (fullRange.location + fullRange.length)
                } else {
                    isActive = NSIntersectionRange(fullRange, sel).length > 0
                }
            } else {
                isActive = false
            }

            codeBlocks.append(FencedCodeBlock(
                fullRange: fullRange,
                openingLineRange: start.openingLineRange,
                closingLineRange: nil,
                language: start.language,
                isActive: isActive
            ))
        }

        // 2. Identify contiguous table blocks
        var tables: [TableBlock] = []
        var currentTableLines: [ParsedLineInfo] = []
        var tableLineIndices = Set<Int>()

        func flushCurrentTable() {
            guard !currentTableLines.isEmpty else { return }
            defer { currentTableLines.removeAll() }

            for line in currentTableLines {
                tableLineIndices.insert(line.lineIndex)
            }

            let firstLine = currentTableLines[0]
            let lastLine = currentTableLines[currentTableLines.count - 1]
            let fullRangeStart = firstLine.trimmedRange.location
            let fullRangeEnd = lastLine.trimmedRange.location + lastLine.trimmedRange.length
            let fullRange = NSRange(location: fullRangeStart, length: fullRangeEnd - fullRangeStart)

            var rowRanges: [NSRange] = []
            var rowsCells: [[String]] = []
            var separatorRowIndices = Set<Int>()
            var maxCols = 0

            for (rIdx, line) in currentTableLines.enumerated() {
                rowRanges.append(line.trimmedRange)
                let trimmed = line.trimmedText
                let inner = trimmed.dropFirst().dropLast()
                let cells = splitTableRowCells(inner)
                rowsCells.append(cells)

                if isTableSeparatorLine(trimmed) {
                    separatorRowIndices.insert(rIdx)
                } else {
                    maxCols = max(maxCols, cells.count)
                }
            }

            if maxCols == 0 {
                maxCols = rowsCells.map(\.count).max() ?? 1
            }

            let isActive: Bool
            if let sel = selectedRange, sel.location != NSNotFound {
                if sel.length == 0 {
                    isActive = sel.location >= fullRange.location && sel.location <= (fullRange.location + fullRange.length)
                } else {
                    isActive = NSIntersectionRange(fullRange, sel).length > 0
                }
            } else {
                isActive = false
            }

            var activeRowIndices = Set<Int>()
            if let sel = selectedRange, sel.location != NSNotFound {
                for (rIdx, rowRange) in rowRanges.enumerated() {
                    if sel.length == 0 {
                        if sel.location >= rowRange.location && sel.location <= (rowRange.location + rowRange.length) {
                            activeRowIndices.insert(rIdx)
                        }
                    } else {
                        if NSIntersectionRange(rowRange, sel).length > 0 {
                            activeRowIndices.insert(rIdx)
                        }
                    }
                }
            }

            var columnAlignments: [TableColumnAlignment] = []
            if let firstSepIdx = separatorRowIndices.sorted().first, firstSepIdx < rowsCells.count {
                let sepCells = rowsCells[firstSepIdx]
                for cell in sepCells {
                    let trimmed = cell.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix(":") && trimmed.hasSuffix(":") && trimmed.count >= 2 {
                        columnAlignments.append(.center)
                    } else if trimmed.hasSuffix(":") {
                        columnAlignments.append(.right)
                    } else {
                        columnAlignments.append(.left)
                    }
                }
            }
            while columnAlignments.count < max(1, maxCols) {
                columnAlignments.append(.left)
            }

            tables.append(TableBlock(
                fullRange: fullRange,
                rowRanges: rowRanges,
                rowsCells: rowsCells,
                separatorRowIndices: separatorRowIndices,
                columnCount: max(1, maxCols),
                isActive: isActive,
                activeRowIndices: activeRowIndices,
                columnAlignments: columnAlignments
            ))
        }

        for (idx, line) in lines.enumerated() {
            if lineIndicesInCodeBlocks.contains(idx) {
                flushCurrentTable()
                continue
            }

            if isTableLine(line.trimmedText) {
                currentTableLines.append(line)
            } else {
                flushCurrentTable()
            }
        }
        flushCurrentTable()

        // 3. Identify standalone horizontal rule lines (---, ***, ___)
        func isHorizontalRuleLine(_ trimmed: String) -> Bool {
            guard trimmed.count >= 3 else { return false }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" { return true }
            let firstChar = trimmed.first!
            guard firstChar == "-" || firstChar == "*" || firstChar == "_" else { return false }
            return trimmed.allSatisfy { $0 == firstChar }
        }

        var horizontalRules: [NSRange] = []
        for (idx, line) in lines.enumerated() {
            if lineIndicesInCodeBlocks.contains(idx) || tableLineIndices.contains(idx) {
                continue
            }
            if isHorizontalRuleLine(line.trimmedText) {
                horizontalRules.append(line.trimmedRange)
            }
        }

        return ParsedMarkdownBlocks(codeBlocks: codeBlocks, tables: tables, horizontalRules: horizontalRules)
    }

    /// Computes content-proportional default column width ratios (summing to 1.0) for a Markdown table.
    public static func defaultColumnRatios(for table: TableBlock) -> [CGFloat] {
        let colCount = max(1, table.columnCount)
        guard colCount > 1 else { return [1.0] }

        var weights: [CGFloat] = Array(repeating: 4.0, count: colCount)
        for (rIdx, row) in table.rowsCells.enumerated() where !table.separatorRowIndices.contains(rIdx) {
            for cIdx in 0..<min(colCount, row.count) {
                let len = CGFloat(row[cIdx].trimmingCharacters(in: .whitespaces).count)
                if len > weights[cIdx] {
                    weights[cIdx] = len
                }
            }
        }
        weights = weights.map { min(max($0, 4.0), 40.0) }
        let totalWeight = max(weights.reduce(0, +), 1.0)
        var ratios = weights.map { $0 / totalWeight }

        let minFloor = min(0.12, 1.0 / CGFloat(colCount))
        var deficit: CGFloat = 0
        var aboveIndices: [Int] = []
        for i in 0..<colCount {
            if ratios[i] < minFloor {
                deficit += (minFloor - ratios[i])
                ratios[i] = minFloor
            } else if ratios[i] > minFloor {
                aboveIndices.append(i)
            }
        }
        if deficit > 0, !aboveIndices.isEmpty {
            let expandableTotal = aboveIndices.reduce(CGFloat(0)) { $0 + (ratios[$1] - minFloor) }
            if expandableTotal > 0 {
                for idx in aboveIndices {
                    let share = (ratios[idx] - minFloor) / expandableTotal
                    ratios[idx] -= deficit * share
                }
            }
        }
        let sum = ratios.reduce(0, +)
        if sum > 0 {
            ratios = ratios.map { $0 / sum }
        }
        return ratios
    }

    /// Resolves horizontal column X origins and pixel widths across `tableRect` from column ratios.
    public static func resolveColumnGeometry(
        ratios: [CGFloat],
        tableRect: NSRect,
        columnCount: Int
    ) -> (xOrigins: [CGFloat], widths: [CGFloat]) {
        let colCount = max(1, columnCount)
        let effectiveRatios: [CGFloat]
        let sum = ratios.reduce(0, +)
        if ratios.count == colCount && sum > 0 {
            effectiveRatios = ratios.map { $0 / sum }
        } else {
            effectiveRatios = Array(repeating: 1.0 / CGFloat(colCount), count: colCount)
        }

        var xOrigins: [CGFloat] = []
        var widths: [CGFloat] = []
        var currentX = tableRect.minX
        for i in 0..<colCount {
            xOrigins.append(currentX)
            let w: CGFloat
            if i == colCount - 1 {
                w = max(0, tableRect.maxX - currentX)
            } else {
                w = max(0, tableRect.width * effectiveRatios[i])
            }
            widths.append(w)
            currentX += w
        }
        return (xOrigins, widths)
    }

    /// Resizes two adjacent columns (`dividerIndex - 1` and `dividerIndex`) by `deltaRatio` while preserving their combined ratio and enforcing `minColumnRatio`.
    public static func resizeTableColumns(
        ratios: [CGFloat],
        dividerIndex: Int,
        deltaRatio: CGFloat,
        minColumnRatio: CGFloat = 0.08
    ) -> [CGFloat] {
        guard dividerIndex >= 1 && dividerIndex < ratios.count else {
            return ratios
        }
        var updated = ratios
        let leftIdx = dividerIndex - 1
        let rightIdx = dividerIndex
        let pairSum = updated[leftIdx] + updated[rightIdx]
        let effectiveMin = min(minColumnRatio, pairSum / 2.0)
        let newLeft = min(max(updated[leftIdx] + deltaRatio, effectiveMin), max(pairSum - effectiveMin, effectiveMin))
        let newRight = max(pairSum - newLeft, effectiveMin)
        updated[leftIdx] = newLeft
        updated[rightIdx] = newRight
        return updated
    }

    // MARK: - Natural Table Column Sizing, Scrollable Geometry & GFM Mutations

    /// Splits a Markdown table row's inner content (between outer `|` delimiters) on unescaped `|`
    /// and unescapes `\|` into literal `|` for display and in-cell editing.
    private static func splitTableRowCells(_ inner: Substring) -> [String] {
        var cells: [String] = []
        var current = ""
        var idx = inner.startIndex
        while idx < inner.endIndex {
            let ch = inner[idx]
            if ch == "\\" {
                let next = inner.index(after: idx)
                if next < inner.endIndex, inner[next] == "|" {
                    current.append("|")
                    idx = inner.index(after: next)
                    continue
                }
            }
            if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                idx = inner.index(after: idx)
                continue
            }
            current.append(ch)
            idx = inner.index(after: idx)
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// Escapes unescaped `|` characters inside a cell value as `\|` and collapses newlines to spaces.
    private static func escapeTableCell(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces)
        var result = ""
        var prevWasBackslash = false
        for ch in singleLine {
            if ch == "|" && !prevWasBackslash {
                result.append("\\|")
            } else {
                result.append(ch)
            }
            prevWasBackslash = (ch == "\\") && !prevWasBackslash
        }
        return result
    }

    /// Computes natural pixel widths for every column of a Markdown table by measuring the rendered
    /// attributed cell content across header and data rows plus `18pt` horizontal padding, clamped
    /// to `minColumnWidth ... maxColumnWidth`.
    @MainActor
    public static func naturalColumnWidths(
        for table: TableBlock,
        typography: NotesEditorTypography = .system,
        minColumnWidth: CGFloat = 60,
        maxColumnWidth: CGFloat = 220
    ) -> [CGFloat] {
        let colCount = max(1, table.columnCount)
        let floorWidth = max(24, minColumnWidth)
        let ceilingWidth = max(floorWidth, maxColumnWidth)
        var widths = Array(repeating: floorWidth, count: colCount)
        let firstSep = table.separatorRowIndices.min()

        for (rIdx, row) in table.rowsCells.enumerated() where !table.separatorRowIndices.contains(rIdx) {
            let isHeader = (firstSep != nil && rIdx < firstSep!) || (firstSep == nil && rIdx == 0 && table.rowRanges.count > 1)
            for cIdx in 0..<min(colCount, row.count) {
                let cellText = row[cIdx]
                guard !cellText.isEmpty else { continue }
                let alignment = cIdx < table.columnAlignments.count ? table.columnAlignments[cIdx] : .left
                let attr = attributedTableCell(
                    cellText,
                    isHeader: isHeader,
                    alignment: alignment,
                    accentColor: .controlAccentColor,
                    typography: typography,
                    ink: .system
                )
                let measured = ceil(attr.size().width) + 18.0
                if measured > widths[cIdx] {
                    widths[cIdx] = min(measured, ceilingWidth)
                }
            }
        }
        return widths
    }

    /// Resolves column origins, widths, and clamped horizontal scroll metrics for a Markdown table.
    ///
    /// - Case 1 (`rawTotal <= viewportWidth`): Stretches columns proportionally to fill `viewportWidth`
    ///   with zero horizontal scroll.
    /// - Case 2 (`rawTotal > viewportWidth && allowWrapToFit`): Wrap-first solver. Uses per-column
    ///   comfortable floors `min(natural[i], comfortableMinColumnWidth)`. When `sum(floors) <= viewportWidth`,
    ///   fits inside `viewportWidth` with zero horizontal scroll by distributing extra space proportionally
    ///   to each column's excess demand. Otherwise activates bounded horizontal scroll.
    /// - Case 3 (`rawTotal > viewportWidth && !allowWrapToFit`): Preserves exact `naturalWidths` and
    ///   scrolls horizontally.
    public static func resolveScrollableTableGeometry(
        naturalWidths: [CGFloat],
        viewportRect: NSRect,
        scrollOffset: CGFloat,
        allowWrapToFit: Bool = true,
        comfortableMinColumnWidth: CGFloat = 96
    ) -> (colXOrigins: [CGFloat], colWidths: [CGFloat], totalContentWidth: CGFloat, maxScrollOffset: CGFloat, clampedScrollOffset: CGFloat) {
        let viewportWidth = max(0, viewportRect.width)
        guard !naturalWidths.isEmpty else {
            return ([viewportRect.minX], [viewportWidth], viewportWidth, 0, 0)
        }
        let sanitized = naturalWidths.map { max(1, $0) }
        let rawTotal = sanitized.reduce(0, +)

        if rawTotal <= viewportWidth {
            let scale = rawTotal > 0 ? (viewportWidth / rawTotal) : 1.0
            var colXOrigins: [CGFloat] = []
            var colWidths: [CGFloat] = []
            var currentX = viewportRect.minX
            for i in 0..<sanitized.count {
                colXOrigins.append(currentX)
                let w: CGFloat
                if i == sanitized.count - 1 {
                    w = max(0, viewportRect.maxX - currentX)
                } else {
                    w = sanitized[i] * scale
                }
                colWidths.append(w)
                currentX += w
            }
            return (colXOrigins, colWidths, viewportWidth, 0, 0)
        }

        if allowWrapToFit {
            let minColFloor = max(1, comfortableMinColumnWidth)
            let floors = sanitized.map { min($0, minColFloor) }
            let floorSum = floors.reduce(0, +)

            if floorSum <= viewportWidth {
                let extra = max(0, viewportWidth - floorSum)
                let excesses = zip(sanitized, floors).map { max(0, $0 - $1) }
                let totalExcess = excesses.reduce(0, +)

                var colXOrigins: [CGFloat] = []
                var colWidths: [CGFloat] = []
                var currentX = viewportRect.minX
                for i in 0..<sanitized.count {
                    colXOrigins.append(currentX)
                    let w: CGFloat
                    if i == sanitized.count - 1 {
                        w = max(0, viewportRect.maxX - currentX)
                    } else if totalExcess > 0 {
                        w = floors[i] + extra * (excesses[i] / totalExcess)
                    } else {
                        w = floors[i] + extra / CGFloat(sanitized.count)
                    }
                    colWidths.append(w)
                    currentX += w
                }
                return (colXOrigins, colWidths, viewportWidth, 0, 0)
            }
        }

        let maxScrollOffset = max(0, rawTotal - viewportWidth)
        let clampedScrollOffset = min(max(scrollOffset, 0), maxScrollOffset)
        var colXOrigins: [CGFloat] = []
        var currentX = viewportRect.minX - clampedScrollOffset
        for w in sanitized {
            colXOrigins.append(currentX)
            currentX += w
        }
        return (colXOrigins, sanitized, rawTotal, maxScrollOffset, clampedScrollOffset)
    }

    /// Measures the dynamic wrapped row height across all non-empty cells in a table row given `colWidths`.
    @MainActor
    public static func wrappedRowHeight(
        for cells: [String],
        isHeader: Bool,
        alignments: [TableColumnAlignment],
        colWidths: [CGFloat],
        accentColor: NSColor,
        typography: NotesEditorTypography = .default,
        ink: NotesEditorInk = .system,
        minimumRowHeight: CGFloat = 24.0,
        horizontalCellPadding: CGFloat = 6.0,
        verticalCellPadding: CGFloat = 5.0
    ) -> CGFloat {
        var maxTextHeight: CGFloat = 0
        let count = min(cells.count, colWidths.count)
        for cIdx in 0..<count {
            let cellText = cells[cIdx]
            guard !cellText.isEmpty else { continue }
            let alignment = cIdx < alignments.count ? alignments[cIdx] : .left
            let attr = attributedTableCell(
                cellText,
                isHeader: isHeader,
                alignment: alignment,
                accentColor: accentColor,
                typography: typography,
                ink: ink
            )
            let colW = colWidths[cIdx]
            let availableWidth = max(16.0, colW - horizontalCellPadding * 2)
            let measured = attr.boundingRect(
                with: NSSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            if measured.height > maxTextHeight {
                maxTextHeight = measured.height
            }
        }
        return max(minimumRowHeight, ceil(maxTextHeight) + verticalCellPadding * 2)
    }

    /// Shared column-width resolver used by both `styleAttributedString` and `PurahNotesNSTextView`
    /// so row-height layout calculation and grid drawing never drift.
    @MainActor
    public static func resolvedTableColumnWidths(
        for table: TableBlock,
        tableIndex: Int,
        viewportWidth: CGFloat?,
        typography: NotesEditorTypography = .default,
        customTableColumnWidths: [Int: [CGFloat]] = [:],
        customTableColumnRatios: [Int: [CGFloat]] = [:]
    ) -> [CGFloat] {
        let colCount = max(1, table.columnCount)
        let baseWidths: [CGFloat]
        let allowWrapToFit: Bool

        if let customWidths = customTableColumnWidths[tableIndex], customWidths.count == colCount {
            baseWidths = customWidths
            allowWrapToFit = false
        } else if let customRatios = customTableColumnRatios[tableIndex],
                  customRatios.count == colCount,
                  let viewportWidth, viewportWidth > 0 {
            let sum = max(customRatios.reduce(0, +), 0.001)
            baseWidths = customRatios.map { max(52.0, (viewportWidth * $0) / sum) }
            allowWrapToFit = false
        } else {
            baseWidths = naturalColumnWidths(for: table, typography: typography)
            allowWrapToFit = true
        }

        if let viewportWidth, viewportWidth > 0 {
            return resolveScrollableTableGeometry(
                naturalWidths: baseWidths,
                viewportRect: NSRect(x: 0, y: 0, width: viewportWidth, height: 100),
                scrollOffset: 0,
                allowWrapToFit: allowWrapToFit
            ).colWidths
        }
        return baseWidths
    }

    private enum NormalizedTableRowRef {
        case header
        case data(Int)
    }

    private struct NormalizedTable {
        var headers: [String]
        var alignments: [TableColumnAlignment]
        var dataRows: [[String]]
        var rawRowMap: [Int: NormalizedTableRowRef]
    }

    private static func normalizedCells(_ cells: [String], columnCount: Int) -> [String] {
        if cells.count == columnCount {
            return cells
        } else if cells.count < columnCount {
            return cells + Array(repeating: "", count: columnCount - cells.count)
        } else {
            return Array(cells.prefix(columnCount))
        }
    }

    private static func normalizeTable(_ table: TableBlock) -> NormalizedTable {
        let colCount = max(1, table.columnCount)
        var alignments = Array(table.columnAlignments.prefix(colCount))
        while alignments.count < colCount {
            alignments.append(.left)
        }

        let firstSep = table.separatorRowIndices.min()
        let headerRawIndex: Int?
        if let firstSep, firstSep > 0 {
            headerRawIndex = 0
        } else if firstSep == nil, !table.rowsCells.isEmpty {
            headerRawIndex = 0
        } else {
            headerRawIndex = nil
        }

        var rawRowMap: [Int: NormalizedTableRowRef] = [:]
        let headers: [String]
        if let hIdx = headerRawIndex, hIdx < table.rowsCells.count {
            headers = normalizedCells(table.rowsCells[hIdx], columnCount: colCount)
            rawRowMap[hIdx] = .header
        } else {
            headers = Array(repeating: "", count: colCount)
        }

        var dataRows: [[String]] = []
        for (rIdx, row) in table.rowsCells.enumerated() {
            if table.separatorRowIndices.contains(rIdx) || rIdx == headerRawIndex {
                continue
            }
            rawRowMap[rIdx] = .data(dataRows.count)
            dataRows.append(normalizedCells(row, columnCount: colCount))
        }

        return NormalizedTable(
            headers: headers,
            alignments: alignments,
            dataRows: dataRows,
            rawRowMap: rawRowMap
        )
    }

    /// Serializes normalized table components into neatly padded, pure GFM Markdown.
    public static func serializeTable(
        headers: [String],
        alignments: [TableColumnAlignment],
        dataRows: [[String]],
        preserveTrailingNewline: Bool = false
    ) -> String {
        let colCount = max(
            1,
            headers.count,
            alignments.count,
            dataRows.map(\.count).max() ?? 0
        )

        var resolvedAlignments = Array(alignments.prefix(colCount))
        while resolvedAlignments.count < colCount {
            resolvedAlignments.append(.left)
        }

        let escapedHeaders = normalizedCells(headers, columnCount: colCount).map(escapeTableCell)
        let escapedRows = dataRows.map { normalizedCells($0, columnCount: colCount).map(escapeTableCell) }

        let sepTokens: [String] = resolvedAlignments.map { alignment in
            switch alignment {
            case .left: return ":---"
            case .center: return ":---:"
            case .right: return "---:"
            }
        }

        var colWidths: [Int] = Array(repeating: 3, count: colCount)
        for c in 0..<colCount {
            colWidths[c] = max(colWidths[c], escapedHeaders[c].count, sepTokens[c].count)
            for row in escapedRows {
                colWidths[c] = max(colWidths[c], row[c].count)
            }
        }

        func formatRow(_ cells: [String]) -> String {
            let formatted = (0..<colCount).map { c -> String in
                let cell = cells[c]
                let padCount = max(0, colWidths[c] - cell.count)
                return cell + String(repeating: " ", count: padCount)
            }
            return "| " + formatted.joined(separator: " | ") + " |"
        }

        var lines: [String] = [
            formatRow(escapedHeaders),
            formatRow(sepTokens)
        ]
        for row in escapedRows {
            lines.append(formatRow(row))
        }

        let joined = lines.joined(separator: "\n")
        return preserveTrailingNewline ? (joined + "\n") : joined
    }

    /// Updates a single cell at `(rowIndex, colIndex)` (raw row index in `table`) and returns serialized GFM Markdown.
    public static func updatingTableCell(
        in table: TableBlock,
        rowIndex: Int,
        colIndex: Int,
        newValue: String,
        preserveTrailingNewline: Bool = false
    ) -> String {
        var norm = normalizeTable(table)
        let colCount = norm.headers.count
        guard colIndex >= 0, colIndex < colCount else {
            return serializeTable(
                headers: norm.headers,
                alignments: norm.alignments,
                dataRows: norm.dataRows,
                preserveTrailingNewline: preserveTrailingNewline
            )
        }

        if let ref = norm.rawRowMap[rowIndex] {
            switch ref {
            case .header:
                norm.headers[colIndex] = newValue
            case .data(let dIdx):
                if norm.dataRows.indices.contains(dIdx) {
                    norm.dataRows[dIdx][colIndex] = newValue
                }
            }
        }

        return serializeTable(
            headers: norm.headers,
            alignments: norm.alignments,
            dataRows: norm.dataRows,
            preserveTrailingNewline: preserveTrailingNewline
        )
    }

    /// Inserts an empty data row above or below `rowIndex` (raw row index in `table`), returning
    /// the updated GFM Markdown and the new row's raw row index in the serialized table.
    public static func insertingTableRow(
        in table: TableBlock,
        atDataRowIndexOrRawRow rowIndex: Int,
        placement: RowInsertPlacement,
        preserveTrailingNewline: Bool = false
    ) -> (markdown: String, targetRawRowIndex: Int) {
        var norm = normalizeTable(table)
        let emptyRow = Array(repeating: "", count: norm.headers.count)

        let insertDataIndex: Int
        if let ref = norm.rawRowMap[rowIndex] {
            switch ref {
            case .header:
                insertDataIndex = 0
            case .data(let dIdx):
                insertDataIndex = (placement == .above) ? dIdx : (dIdx + 1)
            }
        } else if table.separatorRowIndices.contains(rowIndex) {
            insertDataIndex = 0
        } else if rowIndex < 0 {
            insertDataIndex = 0
        } else {
            insertDataIndex = norm.dataRows.count
        }

        let clampedIndex = min(max(insertDataIndex, 0), norm.dataRows.count)
        norm.dataRows.insert(emptyRow, at: clampedIndex)

        let markdown = serializeTable(
            headers: norm.headers,
            alignments: norm.alignments,
            dataRows: norm.dataRows,
            preserveTrailingNewline: preserveTrailingNewline
        )
        // Serialized table always has header at raw 0, separator at raw 1, dataRows[k] at raw 2 + k.
        return (markdown, 2 + clampedIndex)
    }

    /// Deletes the data row at `rawRowIndex`, returning `nil` if `rawRowIndex` is header/separator
    /// or if deleting would leave zero data rows.
    public static func deletingTableRow(
        in table: TableBlock,
        rawRowIndex: Int,
        preserveTrailingNewline: Bool = false
    ) -> String? {
        var norm = normalizeTable(table)
        guard norm.dataRows.count > 1,
              let ref = norm.rawRowMap[rawRowIndex],
              case .data(let dIdx) = ref,
              norm.dataRows.indices.contains(dIdx) else {
            return nil
        }
        norm.dataRows.remove(at: dIdx)
        return serializeTable(
            headers: norm.headers,
            alignments: norm.alignments,
            dataRows: norm.dataRows,
            preserveTrailingNewline: preserveTrailingNewline
        )
    }

    /// Inserts a new column to the left or right of `colIndex`, returning the updated GFM Markdown
    /// and the inserted column's zero-based index.
    public static func insertingTableColumn(
        in table: TableBlock,
        colIndex: Int,
        placement: ColumnInsertPlacement,
        defaultHeaderPrefix: String = "Col",
        preserveTrailingNewline: Bool = false
    ) -> (markdown: String, targetColIndex: Int) {
        var norm = normalizeTable(table)
        let colCount = norm.headers.count
        let clampedCol = min(max(colIndex, 0), max(0, colCount - 1))
        let insertAt = (placement == .left) ? clampedCol : (clampedCol + 1)
        let newHeader = "\(defaultHeaderPrefix) \(colCount + 1)"

        norm.headers.insert(newHeader, at: insertAt)
        norm.alignments.insert(.left, at: insertAt)
        for i in norm.dataRows.indices {
            norm.dataRows[i].insert("", at: insertAt)
        }

        let markdown = serializeTable(
            headers: norm.headers,
            alignments: norm.alignments,
            dataRows: norm.dataRows,
            preserveTrailingNewline: preserveTrailingNewline
        )
        return (markdown, insertAt)
    }

    /// Deletes the column at `colIndex`, returning `nil` if the table has only one column or `colIndex` is out of bounds.
    public static func deletingTableColumn(
        in table: TableBlock,
        colIndex: Int,
        preserveTrailingNewline: Bool = false
    ) -> String? {
        var norm = normalizeTable(table)
        guard norm.headers.count > 1, norm.headers.indices.contains(colIndex) else {
            return nil
        }
        norm.headers.remove(at: colIndex)
        norm.alignments.remove(at: colIndex)
        for i in norm.dataRows.indices {
            norm.dataRows[i].remove(at: colIndex)
        }
        return serializeTable(
            headers: norm.headers,
            alignments: norm.alignments,
            dataRows: norm.dataRows,
            preserveTrailingNewline: preserveTrailingNewline
        )
    }

    /// Updates the alignment of column `colIndex` and returns the serialized GFM Markdown.
    public static func settingTableColumnAlignment(
        in table: TableBlock,
        colIndex: Int,
        alignment: TableColumnAlignment,
        preserveTrailingNewline: Bool = false
    ) -> String {
        var norm = normalizeTable(table)
        if norm.alignments.indices.contains(colIndex) {
            norm.alignments[colIndex] = alignment
        }
        return serializeTable(
            headers: norm.headers,
            alignments: norm.alignments,
            dataRows: norm.dataRows,
            preserveTrailingNewline: preserveTrailingNewline
        )
    }

    /// Delimiter following an ordered list marker (`1.` vs `1)`).
    public enum OrderedListDelimiter: Character, Sendable, Equatable {
        case period = "."
        case parenthesis = ")"
    }

    /// Numbering style for an ordered list item.
    public enum OrderedListStyle: Sendable, Equatable {
        case numeric(value: Int, delimiter: OrderedListDelimiter)
        case alpha(index: Int, isUppercase: Bool, delimiter: OrderedListDelimiter)
        case roman(value: Int, isUppercase: Bool, delimiter: OrderedListDelimiter)

        public var delimiter: OrderedListDelimiter {
            switch self {
            case .numeric(_, let d), .alpha(_, _, let d), .roman(_, _, let d):
                return d
            }
        }
    }

    /// Discriminated kind of a parsed Markdown list line.
    public enum ParsedListKind: Sendable, Equatable {
        case checklist(bullet: Character, isChecked: Bool)
        case unordered(bullet: Character)
        case ordered(OrderedListStyle)
    }

    /// Pure parsed representation of a Markdown list or checklist line.
    public struct ParsedListLine: Sendable, Equatable {
        public let leadingWhitespaceCount: Int
        public let leadingIndent: String
        public let indentLevel: Int
        public let kind: ParsedListKind
        /// UTF-16 length of the marker itself (`- [ ]` = 5, `-` = 1, `1.` = 2, `iii.` = 4).
        public let markerUTF16Length: Int
        /// UTF-16 length of marker plus optional trailing space (`- [ ] ` = 6, `- [ ]` = 5).
        public let prefixUTF16Length: Int
        /// Raw marker substring without leading whitespace or trailing space.
        public let rawMarker: String
        /// Whether a whitespace character immediately follows the marker.
        public let hasTrailingSpace: Bool
        /// Content following the marker and optional single trailing space.
        public let content: String
        /// True when no non-whitespace text appears after the prefix.
        public let isEmptyItem: Bool

        /// Continuation prefix to insert on the next line when pressing Return on a non-empty list item.
        public func nextContinuationPrefix() -> String {
            switch kind {
            case .checklist(let bullet, _):
                return "\(leadingIndent)\(bullet) [ ] "
            case .unordered(let bullet):
                return "\(leadingIndent)\(bullet) "
            case .ordered(let style):
                switch style {
                case .numeric(let value, let delimiter):
                    return "\(leadingIndent)\(value + 1)\(delimiter.rawValue) "
                case .alpha(let index, let isUppercase, let delimiter):
                    let nextIndex = index < 26 ? index + 1 : 1
                    let base: UInt8 = isUppercase ? 65 : 97 // 'A' or 'a'
                    let scalar = UnicodeScalar(base + UInt8(nextIndex - 1))
                    return "\(leadingIndent)\(Character(scalar))\(delimiter.rawValue) "
                case .roman(let value, let isUppercase, let delimiter):
                    let nextRoman = QuickNotesMarkdownHelper.intToRoman(value + 1)
                    let formatted = isUppercase ? nextRoman.uppercased() : nextRoman
                    return "\(leadingIndent)\(formatted)\(delimiter.rawValue) "
                }
            }
        }
    }

    /// Converts an integer (1...1000) to a lowercase canonical Roman numeral string.
    public static func intToRoman(_ value: Int) -> String {
        guard value > 0 else { return "i" }
        let table: [(Int, String)] = [
            (1000, "m"), (900, "cm"), (500, "d"), (400, "cd"),
            (100, "c"), (90, "xc"), (50, "l"), (40, "xl"),
            (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")
        ]
        var remaining = value
        var result = ""
        for (num, sym) in table {
            while remaining >= num {
                result += sym
                remaining -= num
            }
        }
        return result
    }

    /// Parses a lowercase canonical Roman numeral in `1...50`, returning `nil` for non-canonical or out-of-range strings.
    public static func romanToInt(_ lowercase: String) -> Int? {
        guard !lowercase.isEmpty else { return nil }
        let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50]
        var total = 0
        var prev = 0
        for ch in lowercase.reversed() {
            guard let v = values[ch] else { return nil }
            if v < prev {
                total -= v
            } else {
                total += v
            }
            prev = v
        }
        guard total >= 1, total <= 50, intToRoman(total) == lowercase else {
            return nil
        }
        return total
    }

    /// Computes leading whitespace UTF-16 count, raw indent substring, and logical nesting depth (`\t` = 2 spaces).
    public static func leadingIndentation(of line: String) -> (utf16Count: Int, indent: String, spacesEquivalent: Int, indentLevel: Int) {
        var utf16Count = 0
        var spacesEquivalent = 0
        var splitIndex = line.startIndex
        while splitIndex < line.endIndex {
            let ch = line[splitIndex]
            if ch == " " {
                spacesEquivalent += 1
                utf16Count += 1
                splitIndex = line.index(after: splitIndex)
            } else if ch == "\t" {
                spacesEquivalent += 2
                utf16Count += 1
                splitIndex = line.index(after: splitIndex)
            } else {
                break
            }
        }
        let indent = String(line[..<splitIndex])
        return (utf16Count, indent, spacesEquivalent, spacesEquivalent / 2)
    }

    /// Finds the nearest preceding sibling list line at `indentLevel` within `lines` before `index`.
    public static func previousSiblingLine(in lines: [String], before index: Int, indentLevel: Int) -> String? {
        guard index > 0 else { return nil }
        var j = min(index - 1, lines.count - 1)
        while j >= 0 {
            let candidate = lines[j]
            if candidate.trimmingCharacters(in: .whitespaces).isEmpty {
                return nil
            }
            let level = leadingIndentation(of: candidate).indentLevel
            if level > indentLevel {
                j -= 1
                continue
            } else if level < indentLevel {
                return nil
            } else {
                return candidate
            }
        }
        return nil
    }

    /// Parses a single Markdown line as a checklist, unordered bullet, or ordered list item.
    /// Pass `previousLine` (the adjacent previous sibling at the same indent level) to disambiguate `h.` -> `i.` (alphabetic) vs standalone `i.` / `iv.` -> `v.` (Roman).
    public static func parseListLine(_ line: String, previousLine: String? = nil) -> ParsedListLine? {
        parseListLineInternal(line, previousLine: previousLine, allowPreviousLookup: true)
    }

    private static func parseListLineInternal(_ line: String, previousLine: String?, allowPreviousLookup: Bool) -> ParsedListLine? {
        let indentInfo = leadingIndentation(of: line)
        let leadingUTF16Count = indentInfo.utf16Count
        let leadingIndent = indentInfo.indent
        let indentLevel = indentInfo.indentLevel

        let rest = line[line.index(line.startIndex, offsetBy: leadingIndent.count)...]
        guard let first = rest.first else { return nil }

        // 1. Checklist: `[-*+] \[[ xX]\]` followed by end-of-line or space/tab
        if first == "-" || first == "*" || first == "+" {
            let idx1 = rest.index(after: rest.startIndex)
            if idx1 < rest.endIndex, rest[idx1] == " " {
                let idx2 = rest.index(after: idx1)
                if idx2 < rest.endIndex, rest[idx2] == "[" {
                    let idx3 = rest.index(after: idx2)
                    if idx3 < rest.endIndex {
                        let mark = rest[idx3]
                        let idx4 = rest.index(after: idx3)
                        if (mark == " " || mark == "x" || mark == "X"),
                           idx4 < rest.endIndex, rest[idx4] == "]" {
                            let idx5 = rest.index(after: idx4)
                            let isEOL = (idx5 == rest.endIndex)
                            let hasSpace = (!isEOL && (rest[idx5] == " " || rest[idx5] == "\t"))
                            if isEOL || hasSpace {
                                let contentStart = hasSpace ? rest.index(after: idx5) : idx5
                                let content = String(rest[contentStart...])
                                let rawMarker = String(rest[..<idx5])
                                let isChecked = (mark == "x" || mark == "X")
                                return ParsedListLine(
                                    leadingWhitespaceCount: leadingUTF16Count,
                                    leadingIndent: leadingIndent,
                                    indentLevel: indentLevel,
                                    kind: .checklist(bullet: first, isChecked: isChecked),
                                    markerUTF16Length: 5,
                                    prefixUTF16Length: hasSpace ? 6 : 5,
                                    rawMarker: rawMarker,
                                    hasTrailingSpace: hasSpace,
                                    content: content,
                                    isEmptyItem: content.trimmingCharacters(in: .whitespaces).isEmpty
                                )
                            }
                        }
                    }
                }
            }

            // 2. Unordered Bullet: `[-*+] ` or bare `[-*+]` at end-of-line (never matching `---` / `***` / `*italic*`)
            if idx1 == rest.endIndex {
                return ParsedListLine(
                    leadingWhitespaceCount: leadingUTF16Count,
                    leadingIndent: leadingIndent,
                    indentLevel: indentLevel,
                    kind: .unordered(bullet: first),
                    markerUTF16Length: 1,
                    prefixUTF16Length: 1,
                    rawMarker: String(first),
                    hasTrailingSpace: false,
                    content: "",
                    isEmptyItem: true
                )
            } else if rest[idx1] == " " || rest[idx1] == "\t" {
                let contentStart = rest.index(after: idx1)
                let content = String(rest[contentStart...])
                return ParsedListLine(
                    leadingWhitespaceCount: leadingUTF16Count,
                    leadingIndent: leadingIndent,
                    indentLevel: indentLevel,
                    kind: .unordered(bullet: first),
                    markerUTF16Length: 1,
                    prefixUTF16Length: 2,
                    rawMarker: String(first),
                    hasTrailingSpace: true,
                    content: content,
                    isEmptyItem: content.trimmingCharacters(in: .whitespaces).isEmpty
                )
            }
            return nil
        }

        // 3. Ordered list: numeric (`1.`, `12)`) or alphabetic/Roman (`a.`, `a)`, `A.`, `i.`, `I.`, `iii.`)
        let isDigitStart = first.isASCII && first.isNumber
        let isLetterStart = first.isASCII && first.isLetter
        guard isDigitStart || isLetterStart else { return nil }

        var scanIdx = rest.startIndex
        if isDigitStart {
            while scanIdx < rest.endIndex, rest[scanIdx].isASCII && rest[scanIdx].isNumber {
                scanIdx = rest.index(after: scanIdx)
            }
        } else {
            while scanIdx < rest.endIndex, rest[scanIdx].isASCII && rest[scanIdx].isLetter {
                scanIdx = rest.index(after: scanIdx)
            }
        }

        guard scanIdx < rest.endIndex,
              let delimiter = OrderedListDelimiter(rawValue: rest[scanIdx]) else {
            return nil
        }

        let afterDelim = rest.index(after: scanIdx)
        let isEOL = (afterDelim == rest.endIndex)
        let hasSpace = (!isEOL && (rest[afterDelim] == " " || rest[afterDelim] == "\t"))
        guard isEOL || hasSpace else { return nil }

        let token = String(rest[..<scanIdx])
        let rawMarker = String(rest[..<afterDelim])
        let markerUTF16Length = rawMarker.utf16.count
        let prefixUTF16Length = markerUTF16Length + (hasSpace ? 1 : 0)
        let contentStart = hasSpace ? rest.index(after: afterDelim) : afterDelim
        let content = String(rest[contentStart...])
        let isEmptyItem = content.trimmingCharacters(in: .whitespaces).isEmpty

        let orderedStyle: OrderedListStyle
        if isDigitStart {
            guard token.count <= 9, let value = Int(token) else { return nil }
            orderedStyle = .numeric(value: value, delimiter: delimiter)
        } else {
            let allLower = token.allSatisfy { $0.isASCII && $0.isLowercase }
            let allUpper = token.allSatisfy { $0.isASCII && $0.isUppercase }
            guard allLower || allUpper else { return nil }
            let isUppercase = allUpper
            let lowerToken = token.lowercased()

            if token.count > 1 {
                guard let romanValue = romanToInt(lowerToken) else { return nil }
                orderedStyle = .roman(value: romanValue, isUppercase: isUppercase, delimiter: delimiter)
            } else {
                guard let lowerChar = lowerToken.first, let ascii = lowerChar.asciiValue else { return nil }
                let alphaIndex = Int(ascii - 97) + 1 // 'a' == 97
                let romanCandidate = romanToInt(lowerToken)

                let prevParsed: ParsedListLine? = {
                    guard allowPreviousLookup, let previousLine else { return nil }
                    return parseListLineInternal(previousLine, previousLine: nil, allowPreviousLookup: false)
                }()

                if let prevParsed,
                   prevParsed.indentLevel == indentLevel,
                   case .ordered(let prevStyle) = prevParsed.kind {
                    switch prevStyle {
                    case .roman(_, let prevUpper, _) where prevUpper == isUppercase && romanCandidate != nil:
                        orderedStyle = .roman(value: romanCandidate!, isUppercase: isUppercase, delimiter: delimiter)
                    case .alpha(let prevIdx, let prevUpper, _) where prevUpper == isUppercase && alphaIndex == prevIdx + 1:
                        orderedStyle = .alpha(index: alphaIndex, isUppercase: isUppercase, delimiter: delimiter)
                    default:
                        if lowerChar == "i" {
                            orderedStyle = .roman(value: 1, isUppercase: isUppercase, delimiter: delimiter)
                        } else if indentLevel % 3 == 2, let romanCandidate {
                            orderedStyle = .roman(value: romanCandidate, isUppercase: isUppercase, delimiter: delimiter)
                        } else {
                            orderedStyle = .alpha(index: alphaIndex, isUppercase: isUppercase, delimiter: delimiter)
                        }
                    }
                } else {
                    if lowerChar == "i" {
                        orderedStyle = .roman(value: 1, isUppercase: isUppercase, delimiter: delimiter)
                    } else if indentLevel % 3 == 2, let romanCandidate {
                        orderedStyle = .roman(value: romanCandidate, isUppercase: isUppercase, delimiter: delimiter)
                    } else {
                        orderedStyle = .alpha(index: alphaIndex, isUppercase: isUppercase, delimiter: delimiter)
                    }
                }
            }
        }

        return ParsedListLine(
            leadingWhitespaceCount: leadingUTF16Count,
            leadingIndent: leadingIndent,
            indentLevel: indentLevel,
            kind: .ordered(orderedStyle),
            markerUTF16Length: markerUTF16Length,
            prefixUTF16Length: prefixUTF16Length,
            rawMarker: rawMarker,
            hasTrailingSpace: hasSpace,
            content: content,
            isEmptyItem: isEmptyItem
        )
    }

    /// Returns the continuation prefix for pressing Return after `line`, or `""` for non-list lines.
    public static func nextContinuationPrefix(for line: String, previousLine: String? = nil) -> String {
        guard let parsed = parseListLine(line, previousLine: previousLine) else { return "" }
        return parsed.nextContinuationPrefix()
    }

    /// Indents a line by two spaces (`Tab`). For ordered list items, switches marker to tier `(indentLevel + 1) % 3` (`1.` -> `a.` -> `i.`), preserving `.` vs `)`.
    public static func indentedLine(_ line: String) -> String {
        guard let parsed = parseListLine(line),
              case .ordered(let style) = parsed.kind else {
            return "  " + line
        }
        let newLevel = parsed.indentLevel + 1
        let delim = style.delimiter.rawValue
        let marker: String
        switch newLevel % 3 {
        case 0: marker = "1\(delim)"
        case 1: marker = "a\(delim)"
        default: marker = "i\(delim)"
        }
        let trailing = parsed.hasTrailingSpace ? " " : ""
        return "  \(parsed.leadingIndent)\(marker)\(trailing)\(parsed.content)"
    }

    /// Outdents a line by up to 2 leading spaces or 1 leading tab (`Shift+Tab` / Return on empty indented item).
    /// For ordered list items with `indentLevel > 0`, switches marker to tier `(indentLevel - 1) % 3` (`i.` -> `a.` -> `1.`), preserving `.` vs `)`.
    public static func outdentedLine(_ line: String) -> String {
        func stripOneIndentStep(_ s: String) -> String {
            if s.hasPrefix("\t") {
                return String(s.dropFirst(1))
            } else if s.hasPrefix("  ") {
                return String(s.dropFirst(2))
            } else if s.hasPrefix(" ") {
                return String(s.dropFirst(1))
            }
            return s
        }

        guard let parsed = parseListLine(line) else {
            return stripOneIndentStep(line)
        }
        let newIndent = stripOneIndentStep(parsed.leadingIndent)
        guard case .ordered(let style) = parsed.kind, parsed.indentLevel > 0 else {
            let rest = line[line.index(line.startIndex, offsetBy: parsed.leadingIndent.count)...]
            return newIndent + String(rest)
        }
        let newLevel = max(0, parsed.indentLevel - 1)
        let delim = style.delimiter.rawValue
        let marker: String
        switch newLevel % 3 {
        case 0: marker = "1\(delim)"
        case 1: marker = "a\(delim)"
        default: marker = "i\(delim)"
        }
        let trailing = parsed.hasTrailingSpace ? " " : ""
        return "\(newIndent)\(marker)\(trailing)\(parsed.content)"
    }

    /// Toggles `[ ]` ↔ `[x]` on a checklist line (`-`, `*`, or `+` at any indentation), preserving the original bullet and trailing spacing.
    public static func togglingChecklist(in line: String) -> String? {
        guard let parsed = parseListLine(line),
              case .checklist(let bullet, let isChecked) = parsed.kind else {
            return nil
        }
        let nextMark = isChecked ? " " : "x"
        let trailing = parsed.hasTrailingSpace ? " " : ""
        return "\(parsed.leadingIndent)\(bullet) [\(nextMark)]\(trailing)\(parsed.content)"
    }

    /// Handles smart line return and list/checklist continuation in Typora block-level live preview.
    public static func applyLineReturn(lines: [String], at index: Int) -> (updatedLines: [String], nextActiveIndex: Int) {
        guard !lines.isEmpty else {
            return (["", ""], 1)
        }
        let safeIndex = max(0, min(index, lines.count - 1))
        let currentLine = lines[safeIndex]
        let currentIndentLevel = leadingIndentation(of: currentLine).indentLevel
        let prevSibling = previousSiblingLine(in: lines, before: safeIndex, indentLevel: currentIndentLevel)

        if let parsed = parseListLine(currentLine, previousLine: prevSibling) {
            if parsed.isEmptyItem {
                var updated = lines
                if parsed.indentLevel > 0 {
                    updated[safeIndex] = outdentedLine(currentLine)
                } else {
                    updated[safeIndex] = ""
                }
                return (updated, safeIndex)
            } else {
                var updated = lines
                updated.insert(parsed.nextContinuationPrefix(), at: safeIndex + 1)
                return (updated, safeIndex + 1)
            }
        }

        var updated = lines
        updated.insert("", at: safeIndex + 1)
        return (updated, safeIndex + 1)
    }

    /// Handles line edits and multi-line paste operations.
    public static func applyLineEdit(lines: [String], at index: Int, newValue: String) -> (updatedLines: [String], nextActiveIndex: Int) {
        var currentLines = lines.isEmpty ? [""] : lines
        let safeIndex = max(0, min(index, currentLines.count - 1))

        if newValue.contains("\n") {
            let pastedLines = newValue.components(separatedBy: "\n")
            currentLines.remove(at: safeIndex)
            currentLines.insert(contentsOf: pastedLines, at: safeIndex)
            let nextIndex = safeIndex + pastedLines.count - 1
            return (currentLines, max(0, nextIndex))
        } else {
            currentLines[safeIndex] = newValue
            return (currentLines, safeIndex)
        }
    }

    /// Deletes the line at `index` if it is empty and `index > 0`, returning the updated lines and `index - 1`.
    public static func applyBackspaceOnEmptyLine(lines: [String], at index: Int) -> (updatedLines: [String], nextActiveIndex: Int)? {
        guard lines.indices.contains(index), index > 0, lines[index].isEmpty else {
            return nil
        }
        var updated = lines
        updated.remove(at: index)
        return (updated, index - 1)
    }

    /// Applies live in-place Markdown typography attributes across the full string of textStorage.
    @MainActor
    public static func styleAttributedString(
        _ textStorage: NSTextStorage,
        accentColor: NSColor,
        selectedRange: NSRange? = nil,
        typography: NotesEditorTypography = .default,
        ink: NotesEditorInk = .system,
        isDark: Bool = true,
        tableViewportWidth: CGFloat? = nil,
        customTableColumnWidths: [Int: [CGFloat]] = [:],
        customTableColumnRatios: [Int: [CGFloat]] = [:]
    ) {
        let string = textStorage.string
        let fullRange = NSRange(location: 0, length: (string as NSString).length)
        guard fullRange.length > 0 else { return }

        textStorage.beginEditing()
        defer { textStorage.endEditing() }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 2.5

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: typography.bodyFont(),
            .foregroundColor: ink.primary,
            .paragraphStyle: paragraphStyle
        ]
        textStorage.setAttributes(baseAttributes, range: fullRange)

        let nsString = string as NSString
        let italicFont = typography.bodyFont(italic: true)

        let hiddenSyntaxAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 0.01),
            .foregroundColor: NSColor.clear,
            .backgroundColor: NSColor.clear
        ]

        func isLineActive(_ lineRange: NSRange) -> Bool {
            guard let sel = selectedRange, sel.location != NSNotFound else { return false }
            if sel.length == 0 {
                return sel.location >= lineRange.location && sel.location <= lineRange.location + lineRange.length
            } else {
                return NSIntersectionRange(lineRange, sel).length > 0
            }
        }

        func trimmedLineRange(for range: NSRange) -> NSRange {
            var lineRange = nsString.lineRange(for: range)
            while lineRange.length > 0 {
                let char = nsString.character(at: lineRange.location + lineRange.length - 1)
                if char == 0x0A || char == 0x0D {
                    lineRange.length -= 1
                } else {
                    break
                }
            }
            return lineRange
        }

        // 1. Parse structural blocks (code blocks and tables)
        let parsedBlocks = parseBlocks(in: string, selectedRange: selectedRange)

        // 2. Style Fenced Code Blocks (Issue 1)
        let codeParagraphStyle = NSMutableParagraphStyle()
        codeParagraphStyle.lineSpacing = 2.5
        codeParagraphStyle.headIndent = 10
        codeParagraphStyle.firstLineHeadIndent = 10

        var fencedBlockRanges: [NSRange] = []
        for block in parsedBlocks.codeBlocks {
            fencedBlockRanges.append(block.fullRange)

            // Opening fence
            let isCursorOnOpening = isLineActive(block.openingLineRange)
            if isCursorOnOpening {
                textStorage.addAttributes([
                    .font: typography.monoFont(sizeDelta: -1, weight: .semibold),
                    .foregroundColor: ink.secondary,
                    .paragraphStyle: codeParagraphStyle
                ], range: block.openingLineRange)
            } else {
                if block.language.isEmpty {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: block.openingLineRange)
                } else {
                    let lineText = nsString.substring(with: block.openingLineRange)
                    let lineNSString = lineText as NSString
                    let langRangeInLine = lineNSString.range(of: block.language)
                    if langRangeInLine.location != NSNotFound {
                        let prefixRange = NSRange(location: block.openingLineRange.location, length: langRangeInLine.location)
                        textStorage.addAttributes(hiddenSyntaxAttributes, range: prefixRange)

                        let langRange = NSRange(location: block.openingLineRange.location + langRangeInLine.location, length: langRangeInLine.length)
                        textStorage.addAttributes([
                            .font: typography.monoFont(sizeDelta: -2, weight: .bold),
                            .foregroundColor: accentColor.withAlphaComponent(0.85),
                            .paragraphStyle: codeParagraphStyle
                        ], range: langRange)

                        let trailingLoc = block.openingLineRange.location + langRangeInLine.location + langRangeInLine.length
                        let trailingLen = (block.openingLineRange.location + block.openingLineRange.length) - trailingLoc
                        if trailingLen > 0 {
                            textStorage.addAttributes(hiddenSyntaxAttributes, range: NSRange(location: trailingLoc, length: trailingLen))
                        }
                    } else {
                        textStorage.addAttributes(hiddenSyntaxAttributes, range: block.openingLineRange)
                    }
                }
            }

            // Inner code lines: between openingLineRange and closingLineRange
            let innerStart = block.openingLineRange.location + block.openingLineRange.length
            let innerEnd = block.closingLineRange?.location ?? (block.fullRange.location + block.fullRange.length)
            if innerEnd > innerStart {
                let innerRange = NSRange(location: innerStart, length: innerEnd - innerStart)
                textStorage.addAttributes([
                    .font: typography.monoFont(sizeDelta: -0.5),
                    .foregroundColor: ink.primary,
                    .paragraphStyle: codeParagraphStyle
                ], range: innerRange)

                highlightCodeSyntax(
                    in: textStorage,
                    range: innerRange,
                    fullString: nsString,
                    typography: typography,
                    ink: ink,
                    isDark: isDark
                )
            }

            // Closing fence: ALWAYS hide backticks with hiddenSyntaxAttributes unless active multi-character selection intersects it
            if let closingRange = block.closingLineRange {
                let hasMultiCharSelection = (selectedRange != nil && selectedRange!.length > 1 && NSIntersectionRange(closingRange, selectedRange!).length > 0)
                if hasMultiCharSelection {
                    textStorage.addAttributes([
                        .font: typography.monoFont(sizeDelta: -1, weight: .semibold),
                        .foregroundColor: ink.secondary,
                        .paragraphStyle: codeParagraphStyle
                    ], range: closingRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: closingRange)
                }
            }
        }

        // 3. Style Table Blocks (Issue 2)
        var tableBlockRanges: [NSRange] = []
        for (tIdx, table) in parsedBlocks.tables.enumerated() {
            tableBlockRanges.append(table.fullRange)
            let firstSep = table.separatorRowIndices.min()
            let colWidths = resolvedTableColumnWidths(
                for: table,
                tableIndex: tIdx,
                viewportWidth: tableViewportWidth,
                typography: typography,
                customTableColumnWidths: customTableColumnWidths,
                customTableColumnRatios: customTableColumnRatios
            )
            for (rIdx, rowRange) in table.rowRanges.enumerated() {
                if table.activeRowIndices.contains(rIdx) {
                    // Active row: reveal raw Markdown in monospaced font
                    let rowString = nsString.substring(with: rowRange)
                    let isSep = table.separatorRowIndices.contains(rIdx)
                    let isHeader = (firstSep != nil && rIdx < firstSep!) || (firstSep == nil && rIdx == 0 && table.rowRanges.count > 1)

                    if isSep {
                        textStorage.addAttributes([
                            .font: typography.monoFont(sizeDelta: -1),
                            .foregroundColor: accentColor.withAlphaComponent(0.55),
                            .backgroundColor: NSColor.clear
                        ], range: rowRange)
                    } else {
                        textStorage.addAttributes([
                            .font: typography.tableCellFont(isHeader: isHeader),
                            .foregroundColor: isHeader ? accentColor : ink.primary,
                            .backgroundColor: NSColor.clear
                        ], range: rowRange)

                        // Support inline bold, italic, and code inside active table rows
                        var activeRowCodeRanges: [NSRange] = []
                        if let codeRegex {
                            let matches = codeRegex.matches(in: string, range: rowRange)
                            for match in matches {
                                activeRowCodeRanges.append(match.range)
                                guard match.range.length >= 2 else { continue }
                                let innerRange = NSRange(location: match.range.location + 1, length: match.range.length - 2)
                                let innerCode = innerRange.length > 0 ? nsString.substring(with: innerRange) : ""
                                let useCapsule = PurahInlineCodeClassifier.shouldUseCapsule(for: innerCode)

                                textStorage.addAttributes([
                                    .font: typography.monoFont(sizeDelta: -1, weight: .medium),
                                    .foregroundColor: accentColor,
                                    .purahInlineCodeSpan: true
                                ], range: match.range)

                                if innerRange.length > 0 {
                                    if useCapsule {
                                        textStorage.addAttribute(.purahInlineCodeCapsule, value: true, range: innerRange)
                                    } else {
                                        textStorage.addAttributes([
                                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                                            .underlineColor: accentColor.withAlphaComponent(0.30)
                                        ], range: innerRange)
                                    }
                                }

                                let openRange = NSRange(location: match.range.location, length: 1)
                                let closeRange = NSRange(location: match.range.location + match.range.length - 1, length: 1)
                                textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: openRange)
                                textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: closeRange)
                            }
                        }

                        if let boldRegex {
                            let matches = boldRegex.matches(in: string, range: rowRange)
                            for match in matches {
                                if activeRowCodeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                                    continue
                                }
                                textStorage.addAttributes([
                                    .font: typography.tableCellFont(isHeader: isHeader, bold: true),
                                    .foregroundColor: isHeader ? accentColor : ink.primary
                                ], range: match.range)
                            }
                        }

                        if let italicRegex {
                            let matches = italicRegex.matches(in: string, range: rowRange)
                            for match in matches {
                                if activeRowCodeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                                    continue
                                }
                                let mItalicFont = typography.tableCellFont(isHeader: isHeader, italic: true)
                                textStorage.addAttribute(.font, value: mItalicFont, range: match.range)
                            }
                        }

                        if let strikethroughRegex {
                            let matches = strikethroughRegex.matches(in: string, range: rowRange)
                            for match in matches {
                                if activeRowCodeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                                    continue
                                }
                                guard match.range.length >= 4 else { continue }
                                let contentRange = NSRange(location: match.range.location + 2, length: match.range.length - 4)
                                if contentRange.length > 0 {
                                    textStorage.addAttributes([
                                        .foregroundColor: ink.secondary,
                                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                        .strikethroughColor: ink.secondary
                                    ], range: contentRange)
                                }
                                let openRange = NSRange(location: match.range.location, length: 2)
                                let closeRange = NSRange(location: match.range.location + match.range.length - 2, length: 2)
                                textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: openRange)
                                textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: closeRange)
                            }
                        }
                    }

                    // Highlight pipe '|' characters and separators in row
                    let rowNSString = rowString as NSString
                    for cIndex in 0..<rowNSString.length {
                        let char = rowNSString.character(at: cIndex)
                        let charRange = NSRange(location: rowRange.location + cIndex, length: 1)
                        if char == 0x7C { // '|'
                            textStorage.addAttributes([
                                .foregroundColor: accentColor.withAlphaComponent(0.75),
                                .font: typography.monoFont(sizeDelta: -0.5, weight: .bold)
                            ], range: charRange)
                        } else if isSep && (char == 0x2D || char == 0x3A) { // '-' or ':'
                            textStorage.addAttribute(.foregroundColor, value: accentColor.withAlphaComponent(0.45), range: charRange)
                        }
                    }
                } else {
                    let isSep = table.separatorRowIndices.contains(rIdx)
                    let fullRowLineRange = nsString.lineRange(for: rowRange)
                    if isSep {
                        // Collapse inactive table separator row height and prevent multi-line wrap on wide tables
                        let collapsedSepStyle = NSMutableParagraphStyle()
                        collapsedSepStyle.minimumLineHeight = 2.0
                        collapsedSepStyle.maximumLineHeight = 2.0
                        collapsedSepStyle.lineSpacing = 0.0
                        collapsedSepStyle.lineBreakMode = .byTruncatingTail

                        textStorage.addAttributes([
                            .font: NSFont.systemFont(ofSize: 1.0),
                            .foregroundColor: NSColor.clear,
                            .backgroundColor: NSColor.clear,
                            .paragraphStyle: collapsedSepStyle
                        ], range: fullRowLineRange)
                    } else {
                        // Inactive data or header row: keep 11.5pt .clear font while forcing single-line
                        // truncation so wide Markdown rows never wrap invisible pipe syntax across lines,
                        // and size line height dynamically to accommodate wrapped cell content.
                        let isHeader = (firstSep != nil && rIdx < firstSep!) || (firstSep == nil && rIdx == 0 && table.rowRanges.count > 1)
                        let cells = rIdx < table.rowsCells.count ? table.rowsCells[rIdx] : []
                        let rowH = wrappedRowHeight(
                            for: cells,
                            isHeader: isHeader,
                            alignments: table.columnAlignments,
                            colWidths: colWidths,
                            accentColor: accentColor,
                            typography: typography,
                            ink: ink
                        )
                        let inactiveRowStyle = NSMutableParagraphStyle()
                        inactiveRowStyle.lineBreakMode = .byTruncatingTail
                        inactiveRowStyle.minimumLineHeight = rowH
                        inactiveRowStyle.maximumLineHeight = rowH
                        inactiveRowStyle.lineSpacing = 0.0
                        if rIdx == table.rowRanges.count - 1 {
                            inactiveRowStyle.paragraphSpacing = 12.0
                        }

                        textStorage.addAttribute(.paragraphStyle, value: inactiveRowStyle, range: fullRowLineRange)
                        textStorage.addAttributes([
                            .font: typography.bodyFont(),
                            .foregroundColor: NSColor.clear,
                            .backgroundColor: NSColor.clear
                        ], range: rowRange)
                    }
                }
            }
        }

        // 4. Style Horizontal Rules
        for hrRange in parsedBlocks.horizontalRules {
            if isLineActive(hrRange) {
                textStorage.addAttributes([
                    .font: typography.monoFont(sizeDelta: -0.5, weight: .bold),
                    .foregroundColor: accentColor.withAlphaComponent(0.75),
                    .backgroundColor: NSColor.clear
                ], range: hrRange)
            } else {
                textStorage.addAttributes(hiddenSyntaxAttributes, range: hrRange)
            }
        }

        let structuralRanges = fencedBlockRanges + tableBlockRanges + parsedBlocks.horizontalRules

        // 5. Style line-level Markdown (Headings, Checklists, Quotes, Bullets, Ordered Lists)
        struct ParsedLine {
            let lineString: String
            let range: NSRange
            let trimmed: String
            let leadingSpaces: Int
        }

        var lines: [ParsedLine] = []
        nsString.enumerateSubstrings(in: fullRange, options: .byLines) { substring, substringRange, _, _ in
            guard let line = substring else { return }
            let trimmedLeading = line.drop(while: { $0.isWhitespace })
            let leadingWhitespaceCount = line.utf16.count - trimmedLeading.utf16.count
            let trimmedString = String(trimmedLeading)
            lines.append(ParsedLine(lineString: line, range: substringRange, trimmed: trimmedString, leadingSpaces: leadingWhitespaceCount))
        }

        let allLineStrings = lines.map(\.lineString)

        func applyListParagraphStyle(for parsedList: ParsedListLine, markerFont: NSFont, lineRange: NSRange) {
            let baseIndent = CGFloat(parsedList.indentLevel) * 14.0
            let leadingWidth = (parsedList.leadingIndent as NSString).size(withAttributes: [.font: typography.bodyFont()]).width
            let markerWidth = ((parsedList.rawMarker + " ") as NSString).size(withAttributes: [.font: markerFont]).width
            let markerHangWidth = max(14.0, ceil(leadingWidth + markerWidth))

            let listParagraph = NSMutableParagraphStyle()
            listParagraph.lineSpacing = 2.5
            listParagraph.firstLineHeadIndent = baseIndent
            listParagraph.headIndent = baseIndent + markerHangWidth
            textStorage.addAttribute(.paragraphStyle, value: listParagraph, range: lineRange)
        }

        for (lineIdx, line) in lines.enumerated() {
            let substringRange = line.range
            if structuralRanges.contains(where: { NSIntersectionRange($0, substringRange).length > 0 }) {
                continue
            }

            let trimmedString = line.trimmed
            let leadingWhitespaceCount = line.leadingSpaces
            let lineActive = isLineActive(substringRange)

            if trimmedString.hasPrefix("### ") || (trimmedString.hasPrefix("###") && !trimmedString.hasPrefix("####") && trimmedString.count > 3) {
                textStorage.addAttribute(.font, value: typography.headingFont(level: 3), range: substringRange)
                let spacesCount = trimmedString.dropFirst(3).prefix(while: { $0 == " " }).count
                let delimiterLength = 3 + spacesCount
                let delimiterRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: delimiterLength)
                if lineActive {
                    let hashRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: 3)
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: hashRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: delimiterRange)
                }
            } else if trimmedString.hasPrefix("## ") || (trimmedString.hasPrefix("##") && !trimmedString.hasPrefix("###") && trimmedString.count > 2) {
                textStorage.addAttribute(.font, value: typography.headingFont(level: 2), range: substringRange)
                let spacesCount = trimmedString.dropFirst(2).prefix(while: { $0 == " " }).count
                let delimiterLength = 2 + spacesCount
                let delimiterRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: delimiterLength)
                if lineActive {
                    let hashRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: 2)
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: hashRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: delimiterRange)
                }
            } else if trimmedString.hasPrefix("# ") || (trimmedString.hasPrefix("#") && !trimmedString.hasPrefix("##") && trimmedString.count > 1) {
                textStorage.addAttribute(.font, value: typography.headingFont(level: 1), range: substringRange)
                let spacesCount = trimmedString.dropFirst(1).prefix(while: { $0 == " " }).count
                let delimiterLength = 1 + spacesCount
                let delimiterRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: delimiterLength)
                if lineActive {
                    let hashRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: 1)
                    textStorage.addAttribute(.foregroundColor, value: accentColor, range: hashRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: delimiterRange)
                }
            } else if trimmedString.hasPrefix("> ") || (trimmedString.hasPrefix(">") && trimmedString.count > 1) {
                let quoteParagraph = NSMutableParagraphStyle()
                quoteParagraph.lineSpacing = 2.5
                quoteParagraph.headIndent = 12
                quoteParagraph.firstLineHeadIndent = 12

                textStorage.addAttributes([
                    .foregroundColor: ink.secondary,
                    .font: italicFont,
                    .paragraphStyle: quoteParagraph
                ], range: substringRange)

                let quoteSpaces = trimmedString.dropFirst(1).prefix(while: { $0 == " " }).count
                let delimiterLength = 1 + quoteSpaces
                let delimiterRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: delimiterLength)

                if lineActive {
                    let quoteSymbolRange = NSRange(location: substringRange.location + leadingWhitespaceCount, length: 1)
                    textStorage.addAttribute(.foregroundColor, value: accentColor, range: quoteSymbolRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: delimiterRange)
                }
            } else {
                let indentLevel = leadingIndentation(of: line.lineString).indentLevel
                let prevSibling = previousSiblingLine(in: allLineStrings, before: lineIdx, indentLevel: indentLevel)
                if let parsedList = parseListLine(line.lineString, previousLine: prevSibling) {
                    let fullLineRange = nsString.lineRange(for: substringRange)
                    switch parsedList.kind {
                    case .checklist(_, let isChecked):
                        let markerFont = typography.monoFont(weight: .bold)
                        applyListParagraphStyle(for: parsedList, markerFont: markerFont, lineRange: fullLineRange)

                        let prefixRange = NSRange(
                            location: substringRange.location + parsedList.leadingWhitespaceCount,
                            length: parsedList.markerUTF16Length
                        )
                        if lineActive {
                            textStorage.addAttributes([
                                .foregroundColor: accentColor,
                                .font: markerFont
                            ], range: prefixRange)
                        } else {
                            textStorage.addAttributes([
                                .foregroundColor: NSColor.clear,
                                .font: markerFont,
                                .purahChecklistState: NSNumber(value: isChecked)
                            ], range: prefixRange)
                        }

                        if isChecked {
                            let textStart = substringRange.location + parsedList.leadingWhitespaceCount + parsedList.prefixUTF16Length
                            let textEnd = substringRange.location + substringRange.length
                            if textEnd > textStart {
                                let restRange = NSRange(location: textStart, length: textEnd - textStart)
                                textStorage.addAttributes([
                                    .foregroundColor: ink.secondary,
                                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                    .strikethroughColor: ink.secondary
                                ], range: restRange)
                            }
                        }

                    case .unordered:
                        guard parsedList.hasTrailingSpace else { break }
                        let markerFont = typography.bodyFont(weight: .bold)
                        applyListParagraphStyle(for: parsedList, markerFont: markerFont, lineRange: fullLineRange)

                        let bulletRange = NSRange(
                            location: substringRange.location + parsedList.leadingWhitespaceCount,
                            length: parsedList.markerUTF16Length
                        )
                        if lineActive {
                            textStorage.addAttributes([
                                .foregroundColor: accentColor,
                                .font: markerFont
                            ], range: bulletRange)
                        } else {
                            textStorage.addAttributes([
                                .foregroundColor: NSColor.clear,
                                .font: markerFont,
                                .purahBulletLevel: NSNumber(value: parsedList.indentLevel)
                            ], range: bulletRange)
                        }

                    case .ordered:
                        guard parsedList.hasTrailingSpace else { break }
                        let markerFont = typography.monoFont(weight: .semibold)
                        applyListParagraphStyle(for: parsedList, markerFont: markerFont, lineRange: fullLineRange)

                        let markerRange = NSRange(
                            location: substringRange.location + parsedList.leadingWhitespaceCount,
                            length: parsedList.markerUTF16Length
                        )
                        textStorage.addAttributes([
                            .foregroundColor: accentColor,
                            .font: markerFont
                        ], range: markerRange)
                    }
                }
            }
        }

        // 5. Style inline code blocks, inline code, bold, and italics outside structural blocks
        var codeBlockRanges: [NSRange] = []

        func applyBoundaryKerningForCapsule(openRange: NSRange, closeRange: NSRange, lineRange: NSRange) {
            let lineEnd = lineRange.location + lineRange.length
            let isPrecededByWhitespace: Bool = {
                guard openRange.location > lineRange.location else { return false }
                let ch = nsString.character(at: openRange.location - 1)
                guard let scalar = UnicodeScalar(ch) else { return false }
                return CharacterSet.whitespaces.contains(scalar)
            }()
            let isFollowedByWhitespace: Bool = {
                let afterLoc = closeRange.location + closeRange.length
                guard afterLoc < lineEnd else { return true }
                let ch = nsString.character(at: afterLoc)
                guard let scalar = UnicodeScalar(ch) else { return false }
                return CharacterSet.whitespaces.contains(scalar)
            }()

            let openTailRange = NSRange(location: openRange.location + openRange.length - 1, length: 1)
            let closeTailRange = NSRange(location: closeRange.location + closeRange.length - 1, length: 1)
            textStorage.addAttribute(.kern, value: isPrecededByWhitespace ? 1.5 : 2.5, range: openTailRange)
            if closeRange.location + closeRange.length < lineEnd {
                textStorage.addAttribute(.kern, value: isFollowedByWhitespace ? 1.5 : 2.5, range: closeTailRange)
            }
        }

        if let inlineCodeBlockRegex {
            let matches = inlineCodeBlockRegex.matches(in: string, range: fullRange)
            for match in matches {
                if structuralRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    continue
                }
                codeBlockRanges.append(match.range)
                guard match.range.length >= 6 else { continue }
                let innerRange = NSRange(location: match.range.location + 3, length: match.range.length - 6)
                let innerCode = innerRange.length > 0 ? nsString.substring(with: innerRange) : ""
                let useCapsule = PurahInlineCodeClassifier.shouldUseCapsule(for: innerCode)

                textStorage.addAttributes([
                    .font: typography.monoFont(sizeDelta: -0.5, weight: .medium),
                    .foregroundColor: accentColor,
                    .purahInlineCodeSpan: true
                ], range: match.range)

                if innerRange.length > 0 {
                    if useCapsule {
                        textStorage.addAttribute(.purahInlineCodeCapsule, value: true, range: innerRange)
                    } else {
                        textStorage.addAttributes([
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                            .underlineColor: accentColor.withAlphaComponent(0.30)
                        ], range: innerRange)
                    }
                }

                let lineRange = trimmedLineRange(for: match.range)
                let openRange = NSRange(location: match.range.location, length: 3)
                let closeRange = NSRange(location: match.range.location + match.range.length - 3, length: 3)
                if isLineActive(lineRange) {
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: openRange)
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: closeRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: openRange)
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: closeRange)
                    if useCapsule {
                        applyBoundaryKerningForCapsule(openRange: openRange, closeRange: closeRange, lineRange: lineRange)
                    }
                }
            }
        }

        if let codeRegex {
            let matches = codeRegex.matches(in: string, range: fullRange)
            for match in matches {
                if structuralRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    continue
                }
                if codeBlockRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    continue
                }
                codeBlockRanges.append(match.range)
                guard match.range.length >= 2 else { continue }
                let innerRange = NSRange(location: match.range.location + 1, length: match.range.length - 2)
                let innerCode = innerRange.length > 0 ? nsString.substring(with: innerRange) : ""
                let useCapsule = PurahInlineCodeClassifier.shouldUseCapsule(for: innerCode)

                textStorage.addAttributes([
                    .font: typography.monoFont(sizeDelta: -0.5, weight: .medium),
                    .foregroundColor: accentColor,
                    .purahInlineCodeSpan: true
                ], range: match.range)

                if innerRange.length > 0 {
                    if useCapsule {
                        textStorage.addAttribute(.purahInlineCodeCapsule, value: true, range: innerRange)
                    } else {
                        textStorage.addAttributes([
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                            .underlineColor: accentColor.withAlphaComponent(0.30)
                        ], range: innerRange)
                    }
                }

                let lineRange = trimmedLineRange(for: match.range)
                let openRange = NSRange(location: match.range.location, length: 1)
                let closeRange = NSRange(location: match.range.location + match.range.length - 1, length: 1)
                if isLineActive(lineRange) {
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: openRange)
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: closeRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: openRange)
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: closeRange)
                    if useCapsule {
                        applyBoundaryKerningForCapsule(openRange: openRange, closeRange: closeRange, lineRange: lineRange)
                    }
                }
            }
        }

        let allCodeRanges = structuralRanges + codeBlockRanges

        func intersectsInlineCode(_ range: NSRange) -> Bool {
            if allCodeRanges.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                return true
            }
            var found = false
            textStorage.enumerateAttribute(.purahInlineCodeSpan, in: range, options: []) { value, _, stop in
                if (value as? Bool) == true {
                    found = true
                    stop.pointee = true
                }
            }
            return found
        }

        if let boldRegex {
            let matches = boldRegex.matches(in: string, range: fullRange)
            for match in matches {
                if intersectsInlineCode(match.range) {
                    continue
                }
                let lineRange = trimmedLineRange(for: match.range)
                textStorage.addAttribute(.font, value: typography.bodyFont(weight: .bold), range: match.range)
                guard match.range.length >= 4 else { continue }
                let openRange = NSRange(location: match.range.location, length: 2)
                let closeRange = NSRange(location: match.range.location + match.range.length - 2, length: 2)
                if isLineActive(lineRange) {
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: openRange)
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: closeRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: openRange)
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: closeRange)
                }
            }
        }

        if let italicRegex {
            let italicNeedsSyntheticSlant = !italicFont.fontDescriptor.symbolicTraits.contains(.italic)
            let matches = italicRegex.matches(in: string, range: fullRange)
            for match in matches {
                if intersectsInlineCode(match.range) {
                    continue
                }
                textStorage.addAttribute(.font, value: italicFont, range: match.range)
                if italicNeedsSyntheticSlant {
                    textStorage.addAttribute(.obliqueness, value: 0.16, range: match.range)
                }
                guard match.range.length >= 2 else { continue }
                let lineRange = trimmedLineRange(for: match.range)
                let openRange = NSRange(location: match.range.location, length: 1)
                let closeRange = NSRange(location: match.range.location + match.range.length - 1, length: 1)
                if isLineActive(lineRange) {
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: openRange)
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: closeRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: openRange)
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: closeRange)
                }
            }
        }

        if let strikethroughRegex {
            let matches = strikethroughRegex.matches(in: string, range: fullRange)
            for match in matches {
                if intersectsInlineCode(match.range) {
                    continue
                }
                guard match.range.length >= 4 else { continue }
                let contentRange = NSRange(location: match.range.location + 2, length: match.range.length - 4)
                if contentRange.length > 0 {
                    textStorage.addAttributes([
                        .foregroundColor: ink.secondary,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: ink.secondary
                    ], range: contentRange)
                }
                let lineRange = trimmedLineRange(for: match.range)
                let openRange = NSRange(location: match.range.location, length: 2)
                let closeRange = NSRange(location: match.range.location + match.range.length - 2, length: 2)
                if isLineActive(lineRange) {
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: openRange)
                    textStorage.addAttribute(.foregroundColor, value: ink.secondary, range: closeRange)
                } else {
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: openRange)
                    textStorage.addAttributes(hiddenSyntaxAttributes, range: closeRange)
                }
            }
        }
    }
}
