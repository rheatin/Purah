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

    @Test("Table cell splitter unescapes escaped pipes and respects 240pt column cap")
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
        #expect(MarkdownTableView.minColumnWidth == 60.0)
        #expect(MarkdownTableView.comfortableMinColumnWidth == 96.0)
        #expect(MarkdownTableView.maxColumnWidth == 240.0)
    }

    @Test("MarkdownTableView visible-text width estimation strips links and inline markers")
    func tableVisibleTextWidthStripsMarkdownSyntax() {
        let linkCell = "[OpenAI Platform](https://platform.openai.com/docs/very/long/path/that/should/not/count)"
        let plainCell = "OpenAI Platform"

        let linkWidth = MarkdownTableView.estimatedVisualWidth(of: linkCell)
        let plainWidth = MarkdownTableView.estimatedVisualWidth(of: plainCell)
        #expect(abs(linkWidth - plainWidth) < 0.01)
        #expect(linkWidth < MarkdownTableView.maxColumnWidth)

        let styledCell = "**Bold** __AlsoBold__ ~~Old~~ *Italic* `code` \\*escaped\\*"
        // Visible text is "Bold AlsoBold Old Italic code *escaped*" (39 narrow scalars -> 39 * 6.5 + 18.0 = 271.5pt)
        let expectedWidth = CGFloat("Bold AlsoBold Old Italic code *escaped*".unicodeScalars.count) * 6.5 + 18.0
        #expect(abs(MarkdownTableView.estimatedVisualWidth(of: styledCell) - expectedWidth) < 0.01)
    }

    @Test("MarkdownTableView wrap-first solver fits 3-column mixed CJK/English table at 380pt without horizontal scroll")
    func tableWrapFirstSolverFitsThreeColumns() {
        let headers = ["类别", "工具 / 平台", "代表性功能"]
        let rows = [
            ["代码编辑", "Cursor / Windsurf / GitHub Copilot", "实时行内补全、多文件上下文重构、自然语言生成单元测试与自动修复诊断"],
            ["终端工具", "Warp / Claude Code / Codex CLI", "命令行智能建议、自动化脚本执行、跨仓库任务编排与代码库深度检索"],
        ]

        let layout = MarkdownTableView.resolveColumnLayout(
            headers: headers,
            rows: rows,
            containerWidth: 380.0
        )

        #expect(layout.needsHorizontalScroll == false)
        #expect(layout.widths.count == 3)
        #expect(abs((layout.widths.reduce(0, +) + 2.0) - 380.0) < 0.01)
        // Short category column stays compact while long columns get a wider share
        #expect(layout.widths[0] < layout.widths[1])
        #expect(layout.widths[0] < layout.widths[2])
        #expect(layout.widths[1] >= MarkdownTableView.comfortableMinColumnWidth)
        #expect(layout.widths[2] >= MarkdownTableView.comfortableMinColumnWidth)
    }

    @Test("MarkdownTableView solver enables bounded horizontal scroll for 7-column wide tables at 380pt")
    func tableBoundedHorizontalScrollForManyColumns() {
        let headers = [
            "Service Name",
            "Deployment Architecture",
            "Primary Region",
            "Latency Target",
            "Error Budget Policy",
            "Escalation Runbook",
            "Owner Team",
        ]
        let rows = [[
            "edge-api-gateway-production-cluster",
            "Multi-AZ containerized Envoy proxy mesh with automated canary rollouts and circuit breakers",
            "us-west-2 (Oregon) with eu-central-1 failover",
            "P99 under 45ms across all edge PoPs globally",
            "99.95% monthly availability SLO with automated freeze",
            "Page on-call SRE and trigger traffic drain to secondary region",
            "Core Edge Infrastructure & Reliability Group",
        ]]

        let layout = MarkdownTableView.resolveColumnLayout(
            headers: headers,
            rows: rows,
            containerWidth: 380.0
        )

        #expect(layout.needsHorizontalScroll == true)
        #expect(layout.widths.count == 7)
        #expect(layout.widths.allSatisfy { $0 >= MarkdownTableView.minColumnWidth && $0 <= MarkdownTableView.maxColumnWidth })
    }

    @Test("InteractiveMarkdownPreviewView expands multi-line 3-column tables proportionally in both standard and inlineDocumentBody modes without truncation or infinite divider expansion")
    func interactiveMarkdownPreviewMultiLineTableHostingLayout() throws {
        let singleLineMarkdown = """
        | 类别 | 工具 | 功能 |
        | --- | --- | --- |
        | 编辑 | Cursor | 补全 |
        | 终端 | Warp | 建议 |
        """

        let multiLineMarkdown = """
        | 类别 | 工具 / 平台 | 代表性功能 |
        | --- | --- | --- |
        | 代码编辑 | Cursor / Windsurf / GitHub Copilot | 实时行内补全、多文件上下文重构、自然语言生成单元测试与自动修复诊断，支持跨文件上下文理解与智能差异审查 |
        | 终端工具 | Warp / Claude Code / Codex CLI | 命令行智能建议、自动化脚本执行、跨仓库任务编排与代码库深度检索，支持多步骤自主执行与结果验证 |
        """

        func measureInlineHeight(_ md: String) -> CGFloat {
            let view = InteractiveMarkdownPreviewView(
                markdown: md,
                fontSize: 11.5,
                accentColor: .orange,
                showsScrollToBottomButton: false,
                autoFollowTail: false
            )
            .inlineDocumentBody()
            .frame(width: 360, alignment: .topLeading)

            let hostingView = NSHostingView(rootView: view)
            hostingView.frame = NSRect(origin: .zero, size: CGSize(width: 360, height: 600))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: CGSize(width: 360, height: 600)),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentView = hostingView
            hostingView.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            hostingView.layoutSubtreeIfNeeded()
            return hostingView.fittingSize.height
        }

        func firstScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView {
                return sv
            }
            for sub in view.subviews {
                if let found = firstScrollView(in: sub) {
                    return found
                }
            }
            return nil
        }

        func measureStandardScrollDocumentHeight(_ md: String) throws -> CGFloat {
            let view = InteractiveMarkdownPreviewView(
                markdown: md,
                fontSize: 11.5,
                accentColor: .orange,
                showsScrollToBottomButton: false,
                autoFollowTail: false
            )
            .frame(width: 360, height: 80)

            let hostingView = NSHostingView(rootView: view)
            hostingView.frame = NSRect(origin: .zero, size: CGSize(width: 360, height: 80))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: CGSize(width: 360, height: 80)),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentView = hostingView
            hostingView.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            hostingView.layoutSubtreeIfNeeded()

            let scrollView = try #require(firstScrollView(in: hostingView))
            let docView = try #require(scrollView.documentView)
            return docView.frame.height
        }

        let singleInlineHeight = measureInlineHeight(singleLineMarkdown)
        let multiInlineHeight = measureInlineHeight(multiLineMarkdown)
        #expect(singleInlineHeight > 30.0)
        #expect(singleInlineHeight < 140.0)
        #expect(multiInlineHeight > singleInlineHeight * 1.8)
        #expect(multiInlineHeight < 500.0)

        let singleStandardHeight = try measureStandardScrollDocumentHeight(singleLineMarkdown)
        let multiStandardHeight = try measureStandardScrollDocumentHeight(multiLineMarkdown)
        #expect(singleStandardHeight >= 80.0)
        #expect(singleStandardHeight < 140.0)
        #expect(multiStandardHeight > singleStandardHeight * 1.6)
        #expect(multiStandardHeight < 500.0)

        let wideSingleLineMarkdown = """
        | C1 | C2 | C3 | C4 | C5 | C6 | C7 |
        | --- | --- | --- | --- | --- | --- | --- |
        | A | B | C | D | E | F | G |
        | H | I | J | K | L | M | N |
        """
        let wideMultiLineMarkdown = """
        | Service | Architecture | Region | Latency | Budget | Runbook | Owner |
        | --- | --- | --- | --- | --- | --- | --- |
        | edge-api-gateway-production-cluster | Multi-AZ containerized Envoy proxy mesh with automated canary rollouts, circuit breakers, adaptive retries, shadow traffic mirroring, and per-tenant rate limiting across edge PoPs | us-west-2 (Oregon) with eu-central-1 failover and ap-northeast-1 read replica | P99 under 45ms across all global edge PoPs under peak load | 99.95% monthly availability SLO with automated deploy freeze | Page on-call SRE, inspect error budget burn rate, and trigger traffic drain to secondary region | Core Edge Infrastructure & Reliability Engineering Group |
        | billing-ledger-settlement-pipeline | 分布式事件驱动对账引擎，支持幂等重试、多币种实时汇率换算、自动对账差异修复与全链路审计追踪 | us-east-1 (Virginia) 主集群与 ap-southeast-1 容灾备份 | 端到端对账延迟低于 120ms，峰值吞吐每秒十万笔 | 99.99% 账务一致性保障与零数据丢失恢复目标 | 自动隔离异常分片并通知值班财务系统工程师介入处理 | 支付清算与核心账务基础架构团队 |
        """
        let wideSingleHeight = measureInlineHeight(wideSingleLineMarkdown)
        let wideMultiHeight = measureInlineHeight(wideMultiLineMarkdown)
        #expect(wideMultiHeight > wideSingleHeight * 1.8)
        #expect(wideMultiHeight < 500.0)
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
