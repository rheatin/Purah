// Sources/PurahUI/DrawerPanels/QuickNoteDrawerView.swift
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PurahCore

/// Cheat sheet popover displaying Markdown syntax hints and keyboard conventions.
public struct MarkdownTipsPopoverView: View {
    public init() {}
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "keyboard")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.accentColor)
                Text("notes.tips.title".localized)
                    .font(tokens.monoFont(size: 11, weight: .bold))
            }

            Divider()

            VStack(alignment: .leading, spacing: 3.5) {
                shortcutRow(syntax: "# Title", meaning: "notes.tips.h1".localized)
                shortcutRow(syntax: "## Subtitle", meaning: "notes.tips.h2".localized)
                shortcutRow(syntax: "**bold**", meaning: "notes.tips.bold".localized)
                shortcutRow(syntax: "*italic*", meaning: "notes.tips.italic".localized)
                shortcutRow(syntax: "~~strike~~", meaning: DailyPodsUXCopy.text("notes.tips.strikethrough", fallback: "Strikethrough (⌘⇧X)"))
                shortcutRow(syntax: "`code`", meaning: "notes.tips.code".localized)
                shortcutRow(syntax: "[text](url)", meaning: DailyPodsUXCopy.text("notes.tips.pasteLink", fallback: "Paste URL on Selection"))
                shortcutRow(syntax: "```code```", meaning: "notes.tips.codeBlock".localized)
                shortcutRow(syntax: "| a | b |", meaning: "notes.tips.table".localized)
                shortcutRow(syntax: "- [ ] (⌘⏎)", meaning: "notes.tips.checklist".localized)
                shortcutRow(syntax: "- / 1. / Tab", meaning: "notes.tips.list".localized)
                shortcutRow(syntax: "> quote", meaning: "notes.tips.quote".localized)
            }
        }
        .padding(8)
        .frame(width: 210)
    }

    private func shortcutRow(syntax: String, meaning: String) -> some View {
        HStack {
            Text(syntax)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundColor(tokens.hudPrimaryInk)
            Spacer()
            Text(meaning)
                .font(tokens.monoFont(size: 9, weight: .regular))
                .foregroundColor(tokens.hudSecondaryInk)
        }
    }
}

/// Preference key tracking the maximum Y coordinate of the bottom anchor in a scroll area.
public struct BottomAnchorMaxYPreferenceKey: PreferenceKey {
    public static let defaultValue: CGFloat = 0
    public static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Floating circular scroll-to-bottom button matching the Purah design system.
public struct FloatingScrollToBottomButton: View {
    public let accentColor: Color
    public let compact: Bool
    public let action: () -> Void

    public init(accentColor: Color, compact: Bool = false, action: @escaping () -> Void) {
        self.accentColor = accentColor
        self.compact = compact
        self.action = action
    }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public var body: some View {
        let effectiveAccent = accentColor.adaptiveInk(for: tokens.colorScheme)
        let diameter: CGFloat = compact ? 20 : 26
        let iconSize: CGFloat = compact ? 8.5 : 10
        let outerPadding: CGFloat = compact ? 6 : 10
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(tokens.surface2)
                    .frame(width: diameter, height: diameter)
                Circle()
                    .fill(tokens.controlElevatedFill)
                    .frame(width: diameter, height: diameter)
                Circle()
                    .stroke(effectiveAccent.opacity(0.75), lineWidth: 1.2)
                    .frame(width: diameter, height: diameter)
                Image(systemName: "arrow.down")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundColor(effectiveAccent)
            }
            .shadow(color: tokens.contactShadow, radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .help("Scroll to bottom")
        .accessibilityLabel("Scroll to bottom")
        .padding(outerPadding)
        .transition(.opacity.combined(with: .scale(scale: 0.85)))
    }
}

/// Equatable wrapper around `InteractiveMarkdownPreviewView(...).inlineDocumentBody()`
/// that compares only value inputs (ignoring closure references) so historical AI turns
/// are skipped by SwiftUI's diff engine while newer turns stream.
public struct CachedInlineMarkdownView: View, Equatable {
    public let markdown: String
    public let fontSize: CGFloat
    public let accentColor: Color
    public let isDark: Bool
    public let themePackId: String
    public let rendersChecklists: Bool
    public let allowsTextSelection: Bool
    public let assetsDirectory: URL?
    public let onToggleChecklist: ((Int) -> Void)?
    public let onRequestEdit: (() -> Void)?

    public init(
        markdown: String,
        fontSize: CGFloat = 11.5,
        accentColor: Color,
        isDark: Bool,
        themePackId: String = "",
        rendersChecklists: Bool? = nil,
        allowsTextSelection: Bool = true,
        assetsDirectory: URL? = nil,
        onToggleChecklist: ((Int) -> Void)? = nil,
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.markdown = markdown
        self.fontSize = fontSize
        self.accentColor = accentColor
        self.isDark = isDark
        self.themePackId = themePackId
        self.rendersChecklists = rendersChecklists ?? (onToggleChecklist != nil)
        self.allowsTextSelection = allowsTextSelection
        self.assetsDirectory = assetsDirectory
        self.onToggleChecklist = onToggleChecklist
        self.onRequestEdit = onRequestEdit
    }

    nonisolated public static func == (lhs: CachedInlineMarkdownView, rhs: CachedInlineMarkdownView) -> Bool {
        lhs.markdown == rhs.markdown
            && lhs.fontSize == rhs.fontSize
            && lhs.accentColor == rhs.accentColor
            && lhs.isDark == rhs.isDark
            && lhs.themePackId == rhs.themePackId
            && lhs.rendersChecklists == rhs.rendersChecklists
            && lhs.allowsTextSelection == rhs.allowsTextSelection
            && lhs.assetsDirectory == rhs.assetsDirectory
    }

    public var body: some View {
        InteractiveMarkdownPreviewView(
            markdown: markdown,
            fontSize: fontSize,
            accentColor: accentColor,
            showsScrollToBottomButton: false,
            autoFollowTail: false,
            allowsTextSelection: allowsTextSelection,
            assetsDirectory: assetsDirectory,
            onToggleChecklist: rendersChecklists ? onToggleChecklist : nil,
            onRequestEdit: onRequestEdit
        )
        .inlineDocumentBody()
    }
}

/// Interactive rich Markdown preview supporting live checklist toggling,
/// tables, fenced code blocks with copy, headings, quotes, and click-to-edit transition.
public struct InteractiveMarkdownPreviewView: View {
    public let markdown: String
    public let fontSize: CGFloat
    public let accentColor: Color
    public let showsScrollToBottomButton: Bool
    public let autoFollowTail: Bool
    public let allowsTextSelection: Bool
    public let assetsDirectory: URL?
    public let onToggleChecklist: ((Int) -> Void)?
    public let onRequestEdit: (() -> Void)?
    private let rendersInlineDocument: Bool

    @State private var scrollController: TailFollowScrollController

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private func resolveEditorTypography(tokens: PurahSurfaceTokens) -> NotesEditorTypography {
        NotesEditorTypography.resolve(
            tokens: tokens,
            overrideFontFamily: nil,
            bodySize: fontSize
        )
    }

    private init(
        markdown: String,
        fontSize: CGFloat,
        accentColor: Color,
        showsScrollToBottomButton: Bool,
        autoFollowTail: Bool,
        allowsTextSelection: Bool,
        assetsDirectory: URL?,
        onToggleChecklist: ((Int) -> Void)?,
        onRequestEdit: (() -> Void)?,
        rendersInlineDocument: Bool
    ) {
        self.markdown = markdown
        self.fontSize = fontSize
        self.accentColor = accentColor
        self.showsScrollToBottomButton = showsScrollToBottomButton
        self.autoFollowTail = autoFollowTail
        self.allowsTextSelection = allowsTextSelection
        self.assetsDirectory = assetsDirectory
        self.onToggleChecklist = onToggleChecklist
        self.onRequestEdit = onRequestEdit
        self.rendersInlineDocument = rendersInlineDocument
        self._scrollController = State(initialValue: TailFollowScrollController(followsTail: autoFollowTail))
    }

    public init(
        markdown: String,
        fontSize: CGFloat = 11.5,
        accentColor: Color,
        showsScrollToBottomButton: Bool = true,
        autoFollowTail: Bool = true,
        allowsTextSelection: Bool = true,
        assetsDirectory: URL? = nil,
        onToggleChecklist: ((Int) -> Void)? = nil,
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.init(
            markdown: markdown,
            fontSize: fontSize,
            accentColor: accentColor,
            showsScrollToBottomButton: showsScrollToBottomButton,
            autoFollowTail: autoFollowTail,
            allowsTextSelection: allowsTextSelection,
            assetsDirectory: assetsDirectory,
            onToggleChecklist: onToggleChecklist,
            onRequestEdit: onRequestEdit,
            rendersInlineDocument: false
        )
    }

    public init(
        markdown: String,
        accentColor: Color,
        assetsDirectory: URL? = nil,
        onToggleChecklist: @escaping (Int) -> Void,
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.init(
            markdown: markdown,
            fontSize: 11.5,
            accentColor: accentColor,
            assetsDirectory: assetsDirectory,
            onToggleChecklist: Optional(onToggleChecklist),
            onRequestEdit: onRequestEdit
        )
    }

    public init(
        content: Binding<String>,
        fontSize: CGFloat = 11.5,
        accentColor: Color = ThemeManager.shared.palette.secondaryAccent,
        showsScrollToBottomButton: Bool = true,
        autoFollowTail: Bool = true,
        assetsDirectory: URL? = nil,
        onToggleChecklist: ((Int) -> Void)? = nil,
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.init(
            markdown: content.wrappedValue,
            fontSize: fontSize,
            accentColor: accentColor,
            showsScrollToBottomButton: showsScrollToBottomButton,
            autoFollowTail: autoFollowTail,
            allowsTextSelection: true,
            assetsDirectory: assetsDirectory,
            onToggleChecklist: onToggleChecklist,
            onRequestEdit: onRequestEdit,
            rendersInlineDocument: false
        )
    }

    struct ParsedHeading: Equatable {
        let level: Int
        let content: String
    }

    enum PreviewBlock: Identifiable, Equatable {
        case table(id: String, headers: [String], rows: [[String]], alignments: [Alignment])
        case codeBlock(id: String, language: String, code: String)
        case horizontalRule(id: String)
        case image(id: String, altText: String, path: String)
        case line(id: String, index: Int, text: String, previousSibling: String?)

        var id: String {
            switch self {
            case .table(let id, _, _, _): return id
            case .codeBlock(let id, _, _): return id
            case .horizontalRule(let id): return id
            case .image(let id, _, _): return id
            case .line(let id, _, _, _): return id
            }
        }
    }

    public var body: some View {
        if rendersInlineDocument {
            inlineDocumentContent
        } else {
            scrollableDocumentContent
        }
    }

