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
                shortcutRow(syntax: "`code`", meaning: "notes.tips.code".localized)
                shortcutRow(syntax: "```code```", meaning: "notes.tips.codeBlock".localized)
                shortcutRow(syntax: "| a | b |", meaning: "notes.tips.table".localized)
                shortcutRow(syntax: "- [ ] task", meaning: "notes.tips.checklist".localized)
                shortcutRow(syntax: "- item", meaning: "notes.tips.list".localized)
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
    public let action: () -> Void

    public init(accentColor: Color, action: @escaping () -> Void) {
        self.accentColor = accentColor
        self.action = action
    }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public var body: some View {
        let effectiveAccent = accentColor.adaptiveInk(for: tokens.colorScheme)
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(tokens.surface2)
                    .frame(width: 26, height: 26)
                Circle()
                    .fill(tokens.controlElevatedFill)
                    .frame(width: 26, height: 26)
                Circle()
                    .stroke(effectiveAccent.opacity(0.75), lineWidth: 1.2)
                    .frame(width: 26, height: 26)
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(effectiveAccent)
            }
            .shadow(color: tokens.contactShadow, radius: 4, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .padding(10)
        .transition(.opacity.combined(with: .scale(scale: 0.85)))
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
    public let onToggleChecklist: (Int) -> Void
    public let onRequestEdit: (() -> Void)?

    @State private var followsTail: Bool = true
    @State private var isScrolledUp: Bool = false
    @State private var isHoveringScrollArea: Bool = false
    @State private var scrollMonitor: Any? = nil

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var editorTypography: NotesEditorTypography {
        NotesEditorTypography.resolve(
            tokens: tokens,
            overrideFontFamily: nil,
            bodySize: fontSize
        )
    }

    public init(
        markdown: String,
        fontSize: CGFloat = 11.5,
        accentColor: Color,
        showsScrollToBottomButton: Bool = true,
        autoFollowTail: Bool = true,
        onToggleChecklist: @escaping (Int) -> Void,
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.markdown = markdown
        self.fontSize = fontSize
        self.accentColor = accentColor
        self.showsScrollToBottomButton = showsScrollToBottomButton
        self.autoFollowTail = autoFollowTail
        self.onToggleChecklist = onToggleChecklist
        self.onRequestEdit = onRequestEdit
        self._followsTail = State(initialValue: autoFollowTail)
    }

    public init(
        markdown: String,
        accentColor: Color,
        onToggleChecklist: @escaping (Int) -> Void,
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.init(
            markdown: markdown,
            fontSize: 11.5,
            accentColor: accentColor,
            onToggleChecklist: onToggleChecklist,
            onRequestEdit: onRequestEdit
        )
    }

    public init(
        content: Binding<String>,
        fontSize: CGFloat = 11.5,
        accentColor: Color = ThemeManager.shared.palette.secondaryAccent,
        showsScrollToBottomButton: Bool = true,
        autoFollowTail: Bool = true,
        onToggleChecklist: @escaping (Int) -> Void = { _ in },
        onRequestEdit: (() -> Void)? = nil
    ) {
        self.markdown = content.wrappedValue
        self.fontSize = fontSize
        self.accentColor = accentColor
        self.showsScrollToBottomButton = showsScrollToBottomButton
        self.autoFollowTail = autoFollowTail
        self.onToggleChecklist = onToggleChecklist
        self.onRequestEdit = onRequestEdit
        self._followsTail = State(initialValue: autoFollowTail)
    }

    private enum PreviewBlock: Identifiable {
        case table(id: String, headers: [String], rows: [[String]], alignments: [Alignment])
        case codeBlock(id: String, language: String, code: String)
        case line(id: String, index: Int, text: String)

        var id: String {
            switch self {
            case .table(let id, _, _, _): return id
            case .codeBlock(let id, _, _): return id
            case .line(let id, _, _): return id
            }
        }
    }

    public var body: some View {
        GeometryReader { outerGeo in
            ScrollViewReader { scrollProxy in
                ZStack(alignment: .bottomTrailing) {
                    // Long-form document preview: the reader needs to know
                    // there is more below, so it keeps overlay indicators.
                    PurahScrollableBody(indicators: .automatic) {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            let blocks = parseBlocks(from: markdown)
                            if blocks.isEmpty || blocks.allSatisfy({ isBlockEmpty($0) }) {
                                HStack(spacing: 6) {
                                    Image(systemName: "pencil.line")
                                        .font(.system(size: 11))
                                        .foregroundColor(accentColor.opacity(0.75))
                                    Text("notes.empty".localized)
                                        .font(tokens.displayFont(size: 11, weight: .regular))
                                        .tracking(tokens.titleTracking)
                                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ForEach(blocks) { block in
                                    renderBlock(block)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("markdownBottomAnchor")
                                .background(
                                    GeometryReader { geo in
                                        Color.clear.preference(
                                            key: BottomAnchorMaxYPreferenceKey.self,
                                            value: geo.frame(in: .named("markdownPreviewScroll")).maxY
                                        )
                                    }
                                )
                        }
                        .modifier(
                            PurahInlineCodeTextRendererModifier(
                                isDark: colorScheme == .dark,
                                capsuleRadius: max(2, CGFloat(tokens.geometry.controlRadius) - 2)
                            )
                        )
                        .textSelection(.enabled)
                        .padding(6)
                        .frame(maxWidth: .infinity, minHeight: max(80, outerGeo.size.height), alignment: .topLeading)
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
                    .coordinateSpace(name: "markdownPreviewScroll")
                    .onHover { hovering in
                        isHoveringScrollArea = hovering
                    }
                    .onPreferenceChange(BottomAnchorMaxYPreferenceKey.self) { bottomMaxY in
                        guard showsScrollToBottomButton || autoFollowTail else { return }
                        guard bottomMaxY > 0 && outerGeo.size.height > 0 else { return }
                        if bottomMaxY > outerGeo.size.height + 24 {
                            withAnimation(PurahMotionPolicy.surfaceSoft) {
                                isScrolledUp = true
                            }
                        } else if bottomMaxY <= outerGeo.size.height + 14 {
                            withAnimation(PurahMotionPolicy.surfaceSoft) {
                                isScrolledUp = false
                            }
                            if autoFollowTail {
                                followsTail = true
                            }
                        }
                    }
                    .onChange(of: markdown) { _, _ in
                        if autoFollowTail && followsTail {
                            scrollProxy.scrollTo("markdownBottomAnchor", anchor: .bottom)
                        }
                    }
                    .onAppear {
                        if (showsScrollToBottomButton || autoFollowTail),
                           !PurahWorkspaceStore.isTestingEnvironment,
                           scrollMonitor == nil {
                            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                                if isHoveringScrollArea && event.scrollingDeltaY > 1.0 {
                                    followsTail = false
                                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                                        isScrolledUp = true
                                    }
                                }
                                return event
                            }
                        }
                    }
                    .onDisappear {
                        if let monitor = scrollMonitor {
                            NSEvent.removeMonitor(monitor)
                            scrollMonitor = nil
                        }
                    }

                    if showsScrollToBottomButton && isScrolledUp {
                        FloatingScrollToBottomButton(accentColor: accentColor) {
                            withAnimation(PurahMotionPolicy.surfaceSoft) {
                                followsTail = true
                                isScrolledUp = false
                                scrollProxy.scrollTo("markdownBottomAnchor", anchor: .bottom)
                            }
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
        case .line(_, _, let text):
            return text.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    @ViewBuilder
    private func renderBlock(_ block: PreviewBlock) -> some View {
        switch block {
        case .table(_, let headers, let rows, let alignments):
            MarkdownTableView(
                headers: headers,
                rows: rows,
                alignments: alignments,
                accentColor: accentColor,
                renderCell: { text, size, isBold, color in
                    renderInlineMarkdown(text, fontSize: size, isBold: isBold, baseColor: color)
                }
            )
        case .codeBlock(_, let language, let code):
            MarkdownCodeBlockView(
                language: language,
                code: code,
                accentColor: accentColor
            )
        case .line(_, let index, let text):
            renderLine(text, index: index)
        }
    }

    @ViewBuilder
    private func renderLine(_ line: String, index: Int) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("- [ ] ") {
            let itemText = String(trimmed.dropFirst(6))
            HStack(alignment: .top, spacing: 6) {
                Button {
                    onToggleChecklist(index)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Image(systemName: "square")
                        .font(.system(size: 11))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .buttonStyle(.plain)
                .help("notes.toggleChecklist".localized)

                renderInlineMarkdown(itemText, fontSize: fontSize)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
            let itemText = String(trimmed.dropFirst(6))
            HStack(alignment: .top, spacing: 6) {
                Button {
                    onToggleChecklist(index)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                } label: {
                    Image(systemName: "checkmark.square.fill")
                        .font(.system(size: 11))
                        .foregroundColor(accentColor)
                }
                .buttonStyle(.plain)
                .help("notes.toggleChecklist".localized)

                renderInlineMarkdown(itemText, fontSize: fontSize)
                    .strikethrough(true, color: .secondary.opacity(0.6))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if trimmed.hasPrefix("###") {
            let content = String(trimmed.drop(while: { $0 == "#" || $0.isWhitespace }))
            renderInlineMarkdown(content, fontSize: 11.5, isBold: true, usesDisplayFamily: true)
                .foregroundColor(tokens.hudPrimaryInk)
        } else if trimmed.hasPrefix("##") {
            let content = String(trimmed.drop(while: { $0 == "#" || $0.isWhitespace }))
            renderInlineMarkdown(content, fontSize: 12.5, isBold: true, usesDisplayFamily: true)
                .foregroundColor(tokens.hudPrimaryInk)
                .padding(.top, 1)
        } else if trimmed.hasPrefix("#") {
            let content = String(trimmed.drop(while: { $0 == "#" || $0.isWhitespace }))
            renderInlineMarkdown(content, fontSize: 13.5, isBold: true, usesDisplayFamily: true)
                .foregroundColor(tokens.hudPrimaryInk)
                .padding(.top, 2)
        } else if trimmed.hasPrefix(">") {
            let content = String(trimmed.drop(while: { $0 == ">" || $0.isWhitespace }))
            HStack(spacing: 6) {
                Rectangle()
                    .fill(accentColor.opacity(0.7))
                    .frame(width: 2.5)
                renderInlineMarkdown(content, fontSize: 10.5, isBold: false, baseColor: .secondary)
            }
            .padding(.vertical, 1)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            let content = String(trimmed.dropFirst(2))
            HStack(alignment: .top, spacing: 5) {
                Circle()
                    .fill(accentColor.opacity(0.85))
                    .frame(width: 3.5, height: 3.5)
                    .padding(.top, 5)
                renderInlineMarkdown(content, fontSize: fontSize)
            }
        } else if trimmed.isEmpty {
            Spacer().frame(height: 3)
        } else {
            renderInlineMarkdown(line, fontSize: fontSize)
                .lineSpacing(2)
        }
    }

    private func renderInlineMarkdown(
        _ text: String,
        fontSize: CGFloat,
        isBold: Bool = false,
        baseColor: Color? = nil,
        usesDisplayFamily: Bool = false
    ) -> Text {
        guard !text.isEmpty else { return Text("") }
        return Self.composeInlineMarkdown(
            text, fontSize: fontSize, isBold: isBold,
            baseColor: baseColor, primaryInk: tokens.hudPrimaryInk,
            accentColor: accentColor,
            typography: editorTypography,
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
        baseColor: Color? = nil,
        primaryInk: Color = .primary,
        accentColor: Color,
        typography: NotesEditorTypography? = nil,
        usesDisplayFamily: Bool = false
    ) -> Text {
        let segments = splitInlineSegments(text)
        guard !segments.isEmpty else { return Text("") }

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
                            weight: isBold ? .bold : .regular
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
                            weight: isBold ? .bold : .regular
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
                        isBold: isBold,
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
                    isBold: isBold,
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
        isBold: Bool,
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
                weight: isBold ? .bold : .regular,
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
                weight: isBold ? .bold : .regular,
                italic: true,
                usesDisplayFamily: usesDisplayFamily
            )
            run.swiftUI.foregroundColor = baseColor ?? primaryInk.opacity(0.86)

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
                    weight: isBold ? .bold : .medium,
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
            ? displayFont(typography, size: size, weight: weight)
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
        weight: Font.Weight
    ) -> Font {
        guard let typography else {
            return .system(size: size, weight: weight)
        }
        return Font(typography.displayFont(size: size, weight: nsWeight(weight)))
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
        case code(String)
        case link(label: String, url: URL, isCode: Bool)

        var rawText: String {
            switch self {
            case .plain(let str), .bold(let str), .italic(let str), .code(let str):
                return str
            case .link(let label, _, _):
                return label
            }
        }
    }

    /// Scans `**bold**`, `*italic*`, and backtick-code pairs. Unlike Foundation's
    /// CommonMark pass this accepts delimiters flush against CJK characters, which AI
    /// answers produce constantly in Chinese.
    static func splitInlineSegments(_ text: String) -> [InlineSegment] {
        var segments: [InlineSegment] = []
        var current = ""
        var index = text.startIndex

        func flush() {
            if !current.isEmpty { segments.append(.plain(current)); current = "" }
        }

        while index < text.endIndex {
            let rest = text[index...]

            func closeRange(of token: String) -> Range<String.Index>? {
                let contentStart = rest.index(rest.startIndex, offsetBy: token.count)
                guard contentStart < text.endIndex else { return nil }
                return text.range(of: token, range: contentStart..<text.endIndex)
            }

            if rest.hasPrefix("["),
               let mid = closeRange(of: "]("),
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

    private func parseBlocks(from markdown: String) -> [PreviewBlock] {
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
                        blocks.append(.line(id: "line_\(item.index)", index: item.index, text: item.text))
                    }
                    continue
                }
            }

            // 3. Normal line
            blocks.append(.line(id: "line_\(i)", index: i, text: line))
            i += 1
        }

        return blocks
    }

    private func isTableLine(_ trimmed: String) -> Bool {
        (trimmed.hasPrefix("|") && trimmed.contains("|")) || (trimmed.contains("|") && trimmed.hasSuffix("|"))
    }

    private func isSeparatorRow(_ trimmed: String) -> Bool {
        guard trimmed.contains("|") else { return false }
        let cells = splitTableCells(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let c = cell.trimmingCharacters(in: .whitespaces)
            return !c.isEmpty && c.allSatisfy { $0 == "-" || $0 == ":" } && c.contains("-")
        }
    }

    private func splitTableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("|") {
            trimmed.removeLast()
        }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func parseAlignment(from separatorCell: String) -> Alignment {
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

    private func buildTableBlock(from tableLines: [(index: Int, text: String)], blockId: String) -> PreviewBlock? {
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

private struct PurahInlineCodeTextRendererModifier: ViewModifier {
    let isDark: Bool
    let capsuleRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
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

    private var columnRatios: [CGFloat] {
        let colCount = max(1, headers.count)
        guard colCount > 1 else { return [1.0] }

        var weights: [CGFloat] = Array(repeating: 4.0, count: colCount)
        for (cIdx, h) in headers.enumerated() {
            let len = CGFloat(h.trimmingCharacters(in: .whitespaces).count)
            if len > weights[cIdx] { weights[cIdx] = len }
        }
        for row in rows {
            for cIdx in 0..<min(colCount, row.count) {
                let len = CGFloat(row[cIdx].trimmingCharacters(in: .whitespaces).count)
                if len > weights[cIdx] { weights[cIdx] = len }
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
        return ratios
    }

    private func columnWidth(for colIdx: Int, totalWidth: CGFloat) -> CGFloat? {
        guard totalWidth > 0 else { return nil }
        let ratios = columnRatios
        guard colIdx < ratios.count else { return nil }
        let colCount = headers.count
        let dividersWidth = CGFloat(max(colCount - 1, 0)) * 1.0
        let availableWidth = max(totalWidth - dividersWidth, 40)
        return max(availableWidth * ratios[colIdx], 36)
    }

    public var body: some View {
        let colCount = headers.count

        VStack(spacing: 0) {
            // Header Row
            HStack(spacing: 0) {
                ForEach(0..<colCount, id: \.self) { cIdx in
                    let headerText = cIdx < headers.count ? headers[cIdx] : ""
                    let alignment = cIdx < alignments.count ? alignments[cIdx] : .leading
                    renderCell(headerText, 10.5, true, accentColor)
                        .lineLimit(nil)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4.5)
                        .frame(
                            width: columnWidth(for: cIdx, totalWidth: containerWidth),
                            alignment: alignment
                        )
                        .frame(maxWidth: containerWidth > 0 ? nil : .infinity, alignment: alignment)

                    if cIdx < colCount - 1 {
                        Rectangle()
                            .fill(palette.borderColor.opacity(0.25))
                            .frame(width: 1)
                    }
                }
            }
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
                        renderCell(cellText, 10.0, false, nil)
                            .lineLimit(nil)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .frame(
                                width: columnWidth(for: cIdx, totalWidth: containerWidth),
                                alignment: alignment
                            )
                            .frame(maxWidth: containerWidth > 0 ? nil : .infinity, alignment: alignment)

                        if cIdx < colCount - 1 {
                            Rectangle()
                                .fill(palette.borderColor.opacity(0.25))
                                .frame(width: 1)
                        }
                    }
                }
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
            isDark: tokens.isDark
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
                    .foregroundColor(isCopied ? tokens.successAccent : .secondary)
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

// MARK: - Quick Notes Markdown Block Models & Helper

// MARK: - Quick Note Drawer View

public struct QuickNoteDrawerView: View {
    @Bindable public var state: NotesPluginState
    public let store: PurahWorkspaceStore

    @State private var activeTextView: PurahNotesNSTextView? = nil
    @State private var isCopied: Bool = false
    @State private var isExported: Bool = false
    @State private var isShowingTips: Bool = false
    @Environment(\.colorScheme) private var colorScheme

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
        .onDisappear {
            state.findFocusNonce = 0
            state.save()
            store.savePersistentState()
        }
    }

    // MARK: - Cross-note results (the ".all" half of the find bar)
    private var allNotesResults: some View {
        let matches = state.searchNotes(query: state.findQuery)
        return Group {
            if !state.findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // A capped result list (6 rows) in a transient overlay: it can
                // overflow a short drawer, but it is a picker, not a document.
                PurahScrollableBody {
                    VStack(alignment: .leading, spacing: PurahItemRhythm.rowGap) {
                        if matches.isEmpty {
                            Text("notes.noMatches".localized)
                                .font(tokens.bodyFont(size: 9, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                        } else {
                            ForEach(matches.prefix(6)) { doc in
                                Button {
                                    state.selectedNoteId = doc.id
                                    state.save()
                                    withAnimation(PurahMotionPolicy.confirm) {
                                        closeFindBar()
                                    }
                                    store.triggerControlHaptic(.alignment)
                                } label: {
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
                                    .padding(.horizontal, PurahItemRhythm.rowHorizontalInset)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .fill(tokens.hudPrimaryInk.opacity(0.035))
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxHeight: 88)
            }
        }
        .transition(.opacity)
    }

    // MARK: - Find & Replace
    private var findBar: some View {
        let ranges = findRanges
        let matchCount = state.findScope == .current ? ranges.count : state.searchNotes(query: state.findQuery).count
        return NotesFindBarView(
            query: $state.findQuery,
            replacement: $state.replaceQuery,
            showsReplace: $state.showsReplace,
            scope: state.findScope,
            onScopeChange: { scope in
                withAnimation(PurahMotionPolicy.tabSwitch) { state.findScope = scope }
                state.findIndex = 0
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
            onClose: { closeFindBar() }
        )
        .onChange(of: state.findQuery) { _, _ in
            state.findIndex = 0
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

    private func openFind(scope: NoteFindScope) {
        withAnimation(PurahMotionPolicy.confirm) {
            state.findScope = scope
            state.isFinding = true
        }
        state.findIndex = 0
        state.findFocusNonce &+= 1
        if scope == .current { selectCurrentMatch() }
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
                onTextViewCreated: { textView in
                    self.activeTextView = textView
                    // The header's assistant menu has no view hierarchy
                    // connection to the editor; it reaches it through state.
                    state.activeTextView = textView
                    textView.onFindRequested = { openFind(scope: .current) }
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
            // The editor claims ⌘F itself (see `NotesMarkdownEditorView`); these
            // cover the drawer when focus is on a toolbar control instead, and
            // give "all notes" the shortcut it never had.
            Button("") { openFind(scope: .current) }
                .keyboardShortcut("f", modifiers: .command)
            Button("") { openFind(scope: .all) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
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
        HStack(spacing: 6) {
            // The count used to sit on the right, after the action buttons,
            // which is where the eye looks last. It belongs with the other
            // fact about the note on screen.
            Text("\(NoteText.wordCount(in: currentText))w · \(currentText.count)c")
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundColor(noteColor.opacity(0.9))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 4) {
                if let noteAIHint = state.noteAIHint {
                    Text(noteAIHint)
                        .font(tokens.bodyFont(size: 8, weight: .regular))
                        .foregroundColor(tokens.warningAccent.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Circle()
                        .fill(noteColor.opacity(0.85))
                        .frame(width: 4.5, height: 4.5)
                    Text(String(format: "notes.savedTime".localized, state.noteContent.lastModified.formatted(date: .omitted, time: .shortened)))
                        .font(tokens.monoFont(size: 8, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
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
