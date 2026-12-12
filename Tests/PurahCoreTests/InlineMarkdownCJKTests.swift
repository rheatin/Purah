// Tests/PurahCoreTests/InlineMarkdownCJKTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@MainActor
@Suite("Inline Markdown CJK Rendering")
struct InlineMarkdownCJKTests {

    @Test("Bold with delimiters flush against CJK characters")
    func boldFlushWithCJK() {
        // Foundation's CommonMark pass refuses these; the hand-rolled scanner must not.
        let segments = InteractiveMarkdownPreviewView.splitInlineSegments("以**札幌进出、主玩二世谷（二世谷/Niseko）**为例，")
        #expect(segments.contains(.bold("札幌进出、主玩二世谷（二世谷/Niseko）")))
        #expect(segments.first == .plain("以"))
        #expect(segments.last == .plain("为例，"))
    }

    @Test("Bold fully inside CJK text")
    func boldInsideCJK() {
        let segments = InteractiveMarkdownPreviewView.splitInlineSegments("上午：抵达**新千岁机场**后")
        #expect(segments == [
            .plain("上午：抵达"),
            .bold("新千岁机场"),
            .plain("后"),
        ])
    }

    @Test("Inline code and mixed emphasis")
    func codeAndMixed() {
        let segments = InteractiveMarkdownPreviewView.splitInlineSegments("运行 `swift test` 后看 **结果** 与 *备注*")
        #expect(segments.contains(.code("swift test")))
        #expect(segments.contains(.bold("结果")))
        #expect(segments.contains(.italic("备注")))
    }

    @Test("Unpaired delimiters stay literal")
    func unpairedDelimitersLiteral() {
        let segments = InteractiveMarkdownPreviewView.splitInlineSegments("2 * 3 = 6，未闭合 ** 星号")
        #expect(segments == [.plain("2 * 3 = 6，未闭合 ** 星号")])
    }

    @Test("Empty bold markers are not swallowed")
    func emptyBoldIgnored() {
        let segments = InteractiveMarkdownPreviewView.splitInlineSegments("a****b")
        #expect(segments == [.plain("a****b")])
    }

    @Test("Option C inline code renders short capsule and long command cleanly with CJK neighbors")
    func optionCInlineCodeAndCJK() {
        let mixed = #"运行`swift test`并执行`mdfind "kMDItemCFBundleIdentifier == 'com.sheikah.native'"`完成"#
        let segments = InteractiveMarkdownPreviewView.splitInlineSegments(mixed)
        #expect(segments.contains(.code("swift test")))
        #expect(segments.contains(.code(#"mdfind "kMDItemCFBundleIdentifier == 'com.sheikah.native'""#)))
        #expect(PurahInlineCodeClassifier.shouldUseCapsule(for: "swift test") == true)
        #expect(PurahInlineCodeClassifier.shouldUseCapsule(for: #"mdfind "kMDItemCFBundleIdentifier == 'com.sheikah.native'""#) == false)

        let textView = InteractiveMarkdownPreviewView.composeInlineMarkdown(
            mixed,
            fontSize: 11.5,
            accentColor: .orange
        )
        if #available(macOS 15.0, *) {
            let rendered = textView
                .textRenderer(PurahInlineCodeTextRenderer(isDark: true))
                .frame(width: 240)
            let imageRenderer = ImageRenderer(content: rendered)
            #expect(imageRenderer.cgImage != nil)
        }
    }

    @Test("H1-H6 heading parser matches longest prefix first with no stray hash characters")
    func headingLevelsH1ThroughH6() {
        #expect(InteractiveMarkdownPreviewView.parseHeading("# Title") == .init(level: 1, content: "Title"))
        #expect(InteractiveMarkdownPreviewView.parseHeading("## Subtitle") == .init(level: 2, content: "Subtitle"))
        #expect(InteractiveMarkdownPreviewView.parseHeading("### Section") == .init(level: 3, content: "Section"))
        #expect(InteractiveMarkdownPreviewView.parseHeading("#### Deep Section") == .init(level: 4, content: "Deep Section"))
        #expect(InteractiveMarkdownPreviewView.parseHeading("##### Fifth Level") == .init(level: 5, content: "Fifth Level"))
        #expect(InteractiveMarkdownPreviewView.parseHeading("###### Sixth Level") == .init(level: 6, content: "Sixth Level"))
        #expect(InteractiveMarkdownPreviewView.parseHeading("####### Not A Heading") == nil)
        #expect(InteractiveMarkdownPreviewView.parseHeading("#") == nil)
    }

    @Test("Horizontal rules parse outside code blocks and stay literal inside fenced code")
    func horizontalRuleParsing() {
        #expect(InteractiveMarkdownPreviewView.isHorizontalRule("---"))
        #expect(InteractiveMarkdownPreviewView.isHorizontalRule("***"))
        #expect(InteractiveMarkdownPreviewView.isHorizontalRule("___"))
        #expect(InteractiveMarkdownPreviewView.isHorizontalRule("-----"))
        #expect(!InteractiveMarkdownPreviewView.isHorizontalRule("--"))
        #expect(!InteractiveMarkdownPreviewView.isHorizontalRule("-*-"))

        let md = """
        Above
        ---
        ```sh
        ---
        ```
        ***
        Below
        """
        let blocks = InteractiveMarkdownPreviewView.parseBlocks(from: md)
        let hrCount = blocks.filter {
            if case .horizontalRule = $0 { return true }
            return false
        }.count
        #expect(hrCount == 2)
        let codeBlock = blocks.first {
            if case .codeBlock = $0 { return true }
            return false
        }
        #expect(codeBlock == .codeBlock(id: "code_2", language: "sh", code: "---"))
    }

    @Test("Strikethrough, underscore bold, and bold-italic inline segments work with CJK text")
    func extendedInlineSegments() {
        let strike = InteractiveMarkdownPreviewView.splitInlineSegments("请忽略~~旧方案~~采用新方案")
        #expect(strike == [.plain("请忽略"), .strikethrough("旧方案"), .plain("采用新方案")])

        let underBold = InteractiveMarkdownPreviewView.splitInlineSegments("中文__重要提示__说明与 foo__bar__baz")
        #expect(underBold.contains(.bold("重要提示")))
        #expect(!underBold.contains(.bold("bar")))

        let boldItalic = InteractiveMarkdownPreviewView.splitInlineSegments("这是***核心要点***与 ***emphasis***")
        #expect(boldItalic.contains(.boldItalic("核心要点")))
        #expect(boldItalic.contains(.boldItalic("emphasis")))
    }

    @Test("Table cell splitter unescapes escaped pipes and respects 340pt column cap")
    func escapedPipeInTableAndWideColumnCap() {
        let cells = InteractiveMarkdownPreviewView.splitTableCells(#"| Command | Pattern |"#)
        #expect(cells == ["Command", "Pattern"])

        let escapedCells = InteractiveMarkdownPreviewView.splitTableCells(#"| a \| b | c \| d \| e | plain |"#)
        #expect(escapedCells == ["a | b", "c | d | e", "plain"])

        let tableMarkdown = """
        | Key | Expression |
        | --- | --- |
        | Regex | `foo \\| bar` |
        """
        let blocks = InteractiveMarkdownPreviewView.parseBlocks(from: tableMarkdown)
        #expect(blocks.count == 1)
        if case .table(_, let headers, let rows, _) = blocks.first {
            #expect(headers == ["Key", "Expression"])
            #expect(rows == [["Regex", "`foo | bar`"]])
        } else {
            Issue.record("Expected parsed table block")
        }
        #expect(MarkdownTableView.maxColumnWidth == 340.0)
    }

    @Test("QuickNotesMarkdownHelper styles ~~strikethrough~~ in NSTextStorage and table cells")
    func quickNotesStrikethroughStyling() {
        let sample = "Keep ~~deprecated~~ item"
        let storage = NSTextStorage(string: sample)
        QuickNotesMarkdownHelper.styleAttributedString(
            storage,
            accentColor: .systemOrange,
            selectedRange: nil
        )
        let wordRange = (sample as NSString).range(of: "deprecated")
        let strikeAttr = storage.attribute(.strikethroughStyle, at: wordRange.location, effectiveRange: nil) as? Int
        #expect(strikeAttr == NSUnderlineStyle.single.rawValue)

        let openDelimLoc = (sample as NSString).range(of: "~~").location
        let hiddenColor = storage.attribute(.foregroundColor, at: openDelimLoc, effectiveRange: nil) as? NSColor
        #expect(hiddenColor == NSColor.clear)

        // When cursor is on the same line, delimiters remain visible instead of hidden.
        let activeStorage = NSTextStorage(string: sample)
        QuickNotesMarkdownHelper.styleAttributedString(
            activeStorage,
            accentColor: .systemOrange,
            selectedRange: NSRange(location: wordRange.location, length: 0)
        )
        let activeDelimColor = activeStorage.attribute(.foregroundColor, at: openDelimLoc, effectiveRange: nil) as? NSColor
        #expect(activeDelimColor != NSColor.clear)

        // Table cell strikethrough strips delimiters and applies strikethrough attribute.
        let cell = QuickNotesMarkdownHelper.attributedTableCell(
            "Old ~~v1~~ v2",
            isHeader: false,
            alignment: .left,
            accentColor: .systemOrange
        )
        #expect(cell.string == "Old v1 v2")
        let v1Loc = (cell.string as NSString).range(of: "v1").location
        let cellStrike = cell.attribute(.strikethroughStyle, at: v1Loc, effectiveRange: nil) as? Int
        #expect(cellStrike == NSUnderlineStyle.single.rawValue)
    }

    @Test("Compact stepped AI chip preview strips block syntax and keeps exact plain text")
    func inlineChipPreviewFormatting() {
        let md = """
        # Plan
        - [ ] Run **tests**
        - [x] Verify `build`
        - Ship ~~old~~ release
        ```sh
        echo ok
        ```
        """
        let preview = QuickNotesMarkdownHelper.inlinePreviewAttributedString(
            from: md,
            fontSize: 10,
            ink: .primary,
            accentColor: .orange
        )
        #expect(preview.plainText == String(preview.attributed.characters))
        #expect(preview.plainText.contains("Plan"))
        #expect(!preview.plainText.contains("# Plan"))
        #expect(preview.plainText.contains("☐ Run tests"))
        #expect(preview.plainText.contains("☑ Verify build"))
        #expect(preview.plainText.contains("• Ship old release"))
        #expect(!preview.plainText.contains("```"))
    }

    @Test("ClipboardHoverApertureView.looksLikeMarkdown distinguishes Markdown from plain text, JSON, XML, and URLs")
    func hoverPreviewMarkdownHeuristic() {
        // Positive cases
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("# Release Notes\nAll checks passed."))
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("#### Subsection\nDetails here"))
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("Example:\n```swift\nlet x = 1\n```"))
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("| Col A | Col B |\n| --- | --- |\n| 1 | 2 |"))
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("- [ ] First task\n- [x] Second task"))
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("- Item one\n- Item two"))
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("1. First step\n2. Second step"))
        #expect(ClipboardHoverApertureView.looksLikeMarkdown("> First quote\n> Second quote"))

        // Negative cases
        #expect(!ClipboardHoverApertureView.looksLikeMarkdown("https://example.com/docs/markdown#section"))
        #expect(!ClipboardHoverApertureView.looksLikeMarkdown("Just a regular line.\nAnother plain sentence."))
        #expect(!ClipboardHoverApertureView.looksLikeMarkdown("{\n  \"title\": \"# Not Markdown\",\n  \"items\": [\"- a\", \"- b\"]\n}"))
        #expect(!ClipboardHoverApertureView.looksLikeMarkdown("<?xml version=\"1.0\"?>\n<root><item>Hello</item></root>"))
        #expect(!ClipboardHoverApertureView.looksLikeMarkdown("[2026-12-12 10:00:00] INFO Booted\n[2026-12-12 10:00:01] INFO Ready"))
    }
}