    @ViewBuilder
    private var scrollableDocumentContent: some View {
        ScrollViewReader { scrollProxy in
            ZStack(alignment: .bottomTrailing) {
                // Long-form document preview: the reader needs to know
                // there is more below, so it keeps overlay indicators.
                PurahScrollableBody(indicators: .automatic) {
                    let blocks = Self.parseBlocks(from: markdown)
                    let resolvedTokens = tokens
                    VStack(alignment: .leading, spacing: 6) {
                        if blocks.isEmpty || blocks.allSatisfy({ isBlockEmpty($0) }) {
                            HStack(spacing: 6) {
                                Image(systemName: "pencil.line")
                                    .font(.system(size: 11))
                                    .foregroundColor(accentColor.opacity(0.75))
                                Text("notes.empty".localized)
                                    .font(resolvedTokens.displayFont(size: 11, weight: .regular))
                                    .tracking(resolvedTokens.titleTracking)
                                    .foregroundColor(resolvedTokens.hudSecondaryInk.opacity(0.5))
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            let resolvedTypography = resolveEditorTypography(tokens: resolvedTokens)
                            let capsuleRadius = max(2, CGFloat(resolvedTokens.geometry.controlRadius) - 2)
                            ForEach(blocks) { block in
                                renderBlock(block, tokens: resolvedTokens, typography: resolvedTypography)
                                    .modifier(
                                        PurahInlineCodeTextRendererModifier(
                                            isEnabled: Self.blockContainsInlineCode(block),
                                            isDark: colorScheme == .dark,
                                            capsuleRadius: capsuleRadius
                                        )
                                    )
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("markdownBottomAnchor")
                    }
                    .modifier(PurahConditionalTextSelectionModifier(isEnabled: allowsTextSelection))
                    .padding(6)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
                    .background {
                        if let onRequestEdit {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    onRequestEdit()
                                }
                        }
                    }
                }
                .background {
                    if let onRequestEdit {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onRequestEdit()
                            }
                    }
                }
                .purahTailFollow(
                    controller: scrollController,
                    isEnabled: showsScrollToBottomButton || autoFollowTail
                )
                .onChange(of: markdown) { _, _ in
                    if autoFollowTail && scrollController.shouldAutoScrollOnContentUpdate {
                        scrollController.performProgrammaticScrollToBottom(animated: false) {
                            scrollProxy.scrollTo("markdownBottomAnchor", anchor: .bottom)
                        }
                    }
                }

                if showsScrollToBottomButton && scrollController.showsJumpToBottom {
                    FloatingScrollToBottomButton(accentColor: accentColor) {
                        scrollController.jumpToBottom {
                            scrollProxy.scrollTo("markdownBottomAnchor", anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private func isBlockEmpty(_ block: PreviewBlock) -> Bool {
        switch block {
        case .table(_, let headers, let rows, _):
            return headers.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } &&
                   rows.allSatisfy { $0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        case .codeBlock(_, _, let code):
            return code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .horizontalRule:
            return false
        case .image:
            return false
        case .line(_, _, let text, _):
            return text.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private static func blockContainsInlineCode(_ block: PreviewBlock) -> Bool {
        switch block {
        case .line(_, _, let text, _):
            return text.contains("`")
        case .table(_, let headers, let rows, _):
            return headers.contains(where: { $0.contains("`") })
                || rows.contains(where: { row in row.contains(where: { $0.contains("`") }) })
        case .codeBlock, .horizontalRule, .image:
            return false
        }
    }

    @ViewBuilder
    private var inlineDocumentContent: some View {
        let blocks = Self.parseBlocks(from: markdown)
        let resolvedTokens = tokens
        let resolvedTypography = resolveEditorTypography(tokens: resolvedTokens)
        let capsuleRadius = max(2, CGFloat(resolvedTokens.geometry.controlRadius) - 2)
        VStack(alignment: .leading, spacing: 6) {
            if !blocks.isEmpty && !blocks.allSatisfy({ isBlockEmpty($0) }) {
                ForEach(blocks) { block in
                    renderBlock(block, tokens: resolvedTokens, typography: resolvedTypography)
                        .modifier(
                            PurahInlineCodeTextRendererModifier(
                                isEnabled: Self.blockContainsInlineCode(block),
                                isDark: colorScheme == .dark,
                                capsuleRadius: capsuleRadius
                            )
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .modifier(PurahConditionalTextSelectionModifier(isEnabled: allowsTextSelection))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    public func inlineDocumentBody() -> some View {
        InteractiveMarkdownPreviewView(
            markdown: markdown,
            fontSize: fontSize,
            accentColor: accentColor,
            showsScrollToBottomButton: false,
            autoFollowTail: false,
            allowsTextSelection: allowsTextSelection,
            assetsDirectory: assetsDirectory,
            onToggleChecklist: onToggleChecklist,
            onRequestEdit: onRequestEdit,
            rendersInlineDocument: true
        )
    }

    @ViewBuilder
    private func renderBlock(
        _ block: PreviewBlock,
        tokens: PurahSurfaceTokens,
        typography: NotesEditorTypography
    ) -> some View {
        switch block {
        case .table(_, let headers, let rows, let alignments):
            MarkdownTableView(
                headers: headers,
                rows: rows,
                alignments: alignments,
                accentColor: accentColor,
                renderCell: { text, size, isBold, color in
                    renderInlineMarkdown(
                        text,
                        fontSize: size,
                        isBold: isBold,
                        baseColor: color,
                        tokens: tokens,
                        typography: typography
                    )
                }
            )
        case .codeBlock(_, let language, let code):
            MarkdownCodeBlockView(
                language: language,
                code: code,
                accentColor: accentColor
            )
        case .horizontalRule:
            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: 1)
                .padding(.vertical, 4)
        case .image(_, let altText, let path):
            MarkdownLocalImageView(
                altText: altText,
                rawPath: path,
                assetsDirectory: assetsDirectory ?? PurahPluginFileStorage.cached(pluginId: "notes").assetsDirectory,
                accentColor: accentColor
            )
        case .line(_, let index, let text, let previousSibling):
            renderLine(
                text,
                index: index,
                previousSibling: previousSibling,
                tokens: tokens,
                typography: typography
            )
        }
    }

    static func parseHeading(_ line: String) -> ParsedHeading? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for level in stride(from: 6, through: 1, by: -1) {
            let prefix = String(repeating: "#", count: level) + " "
            if trimmed.hasPrefix(prefix) {
                let content = String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)
                return ParsedHeading(level: level, content: content)
            }
        }
        let hashes = trimmed.prefix(while: { $0 == "#" })
        if (1...6).contains(hashes.count), hashes.count < trimmed.count {
            let content = String(trimmed.dropFirst(hashes.count)).trimmingCharacters(in: .whitespaces)
            if !content.isEmpty {
                return ParsedHeading(level: hashes.count, content: content)
            }
        }
        return nil
    }

    static func isHorizontalRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3, let first = trimmed.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return trimmed.allSatisfy { $0 == first }
    }

    private var checkedMarkInk: Color {
        guard let srgb = NSColor(accentColor).usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return luminance > 0.58 ? Color(red: 0.08, green: 0.08, blue: 0.10) : .white
    }

    @ViewBuilder
    private func renderLine(
        _ line: String,
        index: Int,
        previousSibling: String? = nil,
        tokens: PurahSurfaceTokens,
        typography: NotesEditorTypography
    ) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        if let heading = Self.parseHeading(trimmed) {
            switch heading.level {
            case 1:
                renderInlineMarkdown(heading.content, fontSize: fontSize + 4, isBold: true, usesDisplayFamily: true, tokens: tokens, typography: typography)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.top, 3)
            case 2:
                renderInlineMarkdown(heading.content, fontSize: fontSize + 2.5, isBold: true, usesDisplayFamily: true, tokens: tokens, typography: typography)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.top, 2)
            case 3:
                renderInlineMarkdown(heading.content, fontSize: fontSize + 1, isBold: true, usesDisplayFamily: true, tokens: tokens, typography: typography)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.top, 1)
            case 4:
                renderInlineMarkdown(heading.content, fontSize: fontSize + 0.5, isBold: true, usesDisplayFamily: true, tokens: tokens, typography: typography)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.top, 1)
            case 5:
                renderInlineMarkdown(heading.content, fontSize: fontSize, fontWeight: .semibold, baseColor: tokens.hudSecondaryInk, usesDisplayFamily: true, tokens: tokens, typography: typography)
            default:
                renderInlineMarkdown(
                    heading.content,
                    fontSize: fontSize,
                    fontWeight: .semibold,
                    baseColor: accentColor.adaptiveInk(for: tokens.colorScheme).opacity(0.85),
                    usesDisplayFamily: true,
                    tokens: tokens,
                    typography: typography
                )
            }
        } else if trimmed.hasPrefix(">") {
            let content = String(trimmed.drop(while: { $0 == ">" || $0.isWhitespace }))
            HStack(spacing: 6) {
                Rectangle()
                    .fill(accentColor.opacity(0.7))
                    .frame(width: 2.5)
                renderInlineMarkdown(content, fontSize: max(9, fontSize - 1), isBold: false, baseColor: tokens.hudSecondaryInk, tokens: tokens, typography: typography)
            }
            .padding(.vertical, 1)
        } else if let parsedList = QuickNotesMarkdownHelper.parseListLine(line, previousLine: previousSibling),
                  (parsedList.hasTrailingSpace || {
                      if case .checklist = parsedList.kind { return true }
                      return false
                  }()) {
            let leadingIndentPadding = CGFloat(parsedList.indentLevel) * 14
            switch parsedList.kind {
            case .checklist(_, let isChecked):
                let checkboxGraphic = ZStack {
                    if isChecked {
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(accentColor)
                            .frame(width: 12.5, height: 12.5)
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.0, weight: .bold))
                            .foregroundColor(checkedMarkInk)
                    } else {
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(tokens.hudPrimaryInk.opacity(tokens.isDark ? 0.06 : 0.04))
                            .frame(width: 12.5, height: 12.5)
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .stroke(accentColor.opacity(0.65), lineWidth: 1.2)
                            .frame(width: 12.5, height: 12.5)
                    }
                }
                .padding(.top, max(1.5, (fontSize - 10.5) * 0.35))

                HStack(alignment: .top, spacing: 6) {
                    if let onToggleChecklist {
                        Button {
                            onToggleChecklist(index)
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(isChecked ? .levelChange : .alignment)
                        } label: {
                            checkboxGraphic
                        }
                        .buttonStyle(.plain)
                        .help("notes.toggleChecklist".localized)
                    } else {
                        checkboxGraphic
                    }

                    if isChecked {
                        renderInlineMarkdown(parsedList.content, fontSize: fontSize, tokens: tokens, typography: typography)
                            .strikethrough(true, color: tokens.hudSecondaryInk.opacity(0.6))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        renderInlineMarkdown(parsedList.content, fontSize: fontSize, tokens: tokens, typography: typography)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.leading, leadingIndentPadding)

            case .unordered:
                HStack(alignment: .top, spacing: 6) {
                    Group {
                        switch parsedList.indentLevel % 3 {
                        case 0:
                            Circle()
                                .fill(accentColor)
                                .frame(width: 4.8, height: 4.8)
                        case 1:
                            Circle()
                                .stroke(accentColor.opacity(0.88), lineWidth: 1.25)
                                .frame(width: 4.8, height: 4.8)
                        default:
                            RoundedRectangle(cornerRadius: 1.2, style: .continuous)
                                .fill(accentColor.opacity(0.80))
                                .frame(width: 4.4, height: 4.4)
                        }
                    }
                    .padding(.top, max(4.5, fontSize * 0.42))

                    renderInlineMarkdown(parsedList.content, fontSize: fontSize, tokens: tokens, typography: typography)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, leadingIndentPadding)

            case .ordered:
                HStack(alignment: .top, spacing: 5) {
                    Text(parsedList.rawMarker)
                        .font(Self.monoFont(typography, size: fontSize * 0.92, weight: .semibold))
                        .foregroundColor(accentColor)
                        .padding(.top, 0.5)

                    renderInlineMarkdown(parsedList.content, fontSize: fontSize, tokens: tokens, typography: typography)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, leadingIndentPadding)
            }
        } else if trimmed.isEmpty {
            Spacer().frame(height: 3)
        } else {
            renderInlineMarkdown(line, fontSize: fontSize, tokens: tokens, typography: typography)
                .lineSpacing(2)
        }
    }

    private func renderInlineMarkdown(
        _ text: String,
        fontSize: CGFloat,
        isBold: Bool = false,
        fontWeight: Font.Weight? = nil,
        baseColor: Color? = nil,
        usesDisplayFamily: Bool = false,
        tokens: PurahSurfaceTokens,
        typography: NotesEditorTypography
    ) -> Text {
        guard !text.isEmpty else { return Text("") }
        return Self.composeInlineMarkdown(
            text, fontSize: fontSize, isBold: isBold,
            fontWeight: fontWeight,
            baseColor: baseColor, primaryInk: tokens.hudPrimaryInk,
            accentColor: accentColor,
            typography: typography,
            usesDisplayFamily: usesDisplayFamily
        )
    }

    /// Hand-rolled inline markdown renderer.
    ///
    /// Foundation's `AttributedString(markdown:)` refuses `**emphasis**` when the
    /// delimiters sit flush against CJK characters (its CommonMark flanking rules treat
    /// them as punctuation), which left raw `**` in AI output. Scanning for delimiter
    /// pairs directly keeps bold working in Chinese text.
    static func composeInlineMarkdown(
        _ text: String,
        fontSize: CGFloat,
        isBold: Bool = false,
        fontWeight: Font.Weight? = nil,
        baseColor: Color? = nil,
        primaryInk: Color = .primary,
        accentColor: Color,
        typography: NotesEditorTypography? = nil,
        usesDisplayFamily: Bool = false
    ) -> Text {
        let segments = splitInlineSegments(text)
        guard !segments.isEmpty else { return Text("") }
        let resolvedWeight = fontWeight ?? (isBold ? .bold : .regular)

        if #available(macOS 15.0, *) {
            var parts: [Text] = []
            var trailingChar: Character? = nil

            for (idx, segment) in segments.enumerated() {
                switch segment {
                case .code(let str) where PurahInlineCodeClassifier.shouldUseCapsule(for: str):
                    // Insert subtle hair space outside the capsule attribute when adjacent
                    // characters are non-whitespace so neighboring words/CJK glyphs never
                    // touch the 4pt rounded capsule border.
                    if let prev = trailingChar, !prev.isWhitespace {
                        var pad = AttributedString("\u{200A}")
                        pad.swiftUI.font = bodyFont(
                            typography,
                            size: fontSize,
                            weight: resolvedWeight
                        )
                        parts.append(Text(pad))
                    }

                    var run = AttributedString(str)
                    run.inlinePresentationIntent = .code
                    run.swiftUI.font = monoFont(
                        typography,
                        size: fontSize * 0.88,
                        weight: .medium
                    )
                    run.swiftUI.foregroundColor = accentColor
                    parts.append(
                        Text(run)
                            .customAttribute(PurahInlineCodeCapsuleAttribute(tokenIndex: idx))
                    )

                    if idx + 1 < segments.count,
                       let nextFirst = segments[idx + 1].rawText.first,
                       !nextFirst.isWhitespace {
                        var pad = AttributedString("\u{200A}")
                        pad.swiftUI.font = bodyFont(
                            typography,
                            size: fontSize,
                            weight: resolvedWeight
                        )
                        parts.append(Text(pad))
                        trailingChar = "\u{200A}"
                    } else {
                        trailingChar = str.last ?? trailingChar
                    }

                default:
                    let run = attributedRun(
                        for: segment,
                        fontSize: fontSize,
                        weight: resolvedWeight,
                        baseColor: baseColor,
                        primaryInk: primaryInk,
                        accentColor: accentColor,
                        typography: typography,
                        usesDisplayFamily: usesDisplayFamily
                    )
                    parts.append(Text(run))
                    if let last = segment.rawText.last {
                        trailingChar = last
                    }
                }
            }

            guard var combined = parts.first else { return Text("") }
            for part in parts.dropFirst() {
                combined = Text("\(combined)\(part)")
            }
            return combined
        } else {
            var composed = AttributedString()
            for segment in segments {
                composed += attributedRun(
                    for: segment,
                    fontSize: fontSize,
                    weight: resolvedWeight,
                    baseColor: baseColor,
                    primaryInk: primaryInk,
                    accentColor: accentColor,
                    typography: typography,
                    usesDisplayFamily: usesDisplayFamily
                )
            }
            return Text(composed)
        }
    }

    /// Style mapping for one scanned segment.
    ///
    /// Emphasis contrast is carried by weight AND brightness: at 9–11pt a bare `.bold`
    /// barely reads against `.regular`, so plain text dims to 86% and bold stays fully
    /// lit — the luminance step is what makes `**中文**` pop.
    private static func attributedRun(
        for segment: InlineSegment,
        fontSize: CGFloat,
        weight: Font.Weight,
        baseColor: Color?,
        primaryInk: Color = .primary,
        accentColor: Color,
        typography: NotesEditorTypography?,
        usesDisplayFamily: Bool = false
    ) -> AttributedString {
        var run: AttributedString
        switch segment {
        case .plain(let str):
            run = AttributedString(str)
            run.swiftUI.font = familyFont(
                typography,
                size: fontSize,
                weight: weight,
                usesDisplayFamily: usesDisplayFamily
            )
            run.swiftUI.foregroundColor = baseColor ?? primaryInk.opacity(0.86)

        case .bold(let str):
            run = AttributedString(str)
            run.inlinePresentationIntent = .stronglyEmphasized
            run.swiftUI.font = familyFont(
                typography,
                size: fontSize,
                weight: .bold,
                usesDisplayFamily: usesDisplayFamily
            )
            run.swiftUI.foregroundColor = baseColor ?? primaryInk

        case .italic(let str):
            run = AttributedString(str)
            run.inlinePresentationIntent = .emphasized
            run.swiftUI.font = familyFont(
                typography,
                size: fontSize,
                weight: weight,
                italic: true,
                usesDisplayFamily: usesDisplayFamily
            )
            run.swiftUI.foregroundColor = baseColor ?? primaryInk.opacity(0.86)

        case .boldItalic(let str):
            run = AttributedString(str)
            run.inlinePresentationIntent = [.stronglyEmphasized, .emphasized]
            run.swiftUI.font = familyFont(
                typography,
                size: fontSize,
                weight: .bold,
                italic: true,
                usesDisplayFamily: usesDisplayFamily
            )
            run.swiftUI.foregroundColor = baseColor ?? primaryInk

        case .strikethrough(let str):
            run = AttributedString(str)
            run.inlinePresentationIntent = .strikethrough
            run.swiftUI.font = familyFont(
                typography,
                size: fontSize,
                weight: weight,
                usesDisplayFamily: usesDisplayFamily
            )
            let dimmed = (baseColor ?? primaryInk).opacity(0.58)
            run.swiftUI.foregroundColor = dimmed
            run.swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: dimmed)

        case .code(let str):
            run = AttributedString(str)
            run.inlinePresentationIntent = .code
            run.swiftUI.font = monoFont(
                typography,
                size: fontSize * 0.90,
                weight: .medium
            )
            run.swiftUI.foregroundColor = accentColor
            if !PurahInlineCodeClassifier.shouldUseCapsule(for: str) {
                run.swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: accentColor.opacity(0.32))
            }

        case .link(let label, let url, let isCode):
            run = AttributedString(label)
            run.link = url
            run.swiftUI.font = isCode
                ? monoFont(typography, size: fontSize * 0.90, weight: .medium)
                : familyFont(
                    typography,
                    size: fontSize,
                    weight: weight == .regular ? .medium : weight,
                    usesDisplayFamily: usesDisplayFamily
                )
            run.swiftUI.foregroundColor = accentColor
            run.swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: accentColor.opacity(0.55))
        }
        return run
    }

    private static func familyFont(
        _ typography: NotesEditorTypography?,
        size: CGFloat,
        weight: Font.Weight,
        italic: Bool = false,
        usesDisplayFamily: Bool
    ) -> Font {
        usesDisplayFamily
            ? displayFont(typography, size: size, weight: weight, italic: italic)
            : bodyFont(typography, size: size, weight: weight, italic: italic)
    }

    private static func bodyFont(
        _ typography: NotesEditorTypography?,
        size: CGFloat,
        weight: Font.Weight,
        italic: Bool = false
    ) -> Font {
        guard let typography else {
            let font = Font.system(size: size, weight: weight)
            return italic ? font.italic() : font
        }
        let nsFont = typography.bodyFont(
            sizeDelta: size - typography.bodySize,
            weight: nsWeight(weight),
            italic: italic
        )
        let font = Font(nsFont)
        return italic && !nsFont.fontDescriptor.symbolicTraits.contains(.italic)
            ? font.italic()
            : font
    }

    private static func monoFont(
        _ typography: NotesEditorTypography?,
        size: CGFloat,
        weight: Font.Weight
    ) -> Font {
        guard let typography else {
            return .system(size: size, weight: weight, design: .monospaced)
        }
        return Font(typography.monoFont(
            sizeDelta: size - typography.bodySize,
            weight: nsWeight(weight)
        ))
    }

    /// Headings use the theme's display family, matching the live editor's
    /// `headingFont(level:)`. Falling back to the body family here made Sheikah
    /// Slate render a heading in Avenir Next in the preview and Menlo in the
    /// editor.
    private static func displayFont(
        _ typography: NotesEditorTypography?,
        size: CGFloat,
        weight: Font.Weight,
        italic: Bool = false
    ) -> Font {
        guard let typography else {
            let font = Font.system(size: size, weight: weight)
            return italic ? font.italic() : font
        }
        let nsFont = typography.displayFont(size: size, weight: nsWeight(weight), italic: italic)
        let font = Font(nsFont)
        return italic && !nsFont.fontDescriptor.symbolicTraits.contains(.italic)
            ? font.italic()
            : font
    }

    private static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }

    enum InlineSegment: Equatable {
        case plain(String)
        case bold(String)
        case italic(String)
        case boldItalic(String)
        case strikethrough(String)
        case code(String)
        case link(label: String, url: URL, isCode: Bool)

        var rawText: String {
            switch self {
            case .plain(let str), .bold(let str), .italic(let str), .boldItalic(let str), .strikethrough(let str), .code(let str):
                return str
            case .link(let label, _, _):
                return label
            }
        }
    }

    /// Scans `***bold italic***`, `**bold**`, `__bold__`, `~~strikethrough~~`, `*italic*`,
    /// `[label](url)` links, and backtick-code pairs. Unlike Foundation's CommonMark pass
    /// this accepts delimiters flush against CJK characters, which AI answers produce
    /// constantly in Chinese.
    static func splitInlineSegments(_ text: String) -> [InlineSegment] {
        var segments: [InlineSegment] = []
        var current = ""
        var index = text.startIndex

        func flush() {
            if !current.isEmpty { segments.append(.plain(current)); current = "" }
        }

        func isASCIIAlphaNumeric(_ ch: Character) -> Bool {
            ch.isASCII && (ch.isLetter || ch.isNumber)
        }

        while index < text.endIndex {
            let rest = text[index...]

            func closeRange(of token: String, openingLength: Int? = nil) -> Range<String.Index>? {
                let skip = openingLength ?? token.count
                guard let contentStart = rest.index(rest.startIndex, offsetBy: skip, limitedBy: rest.endIndex),
                      contentStart < text.endIndex else {
                    return nil
                }
                return text.range(of: token, range: contentStart..<text.endIndex)
            }

            if rest.hasPrefix("["),
               let mid = closeRange(of: "](", openingLength: 1),
               mid.upperBound < text.endIndex,
               let end = text.range(of: ")", range: mid.upperBound..<text.endIndex) {
                let rawLabel = String(text[rest.index(after: rest.startIndex)..<mid.lowerBound])
                let rawURL = String(text[mid.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !rawLabel.isEmpty,
                   !rawLabel.contains("["),
                   !rawLabel.contains("\n"),
                   let url = URL(string: rawURL),
                   let scheme = url.scheme?.lowercased(),
                   ["http", "https", "mailto"].contains(scheme) {
                    let isCode = rawLabel.count >= 2 && rawLabel.hasPrefix("`") && rawLabel.hasSuffix("`")
                    let cleanLabel = isCode ? String(rawLabel.dropFirst().dropLast()) : rawLabel
                    if !cleanLabel.isEmpty {
                        flush()
                        segments.append(.link(label: cleanLabel, url: url, isCode: isCode))
                        index = end.upperBound
                        continue
                    }
                }
            }
            if rest.hasPrefix("***"),
               let close = closeRange(of: "***") {
                let inner = String(text[rest.index(rest.startIndex, offsetBy: 3)..<close.lowerBound])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    flush()
                    segments.append(.boldItalic(inner))
                    index = close.upperBound
                    continue
                }
            }
            if rest.hasPrefix("**"),
               let close = closeRange(of: "**") {
                let inner = String(text[rest.index(rest.startIndex, offsetBy: 2)..<close.lowerBound])
                // Flanking rule (simplified): emphasis content must not begin or end with
                // whitespace, so "2 * 3" style math stays literal.
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    flush()
                    segments.append(.bold(inner))
                    index = close.upperBound
                    continue
                }
            }
            if rest.hasPrefix("__"),
               let close = closeRange(of: "__") {
                let inner = String(text[rest.index(rest.startIndex, offsetBy: 2)..<close.lowerBound])
                let prevIsASCIIWord = index > text.startIndex && isASCIIAlphaNumeric(text[text.index(before: index)])
                let nextIsASCIIWord = close.upperBound < text.endIndex && isASCIIAlphaNumeric(text[close.upperBound])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" "), !(prevIsASCIIWord && nextIsASCIIWord) {
                    flush()
                    segments.append(.bold(inner))
                    index = close.upperBound
                    continue
                }
            }
            if rest.hasPrefix("~~"),
               let close = closeRange(of: "~~") {
                let inner = String(text[rest.index(rest.startIndex, offsetBy: 2)..<close.lowerBound])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    flush()
                    segments.append(.strikethrough(inner))
                    index = close.upperBound
                    continue
                }
            }
            if rest.hasPrefix("`"),
               let close = closeRange(of: "`") {
                let inner = String(text[rest.index(rest.startIndex, offsetBy: 1)..<close.lowerBound])
                flush()
                segments.append(.code(inner))
                index = close.upperBound
                continue
            }
            if rest.hasPrefix("*"), !rest.hasPrefix("**"),
               let close = closeRange(of: "*") {
                let inner = String(text[rest.index(rest.startIndex, offsetBy: 1)..<close.lowerBound])
                if !inner.isEmpty, !inner.contains("*"),
                   !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    flush()
                    segments.append(.italic(inner))
                    index = close.upperBound
                    continue
                }
            }
            current.append(text[index])
            index = text.index(after: index)
        }
        flush()
        return segments
    }

    private final class CachedMarkdownBlocksBox {
        let markdown: String
        let blocks: [PreviewBlock]

        init(markdown: String, blocks: [PreviewBlock]) {
            self.markdown = markdown
            self.blocks = blocks
        }
    }

    private static let parseBlockCache: NSCache<NSString, CachedMarkdownBlocksBox> = {
        let cache = NSCache<NSString, CachedMarkdownBlocksBox>()
        cache.countLimit = 256
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    static func resetParseBlockCacheForTesting() {
        parseBlockCache.removeAllObjects()
    }

    static func parseBlockCacheKey(for markdown: String) -> NSString {
        let utf8Count = markdown.utf8.count
        if utf8Count <= 512 {
            return markdown as NSString
        }
        var fnv64: UInt64 = 0xcbf29ce484222325
        for byte in markdown.utf8 {
            fnv64 ^= UInt64(byte)
            fnv64 &*= 0x100000001b3
        }
        let prefix = markdown.prefix(24)
        let suffix = markdown.suffix(24)
        return "len:\(utf8Count)|h:\(String(fnv64, radix: 16))|p:\(prefix)|s:\(suffix)" as NSString
    }

    static func parseBlocks(from markdown: String) -> [PreviewBlock] {
        let cacheKey = parseBlockCacheKey(for: markdown)
        if let cached = parseBlockCache.object(forKey: cacheKey), cached.markdown == markdown {
            return cached.blocks
        }
        // Math is rewritten before the block pass, so table cells and headings
        // get the same treatment. The renderer skips fenced and inline code,
        // which is where a stray `$` means a variable, not an equation.
        let lines = LaTeXMathRenderer.render(markdown).components(separatedBy: "\n")
        var blocks: [PreviewBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Fenced code block check
            if trimmed.hasPrefix("```") && !trimmed.dropFirst(3).contains("```") {
                let lang = String(trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces))
                var codeLines: [String] = []
                let startIdx = i
                i += 1
                while i < lines.count {
                    let nextTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.hasPrefix("```") {
                        i += 1 // consume closing fence
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                let code = codeLines.joined(separator: "\n")
                blocks.append(.codeBlock(id: "code_\(startIdx)", language: lang, code: code))
                continue
            }

            // 2. Table block check
            if isTableLine(trimmed) {
                var tableLines: [(index: Int, text: String)] = []
                let tableStart = i
                while i < lines.count && isTableLine(lines[i].trimmingCharacters(in: .whitespaces)) {
                    tableLines.append((index: i, text: lines[i]))
                    i += 1
                }

                if let tableBlock = buildTableBlock(from: tableLines, blockId: "table_\(tableStart)") {
                    blocks.append(tableBlock)
                    continue
                } else {
                    for item in tableLines {
                        let lvl = QuickNotesMarkdownHelper.leadingIndentation(of: item.text).indentLevel
                        let prev = QuickNotesMarkdownHelper.previousSiblingLine(in: lines, before: item.index, indentLevel: lvl)
                        blocks.append(.line(id: "line_\(item.index)", index: item.index, text: item.text, previousSibling: prev))
                    }
                    continue
                }
            }

            // 3. Standalone horizontal rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                blocks.append(.horizontalRule(id: "hr_\(i)"))
                i += 1
                continue
            }

            // 4. Standalone local image (![alt](path))
            if let imageRef = QuickNotesMarkdownHelper.parseStandaloneImage(from: trimmed) {
                blocks.append(.image(id: "img_\(i)", altText: imageRef.altText, path: imageRef.rawPath))
                i += 1
                continue
            }

            // 5. Normal line
            let lvl = QuickNotesMarkdownHelper.leadingIndentation(of: line).indentLevel
            let prev = QuickNotesMarkdownHelper.previousSiblingLine(in: lines, before: i, indentLevel: lvl)
            blocks.append(.line(id: "line_\(i)", index: i, text: line, previousSibling: prev))
            i += 1
        }

        let estimatedCost = max(1, markdown.utf8.count * 2 + blocks.count * 64)
        parseBlockCache.setObject(
            CachedMarkdownBlocksBox(markdown: markdown, blocks: blocks),
            forKey: cacheKey,
            cost: estimatedCost
        )
        return blocks
    }

    private static func isTableLine(_ trimmed: String) -> Bool {
        (trimmed.hasPrefix("|") && trimmed.contains("|")) || (trimmed.contains("|") && trimmed.hasSuffix("|"))
    }

    private static func isSeparatorRow(_ trimmed: String) -> Bool {
        guard trimmed.contains("|") else { return false }
        let cells = splitTableCells(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let c = cell.trimmingCharacters(in: .whitespaces)
            return !c.isEmpty && c.allSatisfy { $0 == "-" || $0 == ":" } && c.contains("-")
        }
    }

    static func splitTableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("|") {
            var backslashCount = 0
            var probe = trimmed.index(before: trimmed.endIndex)
            while probe > trimmed.startIndex {
                probe = trimmed.index(before: probe)
                if trimmed[probe] == "\\" {
                    backslashCount += 1
                } else {
                    break
                }
            }
            if backslashCount % 2 == 0 {
                trimmed.removeLast()
            }
        }
        var cells: [String] = []
        var current = ""
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex {
            let ch = trimmed[idx]
            if ch == "\\" {
                let next = trimmed.index(after: idx)
                if next < trimmed.endIndex, trimmed[next] == "|" {
                    current.append("|")
                    idx = trimmed.index(after: next)
                    continue
                }
            }
            if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                idx = trimmed.index(after: idx)
                continue
            }
            current.append(ch)
            idx = trimmed.index(after: idx)
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseAlignment(from separatorCell: String) -> Alignment {
        let trimmed = separatorCell.trimmingCharacters(in: .whitespaces)
        let startsColon = trimmed.hasPrefix(":")
        let endsColon = trimmed.hasSuffix(":")
        if startsColon && endsColon {
            return .center
        } else if endsColon {
            return .trailing
        } else {
            return .leading
        }
    }

    private static func buildTableBlock(from tableLines: [(index: Int, text: String)], blockId: String) -> PreviewBlock? {
        var sepIdx: Int? = nil
        for (idx, line) in tableLines.enumerated() {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if isSeparatorRow(trimmed) {
                sepIdx = idx
                break
            }
        }

        if let sepIdx = sepIdx {
            let headerLine = sepIdx > 0 ? tableLines[sepIdx - 1].text : ""
            let headers = splitTableCells(headerLine)
            let sepCells = splitTableCells(tableLines[sepIdx].text)
            let alignments = sepCells.map { parseAlignment(from: $0) }

            var rows: [[String]] = []
            for (idx, line) in tableLines.enumerated() {
                if idx < sepIdx - 1 {
                    rows.append(splitTableCells(line.text))
                } else if idx > sepIdx {
                    let trimmed = line.text.trimmingCharacters(in: .whitespaces)
                    if !isSeparatorRow(trimmed) {
                        rows.append(splitTableCells(line.text))
                    }
                }
            }

            let maxCols = max(headers.count, sepCells.count, rows.map(\.count).max() ?? 0)
            guard maxCols > 0 else { return nil }

            var paddedHeaders = headers
            while paddedHeaders.count < maxCols { paddedHeaders.append("") }

            var paddedAlignments = alignments
            while paddedAlignments.count < maxCols { paddedAlignments.append(.leading) }

            let paddedRows = rows.map { row -> [String] in
                var r = row
                while r.count < maxCols { r.append("") }
                return r
            }

            return .table(id: blockId, headers: paddedHeaders, rows: paddedRows, alignments: paddedAlignments)
        } else if tableLines.count >= 2 {
            let headers = splitTableCells(tableLines[0].text)
            let maxCols = max(headers.count, tableLines.map { splitTableCells($0.text).count }.max() ?? 0)
            guard maxCols >= 2 else { return nil }

            var paddedHeaders = headers
            while paddedHeaders.count < maxCols { paddedHeaders.append("") }

            let alignments = (0..<maxCols).map { _ in Alignment.leading }
            let rows = tableLines.dropFirst().map { line -> [String] in
                var r = splitTableCells(line.text)
                while r.count < maxCols { r.append("") }
                return r
            }

            return .table(id: blockId, headers: paddedHeaders, rows: rows, alignments: alignments)
        }

        return nil
    }
}

// MARK: - Inline Code Capsule TextRenderer (Option C)

@available(macOS 15.0, *)
struct PurahInlineCodeCapsuleAttribute: TextAttribute, Hashable {
    let tokenIndex: Int

    init(tokenIndex: Int = 0) {
        self.tokenIndex = tokenIndex
    }
}

@available(macOS 15.0, *)
struct PurahInlineCodeTextRenderer: TextRenderer {
    let fillColor: Color
    let borderColor: Color
    let capsuleRadius: CGFloat

    init(
        fillColor: Color,
        borderColor: Color,
        capsuleRadius: CGFloat = max(2, CGFloat(PurahThemeGeometry().controlRadius - 2))
    ) {
        self.fillColor = fillColor
        self.borderColor = borderColor
        self.capsuleRadius = capsuleRadius
    }

    init(
        isDark: Bool,
        capsuleRadius: CGFloat = max(2, CGFloat(PurahThemeGeometry().controlRadius - 2))
    ) {
        let tokens = PurahSurfaceTokens(
            themePack: BuiltInThemePacks.liquidNative,
            colorScheme: isDark ? .dark : .light
        )
        self.fillColor = tokens.recessedWellFill
        self.borderColor = tokens.cardBorder
        self.capsuleRadius = capsuleRadius
    }

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 1, leading: 3, bottom: 1, trailing: 3)
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {

        // First pass: draw neutral rounded micro-capsules behind short inline code runs.
        for line in layout {
            var activeTokenIndex: Int? = nil
            var activeRect: CGRect? = nil

            func flushCapsule() {
                guard let rect = activeRect, rect.width >= 1 else {
                    activeTokenIndex = nil
                    activeRect = nil
                    return
                }
                let pillRect = rect.insetBy(dx: -2.5, dy: -0.5)
                let path = Path(roundedRect: pillRect, cornerRadius: capsuleRadius, style: .continuous)
                ctx.fill(path, with: .color(fillColor))
                ctx.stroke(path, with: .color(borderColor), lineWidth: 0.75)
                activeTokenIndex = nil
                activeRect = nil
            }

            for run in line {
                if let attr = run[PurahInlineCodeCapsuleAttribute.self] {
                    let runRect = run.typographicBounds.rect
                    if activeTokenIndex == attr.tokenIndex, let existing = activeRect {
                        activeRect = existing.union(runRect)
                    } else {
                        flushCapsule()
                        activeTokenIndex = attr.tokenIndex
                        activeRect = runRect
                    }
                } else {
                    flushCapsule()
                }
            }
            flushCapsule()
        }

        // Second pass: draw text runs on top.
        for line in layout {
            for run in line {
                ctx.draw(run)
            }
        }
    }
}

struct PurahConditionalTextSelectionModifier: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

private struct PurahInlineCodeTextRendererModifier: ViewModifier {
    let isEnabled: Bool
    let isDark: Bool
    let capsuleRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *), isEnabled {
            let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
            content.textRenderer(
                PurahInlineCodeTextRenderer(
                    fillColor: tokens.recessedWellFill,
                    borderColor: tokens.cardBorder,
                    capsuleRadius: capsuleRadius
                )
            )
        } else {
            content
        }
    }
}

// MARK: - Markdown Table & Code Block Views

public struct MarkdownTableView: View {
    public let headers: [String]
    public let rows: [[String]]
    public let alignments: [Alignment]
    public let accentColor: Color
    public let renderCell: (String, CGFloat, Bool, Color?) -> Text

    @State private var containerWidth: CGFloat = 0

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        headers: [String],
        rows: [[String]],
        alignments: [Alignment],
        accentColor: Color,
        renderCell: @escaping (String, CGFloat, Bool, Color?) -> Text
    ) {
        self.headers = headers
        self.rows = rows
        self.alignments = alignments
        self.accentColor = accentColor
        self.renderCell = renderCell
    }

    public static let minColumnWidth: CGFloat = 60.0
    public static let comfortableMinColumnWidth: CGFloat = 96.0
    public static let maxColumnWidth: CGFloat = 240.0

    private static func visibleTextForWidthEstimation(from rawText: String) -> String {
        var output = ""
        var index = rawText.startIndex

        func isASCIIAlphaNumeric(_ ch: Character) -> Bool {
            ch.isASCII && (ch.isLetter || ch.isNumber)
        }

        func closeRange(of token: String, from start: String.Index, openingLength: Int? = nil) -> Range<String.Index>? {
            let skip = openingLength ?? token.count
            guard let contentStart = rawText.index(start, offsetBy: skip, limitedBy: rawText.endIndex),
                  contentStart < rawText.endIndex else {
                return nil
            }
            return rawText.range(of: token, range: contentStart..<rawText.endIndex)
        }

        while index < rawText.endIndex {
            let ch = rawText[index]
            let rest = rawText[index...]

            // Preserve visible character of backslash-escaped punctuation (e.g. \*, \_, \|, \\)
            if ch == "\\" {
                let next = rawText.index(after: index)
                if next < rawText.endIndex {
                    let nextChar = rawText[next]
                    if nextChar.isASCII && nextChar.isPunctuation {
                        output.append(nextChar)
                        index = rawText.index(after: next)
                        continue
                    }
                }
            }

            // Replace [label](url) with visible label so long URLs don't inflate column width
            if ch == "[",
               let mid = closeRange(of: "](", from: index, openingLength: 1),
               mid.upperBound < rawText.endIndex,
               let end = rawText.range(of: ")", range: mid.upperBound..<rawText.endIndex) {
                let rawLabel = String(rawText[rawText.index(after: index)..<mid.lowerBound])
                let rawURL = String(rawText[mid.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !rawLabel.isEmpty,
                   !rawLabel.contains("["),
                   !rawLabel.contains("\n"),
                   !rawURL.isEmpty,
                   !rawURL.contains("\n") {
                    output.append(visibleTextForWidthEstimation(from: rawLabel))
                    index = end.upperBound
                    continue
                }
            }

            // Strip inline code backticks (`code`)
            if ch == "`",
               let close = closeRange(of: "`", from: index) {
                let inner = String(rawText[rawText.index(after: index)..<close.lowerBound])
                output.append(inner)
                index = close.upperBound
                continue
            }

            // Strip bold-italic (***text***)
            if rest.hasPrefix("***"),
               let close = closeRange(of: "***", from: index) {
                let inner = String(rawText[rawText.index(index, offsetBy: 3)..<close.lowerBound])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    output.append(visibleTextForWidthEstimation(from: inner))
                    index = close.upperBound
                    continue
                }
            }

            // Strip bold (**text**)
            if rest.hasPrefix("**"),
               let close = closeRange(of: "**", from: index) {
                let inner = String(rawText[rawText.index(index, offsetBy: 2)..<close.lowerBound])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    output.append(visibleTextForWidthEstimation(from: inner))
                    index = close.upperBound
                    continue
                }
            }

            // Strip underscore bold (__text__)
            if rest.hasPrefix("__"),
               let close = closeRange(of: "__", from: index) {
                let inner = String(rawText[rawText.index(index, offsetBy: 2)..<close.lowerBound])
                let prevIsASCIIWord = index > rawText.startIndex && isASCIIAlphaNumeric(rawText[rawText.index(before: index)])
                let nextIsASCIIWord = close.upperBound < rawText.endIndex && isASCIIAlphaNumeric(rawText[close.upperBound])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" "), !(prevIsASCIIWord && nextIsASCIIWord) {
                    output.append(visibleTextForWidthEstimation(from: inner))
                    index = close.upperBound
                    continue
                }
            }

            // Strip strikethrough (~~text~~)
            if rest.hasPrefix("~~"),
               let close = closeRange(of: "~~", from: index) {
                let inner = String(rawText[rawText.index(index, offsetBy: 2)..<close.lowerBound])
                if !inner.isEmpty, !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    output.append(visibleTextForWidthEstimation(from: inner))
                    index = close.upperBound
                    continue
                }
            }

            // Strip italic (*text*)
            if ch == "*", !rest.hasPrefix("**"),
               let close = closeRange(of: "*", from: index) {
                let inner = String(rawText[rawText.index(after: index)..<close.lowerBound])
                if !inner.isEmpty, !inner.contains("*"), !inner.hasPrefix(" "), !inner.hasSuffix(" ") {
                    output.append(visibleTextForWidthEstimation(from: inner))
                    index = close.upperBound
                    continue
                }
            }

            output.append(ch)
            index = rawText.index(after: index)
        }

        return output
    }

    static func estimatedVisualWidth(of rawText: String) -> CGFloat {
        let visible = visibleTextForWidthEstimation(from: rawText)
        let trimmed = visible.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        var total: CGFloat = 0
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isWide =
                (0x4E00...0x9FFF).contains(v) ||
                (0x3400...0x4DBF).contains(v) ||
                (0x3000...0x30FF).contains(v) ||
                (0xFF00...0xFFEF).contains(v) ||
                (0xAC00...0xD7AF).contains(v)
            total += isWide ? 11.0 : 6.5
        }
        return total + 18.0
    }

    public static func resolveColumnLayout(
        headers: [String],
        rows: [[String]],
        containerWidth: CGFloat
    ) -> (widths: [CGFloat], needsHorizontalScroll: Bool) {
        let colCount = max(1, headers.count, rows.map(\.count).max() ?? 0)
        var natural: [CGFloat] = Array(repeating: minColumnWidth, count: colCount)
        for cIdx in 0..<colCount {
            if cIdx < headers.count {
                let w = estimatedVisualWidth(of: headers[cIdx])
                if w > natural[cIdx] { natural[cIdx] = w }
            }
            for row in rows where cIdx < row.count {
                let w = estimatedVisualWidth(of: row[cIdx])
                if w > natural[cIdx] { natural[cIdx] = w }
            }
            natural[cIdx] = min(max(natural[cIdx], minColumnWidth), maxColumnWidth)
        }

        guard containerWidth > 0 else {
            return (natural, false)
        }

        let dividersWidth = CGFloat(max(colCount - 1, 0)) * 1.0
        let available = max(containerWidth - dividersWidth, 40)
        let naturalContentTotal = natural.reduce(0, +)

        // Case 1: Fits comfortably -> scale proportionally up to available width
        if naturalContentTotal <= available {
            let scale = naturalContentTotal > 0 ? (available / naturalContentTotal) : 1.0
            var widths: [CGFloat] = []
            widths.reserveCapacity(colCount)
            var runningSum: CGFloat = 0
            for i in 0..<colCount {
                let w = (i == colCount - 1) ? max(0, available - runningSum) : (natural[i] * scale)
                widths.append(w)
                runningSum += w
            }
            return (widths, false)
        }

        // Case 2: Wrap-first bounded column solver
        let floors = natural.map { min($0, comfortableMinColumnWidth) }
        let floorSum = floors.reduce(0, +)

        if floorSum <= available {
            let extra = available - floorSum
            let excesses = zip(natural, floors).map { max(0, $0 - $1) }
            let totalExcess = excesses.reduce(0, +)

            var widths: [CGFloat] = []
            widths.reserveCapacity(colCount)
            var runningSum: CGFloat = 0
            for i in 0..<colCount {
                let w: CGFloat
                if i == colCount - 1 {
                    w = max(0, available - runningSum)
                } else if totalExcess > 0 {
                    w = floors[i] + extra * (excesses[i] / totalExcess)
                } else {
                    w = floors[i] + extra / CGFloat(colCount)
                }
                widths.append(w)
                runningSum += w
            }
            return (widths, false)
        }

        // Too many columns to fit comfortable floors -> horizontal scroll with bounded column widths
        return (natural, true)
    }

    private var resolvedColumnLayout: (widths: [CGFloat], needsHorizontalScroll: Bool) {
        Self.resolveColumnLayout(headers: headers, rows: rows, containerWidth: containerWidth)
    }

    private static func textAlignment(for alignment: Alignment) -> TextAlignment {
        switch alignment {
        case .center:
            return .center
        case .trailing:
            return .trailing
        default:
            return .leading
        }
    }

    @ViewBuilder
    private func tableCell(
        text: String,
        fontSize: CGFloat,
        isBold: Bool,
        color: Color?,
        verticalPadding: CGFloat,
        alignment: Alignment,
        colWidth: CGFloat
    ) -> some View {
        let innerTextWidth = containerWidth > 0 ? max(16, colWidth - 12) : nil
        renderCell(text, fontSize, isBold, color)
            .multilineTextAlignment(Self.textAlignment(for: alignment))
            .lineLimit(nil)
            .frame(width: innerTextWidth, alignment: alignment)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
            .padding(.vertical, verticalPadding)
            .frame(
                width: containerWidth > 0 ? colWidth : nil,
                alignment: alignment
            )
            .frame(maxWidth: containerWidth > 0 ? nil : .infinity, alignment: alignment)
    }

    @ViewBuilder
    private func tableGridContent(columnWidths: [CGFloat]) -> some View {
        let colCount = max(1, headers.count, rows.map(\.count).max() ?? 0)

        VStack(spacing: 0) {
            // Header Row
            HStack(spacing: 0) {
                ForEach(0..<colCount, id: \.self) { cIdx in
                    let headerText = cIdx < headers.count ? headers[cIdx] : ""
                    let alignment = cIdx < alignments.count ? alignments[cIdx] : .leading
                    let colWidth = cIdx < columnWidths.count ? columnWidths[cIdx] : Self.minColumnWidth
                    tableCell(
                        text: headerText,
                        fontSize: 10.5,
                        isBold: true,
                        color: accentColor,
                        verticalPadding: 4.5,
                        alignment: alignment,
                        colWidth: colWidth
                    )

                    if cIdx < colCount - 1 {
                        Rectangle()
                            .fill(palette.borderColor.opacity(0.25))
                            .frame(width: 1)
                            .frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(accentColor.opacity(0.14))

            // 1px Horizontal Divider
            Rectangle()
                .fill(palette.borderColor.opacity(0.25))
                .frame(height: 1)

            // Data Rows
            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                HStack(spacing: 0) {
                    ForEach(0..<colCount, id: \.self) { cIdx in
                        let cellText = cIdx < row.count ? row[cIdx] : ""
                        let alignment = cIdx < alignments.count ? alignments[cIdx] : .leading
                        let colWidth = cIdx < columnWidths.count ? columnWidths[cIdx] : Self.minColumnWidth
                        tableCell(
                            text: cellText,
                            fontSize: 10.0,
                            isBold: false,
                            color: nil,
                            verticalPadding: 4,
                            alignment: alignment,
                            colWidth: colWidth
                        )

                        if cIdx < colCount - 1 {
                            Rectangle()
                                .fill(palette.borderColor.opacity(0.25))
                                .frame(width: 1)
                                .frame(minHeight: 0, idealHeight: 0, maxHeight: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    rIdx % 2 == 0
                        ? tokens.recessedWellFill.opacity(0.32)
                        : tokens.recessedWellFill.opacity(0.62)
                )

                if rIdx < rows.count - 1 {
                    Rectangle()
                        .fill(palette.borderColor.opacity(0.25))
                        .frame(height: 1)
                }
            }
        }
    }

    public var body: some View {
        let layout = resolvedColumnLayout

        Group {
            if layout.needsHorizontalScroll {
                ScrollView(.horizontal, showsIndicators: true) {
                    tableGridContent(columnWidths: layout.widths)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                tableGridContent(columnWidths: layout.widths)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        containerWidth = geo.size.width
                    }
                    .onChange(of: geo.size.width) { _, newWidth in
                        containerWidth = newWidth
                    }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .stroke(accentColor.opacity(0.30), lineWidth: 1)
        )
        .padding(.vertical, 2)
    }
}

@MainActor
private enum MarkdownCodeHighlightCache {
    private final class Entry {
        let code: String
        let attributed: AttributedString

        init(code: String, attributed: AttributedString) {
            self.code = code
            self.attributed = attributed
        }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.countLimit = 96
        return c
    }()

    static func lookup(
        isDark: Bool,
        themePackId: String,
        language: String,
        code: String
    ) -> AttributedString? {
        let key = cacheKey(isDark: isDark, themePackId: themePackId, language: language, code: code)
        guard let entry = cache.object(forKey: key), entry.code == code else {
            return nil
        }
        return entry.attributed
    }

    static func store(
        _ attributed: AttributedString,
        isDark: Bool,
        themePackId: String,
        language: String,
        code: String
    ) {
        let key = cacheKey(isDark: isDark, themePackId: themePackId, language: language, code: code)
        cache.setObject(Entry(code: code, attributed: attributed), forKey: key)
    }

    private static func cacheKey(
        isDark: Bool,
        themePackId: String,
        language: String,
        code: String
    ) -> NSString {
        "\(isDark)|\(themePackId)|\(language)|\(code.hashValue)|\(code.count)" as NSString
    }
}

public struct MarkdownCodeBlockView: View {
    public let language: String
    public let code: String
    public let accentColor: Color
    @State private var isCopied: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    public init(language: String, code: String, accentColor: Color) {
        self.language = language
        self.code = code
        self.accentColor = accentColor
    }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private func highlightedCode() -> AttributedString {
        let isDark = tokens.isDark
        let themePackId = ThemeManager.shared.activeThemePackId
        if let cached = MarkdownCodeHighlightCache.lookup(
            isDark: isDark,
            themePackId: themePackId,
            language: language,
            code: code
        ) {
            return cached
        }

        let typography = NotesEditorTypography.resolve(
            tokens: tokens,
            overrideFontFamily: nil,
            bodySize: 11.0
        )
        let ink = NotesEditorInk(
            primary: NSColor(tokens.hudPrimaryInk),
            secondary: NSColor(tokens.hudSecondaryInk)
        )
        let highlighted = QuickNotesMarkdownHelper.highlightedCode(
            code,
            typography: typography,
            ink: ink,
            isDark: isDark
        )

        var result = AttributedString()
        let fullRange = NSRange(location: 0, length: highlighted.length)
        highlighted.enumerateAttributes(in: fullRange, options: []) { attributes, range, _ in
            let substring = (highlighted.string as NSString).substring(with: range)
            var run = AttributedString(substring)
            if let font = attributes[.font] as? NSFont {
                var swiftUIFont = Font(font)
                if (attributes[.obliqueness] as? CGFloat ?? 0) > 0,
                   !font.fontDescriptor.symbolicTraits.contains(.italic) {
                    swiftUIFont = swiftUIFont.italic()
                }
                run.swiftUI.font = swiftUIFont
            }
            if let color = attributes[.foregroundColor] as? NSColor {
                run.swiftUI.foregroundColor = Color(nsColor: color)
            }
            result += run
        }
        MarkdownCodeHighlightCache.store(
            result,
            isDark: isDark,
            themePackId: themePackId,
            language: language,
            code: code
        )
        return result
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top Bar
            let effectiveAccent = accentColor.adaptiveInk(for: tokens.colorScheme)
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "curlybraces")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(effectiveAccent.opacity(0.85))
                    Text(language.isEmpty ? "code" : language)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(effectiveAccent.opacity(0.85))
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    withAnimation(PurahMotionPolicy.confirm) {
                        isCopied = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        withAnimation {
                            isCopied = false
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 8))
                        Text(isCopied ? "notes.copied".localized : "notes.copy".localized)
                            .font(tokens.displayFont(size: 8, weight: .medium))
                            .tracking(tokens.titleTracking)
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(tokens.controlElevatedFill)
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .foregroundColor(isCopied ? tokens.successAccent : tokens.hudSecondaryInk)
                }
                .buttonStyle(.plain)
                .help("notes.copy".localized)
                .accessibilityLabel("notes.copy".localized)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(effectiveAccent.opacity(tokens.isDark ? 0.12 : 0.08))

            // Body
            ScrollView(.horizontal, showsIndicators: false) {
                Text(highlightedCode())
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(tokens.recessedWellFill)
        }
        .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .stroke(accentColor.adaptiveInk(for: colorScheme).opacity(colorScheme == .dark ? 0.25 : 0.18), lineWidth: 1)
        )
        .padding(.vertical, 2)
    }
}

@MainActor
private enum MarkdownLocalImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 48
        return c
    }()

    static func image(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let loaded = NSImage(contentsOf: url) else {
            return nil
        }
        cache.setObject(loaded, forKey: key)
        return loaded
    }
}

/// Renders a local note image (`![alt](path)`) inline inside `InteractiveMarkdownPreviewView`,
/// resolving relative paths strictly within `assetsDirectory` and falling back gracefully
/// when the file is missing or fails safe-path validation.
public struct MarkdownLocalImageView: View {
    public let altText: String
    public let rawPath: String
    public let assetsDirectory: URL
    public let accentColor: Color

    @Environment(\.colorScheme) private var colorScheme

    public init(
        altText: String,
        rawPath: String,
        assetsDirectory: URL,
        accentColor: Color
    ) {
        self.altText = altText
        self.rawPath = rawPath
        self.assetsDirectory = assetsDirectory
        self.accentColor = accentColor
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var resolvedImage: NSImage? {
        guard let url = QuickNotesMarkdownHelper.resolveSafeLocalImageURL(
            rawPath: rawPath,
            assetsDirectory: assetsDirectory
        ) else {
            return nil
        }
        return MarkdownLocalImageCache.image(for: url)
    }

    public var fallbackDisplayText: String {
        let trimmedAlt = altText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedAlt.isEmpty {
            return rawPath
        }
        return trimmedAlt
    }

    public var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        if let nsImage = resolvedImage {
            VStack(alignment: .leading, spacing: 4) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 280, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1)
                    )
                    .accessibilityLabel(fallbackDisplayText)

                let trimmedAlt = altText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedAlt.isEmpty && trimmedAlt != "Image" {
                    Text(trimmedAlt)
                        .font(tokens.bodyFont(size: 9.5, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 2)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "photo")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(accentColor.adaptiveInk(for: colorScheme).opacity(0.8))
                Text(fallbackDisplayText)
                    .font(tokens.monoFont(size: 9.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.recessedWellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(tokens.cardBorder, lineWidth: 0.8)
            )
            .padding(.vertical, 2)
            .accessibilityLabel(fallbackDisplayText)
        }
    }
}

// MARK: - Quick Notes Markdown Block Models & Helper

public extension QuickNotesMarkdownHelper {
    /// Produces a compact inline-formatted `AttributedString` and its exact plain character
    /// string for tight surfaces like AI stepped chip cards. Strips Markdown block prefixes
    /// (`# `, `- [ ] ` -> `☐ `, `- [x] ` -> `☑ `, `- ` -> `• `, fenced code delimiters) while
    /// preserving inline emphasis (`***bold italic***`, `**bold**`, `__bold__`, `*italic*`,
    /// `` `code` ``, `~~strikethrough~~`).
    @MainActor
    static func inlinePreviewAttributedString(
        from markdown: String,
        fontSize: CGFloat,
        ink: Color,
        accentColor: Color
    ) -> (attributed: AttributedString, plainText: String) {
        guard !markdown.isEmpty else {
            return (AttributedString(), "")
        }
        let lines = LaTeXMathRenderer.render(markdown).components(separatedBy: "\n")
        var result = AttributedString()
        var inCodeFence = false
        var hasEmittedLine = false

        func appendNewlineIfNeeded() {
            if hasEmittedLine {
                var nl = AttributedString("\n")
                nl.swiftUI.font = .system(size: fontSize)
                result += nl
            }
            hasEmittedLine = true
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") && !trimmed.dropFirst(3).contains("```") {
                inCodeFence.toggle()
                continue
            }

            if inCodeFence {
                appendNewlineIfNeeded()
                var codeRun = AttributedString(line)
                codeRun.swiftUI.font = .system(size: fontSize * 0.92, weight: .medium, design: .monospaced)
                codeRun.swiftUI.foregroundColor = accentColor
                result += codeRun
                continue
            }

            if InteractiveMarkdownPreviewView.isHorizontalRule(trimmed) {
                appendNewlineIfNeeded()
                var hrRun = AttributedString("———")
                hrRun.swiftUI.font = .system(size: fontSize)
                hrRun.swiftUI.foregroundColor = ink.opacity(0.45)
                result += hrRun
                continue
            }

            if let imageRef = parseStandaloneImage(from: trimmed) {
                appendNewlineIfNeeded()
                let label = imageRef.altText.isEmpty ? imageRef.rawPath : imageRef.altText
                var imgRun = AttributedString("[\(label)]")
                imgRun.swiftUI.font = .system(size: fontSize * 0.92, weight: .medium)
                imgRun.swiftUI.foregroundColor = accentColor
                result += imgRun
                continue
            }

            var isHeading = false
            var prefixText = ""
            var content = line

            if let heading = InteractiveMarkdownPreviewView.parseHeading(trimmed) {
                isHeading = true
                content = heading.content
            } else if trimmed.hasPrefix(">") {
                content = String(trimmed.drop(while: { $0 == ">" || $0.isWhitespace }))
                prefixText = "▎ "
            } else if let parsed = parseListLine(line) {
                switch parsed.kind {
                case .checklist(_, let isChecked):
                    prefixText = isChecked ? "☑ " : "☐ "
                    content = parsed.content
                case .unordered where parsed.hasTrailingSpace:
                    prefixText = "• "
                    content = parsed.content
                case .ordered where parsed.hasTrailingSpace:
                    prefixText = "\(parsed.rawMarker) "
                    content = parsed.content
                default:
                    break
                }
            }

            appendNewlineIfNeeded()

            if !prefixText.isEmpty {
                var prefixRun = AttributedString(prefixText)
                prefixRun.swiftUI.font = .system(size: fontSize, weight: .semibold)
                prefixRun.swiftUI.foregroundColor = accentColor
                result += prefixRun
            }

            let segments = InteractiveMarkdownPreviewView.splitInlineSegments(content)
            for segment in segments {
                var run: AttributedString
                switch segment {
                case .plain(let str):
                    run = AttributedString(str)
                    run.swiftUI.font = .system(size: fontSize, weight: isHeading ? .semibold : .regular)
                    run.swiftUI.foregroundColor = ink
                case .bold(let str):
                    run = AttributedString(str)
                    run.swiftUI.font = .system(size: fontSize, weight: .bold)
                    run.swiftUI.foregroundColor = ink
                case .italic(let str):
                    run = AttributedString(str)
                    run.swiftUI.font = Font.system(size: fontSize, weight: isHeading ? .semibold : .regular).italic()
                    run.swiftUI.foregroundColor = ink
                case .boldItalic(let str):
                    run = AttributedString(str)
                    run.swiftUI.font = Font.system(size: fontSize, weight: .bold).italic()
                    run.swiftUI.foregroundColor = ink
                case .strikethrough(let str):
                    run = AttributedString(str)
                    run.swiftUI.font = .system(size: fontSize, weight: isHeading ? .semibold : .regular)
                    let dimmed = ink.opacity(0.55)
                    run.swiftUI.foregroundColor = dimmed
                    run.swiftUI.strikethroughStyle = Text.LineStyle(pattern: .solid, color: dimmed)
                case .code(let str):
                    run = AttributedString(str)
                    run.swiftUI.font = .system(size: fontSize * 0.92, weight: .medium, design: .monospaced)
                    run.swiftUI.foregroundColor = accentColor
                case .link(let label, _, let isCode):
                    run = AttributedString(label)
                    run.swiftUI.font = isCode
                        ? .system(size: fontSize * 0.92, weight: .medium, design: .monospaced)
                        : .system(size: fontSize, weight: .medium)
                    run.swiftUI.foregroundColor = accentColor
                }
                result += run
            }
        }

        return (result, String(result.characters))
    }
}

// MARK: - Quick Note Drawer View

public struct QuickNoteDrawerView: View {
    @Bindable public var state: NotesPluginState
    public let store: PurahWorkspaceStore

    @State private var isCopied: Bool = false
    @State private var isExported: Bool = false
    @State private var isShowingTips: Bool = false
    @State private var selectedAllNotesResultIndex: Int = 0
    @Environment(\.colorScheme) private var colorScheme

    private var activeTextView: PurahNotesNSTextView? {
        state.activeTextView
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var noteColor: Color {
        palette.podInkColor(for: "notes", colorScheme: colorScheme)
    }

    private var currentText: String {
        state.currentDocument?.content ?? state.noteContent.text
    }

    private var editorTypography: NotesEditorTypography {
        NotesEditorTypography.resolve(
            tokens: tokens,
            overrideFontFamily: state.editorFontFamily,
            bodySize: CGFloat(state.editorFontSize)
        )
    }

    public init(state: NotesPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "notes") as? QuickNotesPlugin)?.state ?? NotesPluginState()
        self.init(state: pluginState, store: store)
    }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    public var body: some View {
        VStack(alignment: .leading, spacing: PurahItemRhythm.sectionGap) {
            // The header row that used to sit here — folder, note, new, find,
            // assistant, star — now lives in the drawer header itself, so the
            // note gets the whole card.
            if state.isFinding {
                findBar
                if state.findScope == .all {
                    allNotesResults
                }
            }

            // 2. Single Continuous Native NSTextView Live Markdown Document Canvas
            documentCanvasView

            // 3. Bottom status bar & actions
            bottomStatusBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(keyboardShortcutsOverlay)
        .onChange(of: state.isFinding) { _, isFinding in
            state.findIndex = 0
            if isFinding && state.findScope == .current { selectCurrentMatch() }
        }
        .onChange(of: state.selectedNoteId) { _, _ in
            activeTextView?.assetsDirectoryOverride = state.activeAssetsDirectory
        }
        .onDisappear {
            state.findFocusNonce = 0
            state.saveIfDirty()
        }
    }

    // MARK: - Cross-note results (the ".all" half of the find bar)
    private var allNotesResults: some View {
        let matches = Array(state.searchNotes(query: state.findQuery).prefix(8))
        let clampedSelection = matches.isEmpty ? 0 : min(max(selectedAllNotesResultIndex, 0), matches.count - 1)
        return Group {
            if !state.findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // A capped result list in a transient overlay: it can overflow
                // a short drawer, so it scrolls cleanly and highlights the
                // keyboard-selected destination note.
                PurahScrollableBody {
                    VStack(alignment: .leading, spacing: PurahItemRhythm.rowGap) {
                        if matches.isEmpty {
                            Text("notes.noMatches".localized)
                                .font(tokens.bodyFont(size: 9, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                        } else {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { idx, doc in
                                let isHighlighted = idx == clampedSelection
                                let snippet: String? = {
                                    guard !doc.title.localizedCaseInsensitiveContains(state.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                                        return nil
                                    }
                                    return NoteSearch.contextSnippet(for: state.findQuery, in: doc.content, maxLength: 56)
                                }()
                                Button {
                                    openMatchedNoteFromSearch(doc)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Image(systemName: doc.isFavorite ? "star.fill" : "doc.text")
                                                .font(.system(size: 8.5))
                                                .foregroundColor(doc.isFavorite ? tokens.warningAccent : noteColor)
                                            Text(doc.title)
                                                .font(tokens.displayFont(size: 9.5, weight: .semibold))
                                                .tracking(tokens.titleTracking)
                                                .foregroundColor(tokens.hudPrimaryInk)
                                                .lineLimit(1)
                                            Spacer()
                                            if let tag = state.tag(named: doc.tag) {
                                                let tagTint = Color.readableTagTint(hex: tag.colorHex)
                                                HStack(spacing: 3) {
                                                    Circle()
                                                        .fill(tagTint)
                                                        .frame(width: 5, height: 5)
                                                    Text(tag.name)
                                                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                                        .foregroundColor(tagTint)
                                                }
                                            }
                                        }
                                        if let snippet {
                                            Text(snippet)
                                                .font(tokens.monoFont(size: 8, weight: .regular))
                                                .foregroundColor(tokens.hudSecondaryInk)
                                                .lineLimit(1)
                                                .padding(.leading, 13.5)
                                        }
                                    }
                                    .padding(.horizontal, PurahItemRhythm.rowHorizontalInset)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .fill(isHighlighted ? noteColor.opacity(0.16) : tokens.hudPrimaryInk.opacity(0.035))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .stroke(isHighlighted ? noteColor.opacity(0.45) : Color.clear, lineWidth: 0.7)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxHeight: 112)
            }
        }
        .transition(.opacity)
    }

    private func openMatchedNoteFromSearch(_ doc: NoteDocument) {
        let queryToHighlight = state.findQuery
        state.saveIfDirty()
        state.selectedNoteId = doc.id
        state.save()
        withAnimation(PurahMotionPolicy.confirm) {
            closeFindBar()
        }
        store.triggerControlHaptic(.alignment)
        DispatchQueue.main.async {
            guard let textView = state.activeTextView else { return }
            let firstMatches = NoteSearch.ranges(of: queryToHighlight, in: textView.string)
            if let first = firstMatches.first {
                textView.setSelectedRange(first)
                textView.scrollRangeToVisible(first)
            }
            textView.window?.makeFirstResponder(textView)
        }
    }

    // MARK: - Find & Replace
    private var findBar: some View {
        let ranges = findRanges
        let allMatches = state.findScope == .all ? state.searchNotes(query: state.findQuery) : []
        let matchCount = state.findScope == .current ? ranges.count : allMatches.count
        return NotesFindBarView(
            query: $state.findQuery,
            replacement: $state.replaceQuery,
            showsReplace: $state.showsReplace,
            scope: state.findScope,
            onScopeChange: { scope in
                withAnimation(PurahMotionPolicy.tabSwitch) { state.findScope = scope }
                state.findIndex = 0
                selectedAllNotesResultIndex = 0
                if scope == .current { selectCurrentMatch() }
            },
            matchCount: matchCount,
            currentMatch: ranges.isEmpty ? 0 : min(state.findIndex, ranges.count - 1) + 1,
            focusTrigger: state.findFocusNonce,
            accentColor: noteColor,
            onPrevious: { stepFind(-1) },
            onNext: { stepFind(1) },
            onReplace: { replaceCurrentMatch() },
            onReplaceAll: { replaceAllMatches() },
            onClose: { closeFindBar() },
            onSubmitQuery: {
                if state.findScope == .current {
                    stepFind(1)
                } else {
                    let visible = Array(state.searchNotes(query: state.findQuery).prefix(8))
                    let idx = min(max(selectedAllNotesResultIndex, 0), max(0, visible.count - 1))
                    if visible.indices.contains(idx) {
                        openMatchedNoteFromSearch(visible[idx])
                    }
                }
            },
            onMoveResultSelection: { delta in
                let visibleCount = min(8, state.searchNotes(query: state.findQuery).count)
                guard visibleCount > 0 else {
                    selectedAllNotesResultIndex = 0
                    return
                }
                selectedAllNotesResultIndex = min(max(selectedAllNotesResultIndex + delta, 0), visibleCount - 1)
            }
        )
        .onChange(of: state.findQuery) { _, _ in
            state.findIndex = 0
            selectedAllNotesResultIndex = 0
            if state.findScope == .current { selectCurrentMatch() }
        }
        .transition(.opacity)
    }

    private var findableText: String {
        activeTextView?.string ?? currentText
    }

    private var findRanges: [NSRange] {
        NoteSearch.ranges(of: state.findQuery, in: findableText)
    }

    private func selectCurrentMatch() {
        let ranges = findRanges
        guard ranges.indices.contains(state.findIndex) else { return }
        selectMatch(ranges[state.findIndex])
    }

    private func selectMatch(_ range: NSRange) {
        activeTextView?.setSelectedRange(range)
        activeTextView?.scrollRangeToVisible(range)
    }

    private func stepFind(_ delta: Int) {
        let ranges = findRanges
        guard !ranges.isEmpty else { return }
        state.findIndex = (state.findIndex + delta + ranges.count) % ranges.count
        selectMatch(ranges[state.findIndex])
    }

    private func replaceCurrentMatch() {
        let ranges = findRanges
        guard ranges.indices.contains(state.findIndex), let textView = activeTextView else { return }
        let range = ranges[state.findIndex]
        guard textView.shouldChangeText(in: range, replacementString: state.replaceQuery) else { return }
        textView.textStorage?.replaceCharacters(in: range, with: state.replaceQuery)
        textView.didChangeText()

        // Keep going from where the replacement ended, wrapping to the top.
        let caret = range.location + (state.replaceQuery as NSString).length
        let updated = NoteSearch.ranges(of: state.findQuery, in: textView.string)
        state.findIndex = updated.firstIndex(where: { $0.location >= caret }) ?? 0
        if updated.indices.contains(state.findIndex) {
            selectMatch(updated[state.findIndex])
        }
    }

    private func replaceAllMatches() {
        guard let textView = activeTextView else { return }
        let ranges = NoteSearch.ranges(of: state.findQuery, in: textView.string)
        guard !ranges.isEmpty else { return }
        // One whole-document edit, so ⌘Z puts the note back in a single step.
        let whole = NSRange(location: 0, length: (textView.string as NSString).length)
        let updated = NoteSearch.replacingAll(in: textView.string, ranges: ranges, with: state.replaceQuery)
        guard textView.shouldChangeText(in: whole, replacementString: updated) else { return }
        textView.textStorage?.replaceCharacters(in: whole, with: updated)
        textView.didChangeText()
        state.findIndex = 0
        store.triggerControlHaptic(.alignment)
    }

    private func closeFindBar() {
        state.isFinding = false
        state.findIndex = 0
        state.findFocusNonce = 0
    }

    private func openFind(scope: NoteFindScope, revealReplace: Bool = false) {
        if let textView = activeTextView {
            let sel = textView.selectedRange()
            let nsText = textView.string as NSString
            if sel.location != NSNotFound, sel.length > 0, sel.length <= 120,
               sel.location + sel.length <= nsText.length {
                let candidate = nsText.substring(with: sel).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty && !candidate.contains(where: \.isNewline) {
                    state.findQuery = candidate
                }
            }
        }
        withAnimation(PurahMotionPolicy.confirm) {
            state.findScope = scope
            if revealReplace && scope == .current {
                state.showsReplace = true
            }
            state.isFinding = true
        }
        state.findIndex = 0
        selectedAllNotesResultIndex = 0
        state.findFocusNonce &+= 1
        if scope == .current { selectCurrentMatch() }
        store.triggerControlHaptic(.alignment)
    }

    private func useSelectionForFind() {
        guard let textView = activeTextView else { return }
        let sel = textView.selectedRange()
        let nsText = textView.string as NSString
        guard sel.location != NSNotFound, sel.length > 0, sel.location + sel.length <= nsText.length else {
            openFind(scope: .current)
            return
        }
        let candidate = nsText.substring(with: sel).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }
        state.findQuery = candidate
        state.findIndex = 0
        store.triggerControlHaptic(.alignment)
    }

    private func createOrFocusQuickNote() {
        _ = state.captureQuickNote()
        activeTextView?.window?.makeFirstResponder(activeTextView)
        store.triggerControlHaptic(.alignment)
    }

    /// What an AI action writes in place of `source`, and where the caret sits
    /// inside it, so the answer ends up selected.
    nonisolated static func noteAIEdit(_ answer: String, transform: Bool, source: String) -> (text: String, caret: Int) {
        transform ? (answer, 0) : (source + "\n\n" + answer, (source as NSString).length + 2)
    }

    // MARK: - Native Live Markdown Canvas
    private var documentCanvasView: some View {
        ZStack(alignment: .topLeading) {
            NotesMarkdownEditorView(
                text: currentText,
                accentColor: noteColor,
                onTextChange: { newText in
                    updateNoteText(newText)
                },
                typography: editorTypography,
                store: store,
                notesState: state,
                onTextViewCreated: { textView in
                    textView.assetsDirectoryOverride = state.activeAssetsDirectory
                    state.activeTextView = textView
                    textView.onFindRequested = { openFind(scope: .current) }
                    textView.onFindAllRequested = { openFind(scope: .all) }
                    textView.onFindAndReplaceRequested = { openFind(scope: .current, revealReplace: true) }
                    textView.onFindNextRequested = { stepFind(1) }
                    textView.onFindPreviousRequested = { stepFind(-1) }
                    textView.onUseSelectionForFindRequested = { useSelectionForFind() }
                    textView.onNewNoteRequested = { createOrFocusQuickNote() }
                }
            )

            if currentText.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "pencil.line")
                        .font(.system(size: 10))
                        .foregroundColor(noteColor.opacity(0.7))
                    Text("notes.empty".localized)
                        .font(tokens.displayFont(size: 11, weight: .regular))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.45))
                }
                // The editor's text container starts at the same 8pt inset, so
                // the caret was landing on the pencil. Clear it by a caret's
                // width instead of drawing on top of it.
                .padding(.leading, PurahItemRhythm.contentInset + 6)
                .padding(.trailing, PurahItemRhythm.contentInset)
                .padding(.vertical, 10)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func updateNoteText(_ newText: String) {
        if let doc = state.currentDocument {
            state.updateNoteContent(id: doc.id, content: newText)
        } else {
            state.updateText(newText)
        }
    }

    // MARK: - Keyboard Shortcuts
    private var keyboardShortcutsOverlay: some View {
        Group {
            Button("") { wrapSelection(prefix: "**", suffix: "**") }
                .keyboardShortcut("b", modifiers: .command)
            Button("") { wrapSelection(prefix: "*", suffix: "*") }
                .keyboardShortcut("i", modifiers: .command)
            Button("") { wrapSelection(prefix: "`", suffix: "`") }
                .keyboardShortcut("k", modifiers: .command)
            Button("") { wrapSelection(prefix: "~~", suffix: "~~") }
                .keyboardShortcut("x", modifiers: [.command, .shift])
            Button("") { createOrFocusQuickNote() }
                .keyboardShortcut("n", modifiers: .command)
            Button("") {
                if state.selectAdjacentNote(delta: -1) != nil {
                    store.triggerControlHaptic(.alignment)
                }
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("") {
                if state.selectAdjacentNote(delta: 1) != nil {
                    store.triggerControlHaptic(.alignment)
                }
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            // The editor claims ⌘F itself (see `NotesMarkdownEditorView`); these
            // cover the drawer when focus is on a toolbar control instead, and
            // give "all notes" and find-next the shortcuts they need.
            Button("") { openFind(scope: .current) }
                .keyboardShortcut("f", modifiers: .command)
            Button("") { openFind(scope: .all) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("") { openFind(scope: .current, revealReplace: true) }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("") { stepFind(1) }
                .keyboardShortcut("g", modifiers: .command)
            Button("") { stepFind(-1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
    }

    private func wrapSelection(prefix: String, suffix: String) {
        if let textView = activeTextView {
            textView.wrapSelectedText(prefix: prefix, suffix: suffix)
        } else {
            let snippet = "\(prefix)\(suffix)"
            let text = currentText
            let updated = text.isEmpty ? snippet : "\(text)\n\(snippet)"
            updateNoteText(updated)
            state.save()
            store.triggerControlHaptic(.alignment)
        }
    }

    // MARK: - Bottom Status Bar
    private var bottomStatusBar: some View {
        let checklist = NoteText.checklistCounts(in: currentText)
        return HStack(spacing: 6) {
            // The count used to sit on the right, after the action buttons,
            // which is where the eye looks last. It belongs with the other
            // fact about the note on screen.
            Text("\(NoteText.wordCount(in: currentText))w · \(currentText.count)c")
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundColor(noteColor.opacity(0.9))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if checklist.total > 0 {
                HStack(spacing: 2.5) {
                    Image(systemName: checklist.completed == checklist.total ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 7.5, weight: .semibold))
                    Text("\(checklist.completed)/\(checklist.total)")
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                }
                .foregroundColor(checklist.completed == checklist.total ? tokens.successAccent : noteColor.opacity(0.9))
                .fixedSize(horizontal: true, vertical: false)
                .help(DailyPodsUXCopy.format("notes.checklistProgressHelp", fallback: "%d of %d tasks completed (⌘Return to toggle)", checklist.completed, checklist.total))
            }

            HStack(spacing: 4) {
                if let noteAIHint = state.noteAIHint {
                    Text(noteAIHint)
                        .font(tokens.bodyFont(size: 8, weight: .regular))
                        .foregroundColor(tokens.warningAccent.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    if let externalURL = state.externalFolderURL {
                        HStack(spacing: 2.5) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 7.5))
                            Text(externalURL.lastPathComponent)
                                .font(tokens.monoFont(size: 7.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(noteColor.opacity(0.85))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(noteColor.opacity(0.12))
                        .clipShape(Capsule())
                        .help(externalURL.path)
                    } else {
                        Circle()
                            .fill(state.isDirty ? tokens.warningAccent : noteColor.opacity(0.85))
                            .frame(width: 4.5, height: 4.5)
                    }
                    if state.isDirty {
                        Text(DailyPodsUXCopy.text("notes.savingStatus", fallback: "Saving…"))
                            .font(tokens.monoFont(size: 8, weight: .medium))
                            .foregroundColor(tokens.warningAccent.opacity(0.9))
                            .lineLimit(1)
                    } else {
                        let lastSavedAt = state.currentDocument?.timestamp ?? state.noteContent.lastModified
                        Text(String(format: "notes.savedTime".localized, lastSavedAt.formatted(date: .omitted, time: .shortened)))
                            .font(tokens.monoFont(size: 8, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                }
            }
            .layoutPriority(0)

            Spacer()

            // The folder moved up into the card header, and copy/export are
            // the two things anyone actually does here — they get the same
            // primary/secondary pair the AI drawer's answer row uses.
            // Copy stays rightmost: it is the one people reach for.
            PurahHeaderButton(
                systemImage: "questionmark.circle",
                help: "notes.tips.title".localized,
                tint: noteColor,
                isActive: isShowingTips
            ) {
                isShowingTips.toggle()
            }
            .popover(isPresented: $isShowingTips, arrowEdge: .top) {
                MarkdownTipsPopoverView()
            }

            exportNoteButton
            copyNoteButton
        }
        .padding(.horizontal, 2)
        .padding(.top, 3)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.borderColor.opacity(0.16))
                .frame(height: 0.5)
        }
        .purahContextMenu(noteContextEntries, store: store)
    }

    private var noteContextEntries: [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "note-copy",
                title: "notes.copy".localized,
                systemImage: "doc.on.doc",
                isDisabled: currentText.isEmpty,
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(currentText, forType: .string)
                    store.triggerControlHaptic(.alignment)
                }
            ))
        ]
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let payload = PurahHandoffPayload.text(
                currentText,
                title: state.currentDocument?.title,
                sourcePluginId: "notes"
            )
            if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
                entries.append(sendTo)
            }
        }
        return entries
    }

    private var copyNoteButton: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(currentText, forType: .string)
            store.triggerControlHaptic(.alignment)
            withAnimation(PurahMotionPolicy.confirm) {
                isCopied = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                withAnimation {
                    isCopied = false
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc.fill")
                    .font(.system(size: 8.5, weight: .bold))
                Text(isCopied ? "notes.copied".localized : "notes.copy".localized)
                    .font(tokens.displayFont(size: 9.5, weight: .bold))
                    .tracking(tokens.titleTracking)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .fill(isCopied ? tokens.successAccent : noteColor)
            )
            .foregroundColor(isCopied ? Color.slateInk : noteColor.highContrastInk)
        }
        .buttonStyle(.tactile)
        .disabled(currentText.isEmpty)
        .help("help.copyNote".localized)
        .accessibilityLabel("help.copyNote".localized)
    }

    /// The quiet half of the pair: present, not competing with Copy. Same
    /// shape and height, so the row reads as one control surface.
    private var exportNoteButton: some View {
        Button {
            exportCurrentNote()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: isExported ? "checkmark" : "square.and.arrow.up")
                    .font(.system(size: 8.5, weight: .bold))
                Text("notes.export".localized)
                    .font(tokens.displayFont(size: 9.5, weight: .semibold))
                    .tracking(tokens.titleTracking)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .fill(tokens.hudPrimaryInk.opacity(0.08))
            )
            .foregroundColor(tokens.hudPrimaryInk)
        }
        .buttonStyle(.tactile)
        .disabled(currentText.isEmpty)
        .help("notes.exportHelp".localized)
        .accessibilityLabel("notes.export".localized)
    }

    private func exportCurrentNote() {
        guard PurahExportPathManager.exportMarkdown(
            currentText,
            suggestedTitle: state.currentDocument?.title ?? "Untitled",
            fallbackName: "Note"
        ) != nil else { return }

        store.triggerControlHaptic(.alignment)
        withAnimation(PurahMotionPolicy.confirm) {
            isExported = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation {
                isExported = false
            }
        }
    }
}
