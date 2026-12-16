// Sources/PurahUI/DrawerPanels/ClipboardHoverPreviewController.swift
import AppKit
import SwiftUI
import Observation
import PurahCore

// MARK: - Detached Floating QuickLook Aperture View
public struct ClipboardHoverApertureView: View {
    public let item: ClipboardItem?
    public let shelfFile: ShelfFileItem?
    public let shelfURL: URL?
    public let palette: ThemePalette
    public var isPinned: Bool = false
    public var prefersMarkdown: Bool = false
    public var customTitle: String? = nil
    public var onClosePinned: (() -> Void)? = nil
    @State private var showRawMarkdown: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(
        item: ClipboardItem,
        palette: ThemePalette,
        isPinned: Bool = false,
        prefersMarkdown: Bool = false,
        customTitle: String? = nil,
        onClosePinned: (() -> Void)? = nil
    ) {
        self.item = item
        self.shelfFile = nil
        self.shelfURL = nil
        self.palette = palette
        self.isPinned = isPinned
        self.prefersMarkdown = prefersMarkdown
        self.customTitle = customTitle
        self.onClosePinned = onClosePinned
    }

    public init(
        shelfFile: ShelfFileItem,
        url: URL,
        item: ClipboardItem? = nil,
        palette: ThemePalette,
        isPinned: Bool = false,
        prefersMarkdown: Bool = false,
        customTitle: String? = nil,
        onClosePinned: (() -> Void)? = nil
    ) {
        self.item = item
        self.shelfFile = shelfFile
        self.shelfURL = url
        self.palette = palette
        self.isPinned = isPinned
        self.prefersMarkdown = prefersMarkdown
        self.customTitle = customTitle
        self.onClosePinned = onClosePinned
    }

    /// Fast multi-line heuristic detecting unambiguous Markdown block structures
    /// while avoiding false positives on JSON, XML/HTML, shell logs, or plain URLs.
    public static func looksLikeMarkdown(_ text: String) -> Bool {
        guard text.contains("\n") else { return false }
        let trimmedWhole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWhole.isEmpty else { return false }

        // Reject JSON objects/arrays and XML/HTML documents early.
        if (trimmedWhole.hasPrefix("{") && trimmedWhole.hasSuffix("}")) ||
           (trimmedWhole.hasPrefix("[") && trimmedWhole.hasSuffix("]")) {
            return false
        }
        if trimmedWhole.hasPrefix("<?xml") || trimmedWhole.hasPrefix("<!DOCTYPE") {
            return false
        }
        if trimmedWhole.hasPrefix("<"), trimmedWhole.hasSuffix(">") {
            let firstLine = trimmedWhole.prefix(while: { $0 != "\n" }).trimmingCharacters(in: .whitespaces)
            if firstLine.hasPrefix("<") && firstLine.hasSuffix(">") {
                return false
            }
        }

        let lines = text.components(separatedBy: "\n")
        var structuredListOrQuoteLines = 0

        for line in lines.prefix(80) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            // 1. Fenced code block (```)
            if trimmed.hasPrefix("```") {
                return true
            }

            // 2. ATX heading (^#{1,6}[ \t]+\S)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                if (1...6).contains(hashes.count) {
                    let afterHashes = trimmed.dropFirst(hashes.count)
                    if let sep = afterHashes.first, sep == " " || sep == "\t" {
                        if !afterHashes.trimmingCharacters(in: .whitespaces).isEmpty {
                            return true
                        }
                    }
                }
            }

            // 3. GFM table separator row (^\s*\|?[\s:-]+\|[\s|:-]*$)
            if trimmed.contains("|"),
               trimmed.contains("-"),
               trimmed.allSatisfy({ $0 == "|" || $0 == "-" || $0 == ":" || $0.isWhitespace }),
               trimmed.reduce(into: 0, { if $1 == "-" { $0 += 1 } }) >= 2 {
                return true
            }

            // 4. Task list item (^\s*[-*+]\s+\[[ xX]\])
            if let parsed = QuickNotesMarkdownHelper.parseListLine(line) {
                switch parsed.kind {
                case .checklist:
                    return true
                case .unordered where parsed.hasTrailingSpace && !parsed.isEmptyItem:
                    structuredListOrQuoteLines += 1
                case .ordered(let style) where parsed.hasTrailingSpace && !parsed.isEmptyItem:
                    if case .numeric = style {
                        structuredListOrQuoteLines += 1
                    }
                default:
                    break
                }
            } else if trimmed.hasPrefix("> "),
                      !trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces).isEmpty {
                structuredListOrQuoteLines += 1
            }

            if structuredListOrQuoteLines >= 2 {
                return true
            }
        }

        return false
    }

    private func isMarkdownContent(for displayText: String) -> Bool {
        if prefersMarkdown {
            return true
        }
        let ext = (shelfFile?.fileExtension.isEmpty == false
            ? shelfFile!.fileExtension
            : (shelfURL?.pathExtension ?? "")).lowercased()
        if ext == "md" || ext == "markdown" {
            return true
        }
        return Self.looksLikeMarkdown(displayText)
    }

    public var body: some View {
        let r = CGFloat(tokens.geometry.drawerOuterRadius)
        let apertureShape = UnevenRoundedRectangle(
            topLeadingRadius: r,
            bottomLeadingRadius: r,
            bottomTrailingRadius: r,
            topTrailingRadius: r,
            style: .continuous
        )

        VStack(alignment: .leading, spacing: 10) {
            if let item {
                switch item.type {
                case .color(let hex, let r, let g, let b, let a):
                    colorPreview(hex: hex, r: r, g: g, b: b, a: a)
                case .image(let path, _, let w, let h, let bytes):
                    imagePreview(path: path, w: w, h: h, bytes: bytes)
                case .text(let text):
                    textPreview(text: text)
                }
            } else if let shelfFile, let url = shelfURL {
                filePreview(file: shelfFile, url: url)
            }
        }
        .padding(14)
        .frame(minWidth: 280, idealWidth: 344, maxWidth: 380)
        .liquidDrawerBackground(shape: apertureShape, accentColor: tokens.primaryAccent, includesOuterShadow: false)
        .fixedSize(horizontal: true, vertical: true)
    }

    private static let maxHoverPreviewBytes = 12_000
    private static let maxHoverPreviewChars = 4_000
    private static let maxHoverPreviewLines = 100

    private struct BoundedPreviewText {
        let displayText: String
        let isTruncated: Bool
        let displayedLineCount: Int
        let badgeLabel: String
        let lineCountLabel: String
    }

    private static func makeBoundedPreview(for text: String, fullTextByteCount: Int?) -> BoundedPreviewText {
        let inlineByteCount = text.utf8.count
        let totalByteCount = max(fullTextByteCount ?? inlineByteCount, inlineByteCount)
        let exceedsByteCap = inlineByteCount > maxHoverPreviewBytes || (fullTextByteCount ?? 0) > inlineByteCount

        // 1. O(1) UTF-8 byte slice before any character or newline iteration
        let byteBounded = text.purahSafeUTF8Prefix(maxBytes: maxHoverPreviewBytes)

        // 2. Enforce both maxHoverPreviewChars (4,000) and maxHoverPreviewLines (100) in a single
        //    UTF-8 byte pass (avoiding slow per-character grapheme breaking).
        let utf8 = byteBounded.utf8
        var scalarCount = 0
        var lineCount = 1
        var cutIdx = utf8.startIndex
        var hitCap = exceedsByteCap

        var idx = utf8.startIndex
        while idx < utf8.endIndex {
            let byte = utf8[idx]
            let isScalarStart = (byte & 0b1100_0000) != 0b1000_0000
            if isScalarStart {
                if byte == 0x0A { // '\n'
                    if lineCount >= maxHoverPreviewLines {
                        hitCap = true
                        break
                    }
                    lineCount += 1
                }
                if scalarCount >= maxHoverPreviewChars {
                    hitCap = true
                    break
                }
                scalarCount += 1
            }
            idx = utf8.index(after: idx)
            cutIdx = idx
        }

        let displayText = String(byteBounded[byteBounded.startIndex..<cutIdx])
        let isLarge = totalByteCount > maxHoverPreviewBytes || fullTextByteCount != nil

        let badgeLabel: String
        if isLarge {
            badgeLabel = ByteCountFormatter.string(fromByteCount: Int64(totalByteCount), countStyle: .file)
        } else {
            badgeLabel = String(format: "clipboard.preview.charCount".localized, text.count)
        }

        let lineCountLabel: String
        if hitCap {
            lineCountLabel = String(format: "clipboard.preview.lineCountPlus".localized, lineCount)
        } else {
            lineCountLabel = String(format: "clipboard.preview.lineCount".localized, lineCount)
        }

        return BoundedPreviewText(
            displayText: displayText,
            isTruncated: hitCap,
            displayedLineCount: lineCount,
            badgeLabel: badgeLabel,
            lineCountLabel: lineCountLabel
        )
    }

    private static func estimatedTextPreviewHeight(for boundedDisplayText: String) -> CGFloat {
        // Height is clamped at 220pt (~14 lines); measuring beyond 1,200 bytes only burns CoreText time.
        let sample = String(boundedDisplayText.purahSafeUTF8Prefix(maxBytes: 1_200))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let rect = (sample as NSString).boundingRect(
            with: NSSize(width: 316, height: 400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraph]
        )
        let padded = ceil(rect.height) + 18
        return min(max(padded, 56), 220)
    }

    @ViewBuilder
    private var pinnedHeaderBadge: some View {
        if isPinned {
            HStack(spacing: 4) {
                Text("clipboard.pinned".localized)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(palette.primaryAccent.opacity(0.22))
                    .foregroundColor(palette.primaryAccent)
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                Button {
                    onClosePinned?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .buttonStyle(.plain)
                .help("help.closePreview".localized)
                .accessibilityLabel("help.closePreview".localized)
            }
        }
    }

    @ViewBuilder
    private func colorPreview(hex: String, r: Double, g: Double, b: Double, a: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "paintpalette.fill")
                    .foregroundColor(Color(hex: hex))
                    .font(.caption)
                Text("clipboard.colorInspection".localized)
                    .font(tokens.monoFont(size: 12, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                Spacer()
                Text("COLOR")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color(hex: hex).opacity(0.2))
                    .foregroundColor(Color(hex: hex))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                pinnedHeaderBadge
            }

            // Big tactile swatch
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .fill(Color(hex: hex))
                .frame(height: 70)
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                        .stroke(tokens.innerSpecularBorder, lineWidth: 1)
                )
                .shadow(color: Color(hex: hex).opacity(0.35), radius: 6, x: 0, y: 3)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Hex:")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                    Text(hex.uppercased())
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(tokens.hudPrimaryInk)
                }

                HStack {
                    Text("RGB:")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                    Text("\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255))" + (a < 0.999 ? " (Alpha: \(Int(a * 100))%)" : ""))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                }

                if let snippet = item?.swiftUIColorSnippet {
                    HStack {
                        Text("SwiftUI:")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(tokens.hudSecondaryInk)
                        Text(snippet)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(palette.primaryAccent)
                    }
                }
            }

            if isPinned {
                HStack {
                    Spacer()
                    Text("clipboard.preview.hint".localized)
                        .font(.system(size: 9))
                        .foregroundColor(palette.primaryAccent)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func imagePreview(path: String, w: Int, h: Int, bytes: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "photo.fill")
                    .foregroundColor(tokens.warningAccent)
                    .font(.caption)
                Text(shelfFile?.name ?? "Image Quick Look")
                    .font(tokens.displayFont(size: 12, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                Spacer()
                Text(String(format: "clipboard.preview.dimensions".localized, w, h))
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tokens.primaryAccent.opacity(0.18))
                    .foregroundColor(tokens.primaryAccent)
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                pinnedHeaderBadge
            }

            if let nsImg = PurahFilePreviewLoader.loadImagePreview(at: URL(fileURLWithPath: path))?.image {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 340, maxHeight: 240)
                    .background(tokens.recessedWellFill)
                    .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                            .stroke(tokens.cardBorder, lineWidth: 0.9)
                    )
            }

            HStack {
                let formatText = shelfFile != nil ? "\((shelfFile?.fileExtension.isEmpty == false ? shelfFile!.fileExtension.uppercased() : "IMAGE")) File" : "PNG Disk Cache"
                Text(String(format: "clipboard.preview.sizeAndType".localized, max(bytes / 1024, 1), formatText))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                Spacer()
                Text(isPinned ? "Scroll or select text · Pin to keep open" : (shelfFile?.filePath ?? "Drag thumbnail to export"))
                    .font(.system(size: 9))
                    .foregroundColor(isPinned ? palette.primaryAccent : .secondary.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(isPinned || shelfFile == nil ? .tail : .middle)
            }
        }
    }

    @ViewBuilder
    private func textPreview(text: String) -> some View {
        let preview = Self.makeBoundedPreview(for: text, fullTextByteCount: item?.fullTextByteCount)
        let isMarkdown = isMarkdownContent(for: preview.displayText)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: isMarkdown ? "doc.richtext.fill" : "doc.text.fill")
                    .foregroundColor(tokens.warningAccent)
                    .font(.caption)
                Text(customTitle ?? shelfFile?.name ?? "Text Snippet Full Preview")
                    .font(tokens.monoFont(size: 12, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                Spacer()
                if isMarkdown && isPinned {
                    HStack(spacing: 1) {
                        Button {
                            showRawMarkdown = false
                        } label: {
                            Text("MD")
                                .font(.system(size: 8.5, weight: !showRawMarkdown ? .bold : .medium, design: .monospaced))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1.5)
                                .background(!showRawMarkdown ? palette.primaryAccent.opacity(0.22) : Color.clear)
                                .foregroundColor(!showRawMarkdown ? palette.primaryAccent : tokens.hudSecondaryInk)
                                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        }
                        .buttonStyle(.plain)
                        .help("clipboard.preview.showMarkdown".localized)
                        .accessibilityLabel("clipboard.preview.showMarkdown".localized)

                        Button {
                            showRawMarkdown = true
                        } label: {
                            Text("RAW")
                                .font(.system(size: 8.5, weight: showRawMarkdown ? .bold : .medium, design: .monospaced))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1.5)
                                .background(showRawMarkdown ? palette.primaryAccent.opacity(0.22) : Color.clear)
                                .foregroundColor(showRawMarkdown ? palette.primaryAccent : tokens.hudSecondaryInk)
                                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        }
                        .buttonStyle(.plain)
                        .help("clipboard.preview.showRaw".localized)
                        .accessibilityLabel("clipboard.preview.showRaw".localized)
                    }
                    .padding(1.5)
                    .background(tokens.hudSecondaryInk.opacity(0.12))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                }

                Text(preview.badgeLabel)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(tokens.hudSecondaryInk.opacity(0.15))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                pinnedHeaderBadge
            }

            // A pinned full-text preview is long-form: keep the indicators so a
            // clipped snippet never looks like a complete one.
            let bodyHeight = Self.estimatedTextPreviewHeight(for: preview.displayText)
            if isMarkdown && !showRawMarkdown {
                VStack(alignment: .leading, spacing: 0) {
                    InteractiveMarkdownPreviewView(
                        markdown: preview.displayText,
                        fontSize: 11,
                        accentColor: palette.primaryAccent.adaptiveInk(for: tokens.colorScheme),
                        showsScrollToBottomButton: false,
                        autoFollowTail: false,
                        onToggleChecklist: nil
                    )

                    if preview.isTruncated {
                        Text("clipboard.preview.truncated".localized)
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 6)
                    }
                }
                .frame(minWidth: 280, idealWidth: 356, maxWidth: 380)
                .frame(minHeight: bodyHeight, idealHeight: min(max(bodyHeight, 120), 250), maxHeight: 260)
                .background(tokens.recessedWellFill.opacity(0.70))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                        .stroke(tokens.cardBorder, lineWidth: 0.9)
                )
            } else {
                PurahScrollableBody(indicators: .automatic) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(preview.displayText)
                            .font(.system(size: 11, design: .monospaced))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundColor(tokens.hudPrimaryInk)

                        if preview.isTruncated {
                            Text("clipboard.preview.truncated".localized)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .padding(.top, 2)
                        }
                    }
                    .padding(8)
                }
                .frame(minWidth: 260, idealWidth: 336, maxWidth: 360)
                .frame(minHeight: bodyHeight, idealHeight: bodyHeight, maxHeight: 220)
                .background(tokens.recessedWellFill.opacity(0.70))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                        .stroke(tokens.cardBorder, lineWidth: 0.9)
                )
            }

            HStack {
                Text(preview.lineCountLabel)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                Spacer()
                Text(isPinned ? "Scroll or select text · Pin to keep open" : (shelfFile?.filePath ?? "Click card to copy all"))
                    .font(.system(size: 9))
                    .foregroundColor(isPinned ? palette.primaryAccent : .secondary.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(isPinned || shelfFile == nil ? .tail : .middle)
            }
        }
    }

    @ViewBuilder
    private func filePreview(file: ShelfFileItem, url: URL) -> some View {
        let shelfInk = palette.podInkColor(for: "shelf", colorScheme: colorScheme)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: DropShelfDrawerView.iconForExtension(file.fileExtension))
                    .foregroundColor(shelfInk)
                    .font(.caption)
                Text(file.name)
                    .font(tokens.displayFont(size: 12, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                Spacer()
                let ext = (file.fileExtension.isEmpty ? url.pathExtension : file.fileExtension).uppercased()
                if !ext.isEmpty {
                    Text(ext)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(shelfInk.opacity(isDark ? 0.18 : 0.12))
                        .foregroundColor(shelfInk)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                }

                pinnedHeaderBadge
            }

            FilePreviewThumbnailView(url: url)
                .frame(maxWidth: 340, maxHeight: 200)

            HStack {
                Text(file.sizeDescription)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                Spacer()
                Text(isPinned ? "Scroll or select text · Pin to keep open" : url.path)
                    .font(.system(size: 9, design: isPinned ? .default : .monospaced))
                    .foregroundColor(isPinned ? palette.primaryAccent : .secondary.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(isPinned ? .tail : .middle)
            }
        }
    }
}

// MARK: - File Preview Thumbnail View for Detached Floating Sidecar
@MainActor
private struct FilePreviewThumbnailView: View {
    let url: URL
    @State private var thumbnail: NSImage? = nil
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    var body: some View {
        let baseImage = thumbnail
            ?? ShelfThumbnailCache.shared.cachedThumbnail(for: url.standardizedFileURL.path, size: CGSize(width: 240, height: 180))
            ?? ShelfThumbnailCache.shared.cachedThumbnail(for: url.standardizedFileURL.path)
            ?? NSWorkspace.shared.icon(forFile: url.path)

        Image(nsImage: baseImage)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: 240, maxHeight: 180)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .center)
            .padding(8)
            .background(tokens.recessedWellFill)
            .cornerRadius(CGFloat(tokens.geometry.cardRadius))
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                    .stroke(tokens.cardBorder, lineWidth: 0.9)
            )
            .onAppear {
                ShelfThumbnailCache.shared.loadThumbnail(for: url, size: CGSize(width: 240, height: 180)) { img in
                    if let img {
                        self.thumbnail = img
                    }
                }
            }
    }
}

// MARK: - Transient Floating Hover Preview Controller (Zero Idle Memory)
@Observable @MainActor
public final class ClipboardHoverPreviewController {
    public static let shared = ClipboardHoverPreviewController()

    public private(set) var pinnedItemId: String? = nil
    @ObservationIgnored public weak var store: PurahWorkspaceStore? = nil
    private weak var boundStore: PurahWorkspaceStore? = nil

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored public private(set) var activeItemId: String?
    @ObservationIgnored private var pendingItemId: String?
    @ObservationIgnored private var showWorkItem: DispatchWorkItem?
    @ObservationIgnored private var hideWorkItem: DispatchWorkItem?
    @ObservationIgnored nonisolated(unsafe) private var fullScreenObserver: (any NSObjectProtocol)?

    private init() {
        fullScreenObserver = NotificationCenter.default.addObserver(
            forName: PurahWorkspaceStore.showInFullScreenSpacesDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let changedStore = note.object as? PurahWorkspaceStore
            MainActor.assumeIsolated {
                guard let self else { return }
                let targetStore = self.boundStore ?? self.store
                if let targetStore, let changedStore, changedStore !== targetStore {
                    return
                }
                let show = (targetStore ?? changedStore)?.showInFullScreenSpaces ?? true
                self.applyCollectionBehavior(showInFullScreenSpaces: show)
            }
        }
    }

    deinit {
        if let observer = fullScreenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func applyCollectionBehavior(showInFullScreenSpaces: Bool? = nil) {
        let enabled = showInFullScreenSpaces ?? (boundStore ?? store)?.showInFullScreenSpaces ?? true
        panel?.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(showInFullScreenSpaces: enabled)
    }

    internal var currentPanelCollectionBehavior: NSWindow.CollectionBehavior? {
        panel?.collectionBehavior
    }

    public func isPinned(id: String) -> Bool {
        pinnedItemId == id
    }

    public func togglePin(
        item: ClipboardItem,
        edge: MountEdge,
        palette: ThemePalette,
        drawerWidth: CGFloat,
        store: PurahWorkspaceStore? = nil,
        prefersMarkdown: Bool = false,
        customTitle: String? = nil
    ) {
        if pinnedItemId == item.id {
            pinnedItemId = nil
            panel?.ignoresMouseEvents = true
            boundStore?.activePreviewScreenFrame = nil
            forceHide()
        } else {
            pinnedItemId = item.id
            boundStore = store
            store?.onDismissPreviewPanel = { [weak self] in
                self?.forceHide()
            }
            showWorkItem?.cancel()
            showWorkItem = nil
            hideWorkItem?.cancel()
            hideWorkItem = nil
            performShow(
                item: item,
                edge: edge,
                palette: palette,
                drawerWidth: drawerWidth,
                isPinned: true,
                prefersMarkdown: prefersMarkdown,
                customTitle: customTitle
            )
            if let targetPanel = panel {
                targetPanel.ignoresMouseEvents = false
                store?.activePreviewScreenFrame = targetPanel.frame.insetBy(dx: -28.0, dy: -20.0)
            }
        }
    }

    public func togglePin(shelfFile: ShelfFileItem, edge: MountEdge, palette: ThemePalette, drawerWidth: CGFloat = 360.0, store: PurahWorkspaceStore? = nil) {
        if pinnedItemId == shelfFile.id {
            pinnedItemId = nil
            panel?.ignoresMouseEvents = true
            boundStore?.activePreviewScreenFrame = nil
            forceHide()
        } else {
            pinnedItemId = shelfFile.id
            boundStore = store
            store?.onDismissPreviewPanel = { [weak self] in
                self?.forceHide()
            }
            showWorkItem?.cancel()
            showWorkItem = nil
            hideWorkItem?.cancel()
            hideWorkItem = nil
            performShow(shelfFile: shelfFile, edge: edge, palette: palette, drawerWidth: drawerWidth, isPinned: true)
            if let targetPanel = panel {
                targetPanel.ignoresMouseEvents = false
                store?.activePreviewScreenFrame = targetPanel.frame.insetBy(dx: -28.0, dy: -20.0)
            }
        }
    }

    public func show(
        item: ClipboardItem,
        edge: MountEdge,
        palette: ThemePalette,
        drawerWidth: CGFloat,
        dwell: TimeInterval = 0.12,
        prefersMarkdown: Bool = false,
        customTitle: String? = nil
    ) {
        if pinnedItemId != nil {
            return
        }
        hideWorkItem?.cancel()
        hideWorkItem = nil

        if activeItemId == item.id, let p = panel, p.isVisible, p.alphaValue > 0.9 {
            return
        }

        // If a dwell timer is already counting down for this same item, do not reset it on micro-movements
        if pendingItemId == item.id && showWorkItem != nil {
            return
        }

        showWorkItem?.cancel()
        pendingItemId = item.id
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.performShow(
                    item: item,
                    edge: edge,
                    palette: palette,
                    drawerWidth: drawerWidth,
                    prefersMarkdown: prefersMarkdown,
                    customTitle: customTitle
                )
            }
        }
        showWorkItem = work
        // Intentional crisp dwell (120ms) guarantees prompt display as soon as user rests cursor on card
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell, execute: work)
    }

    public func show(shelfFile: ShelfFileItem, edge: MountEdge, palette: ThemePalette, drawerWidth: CGFloat = 360.0) {
        if pinnedItemId != nil {
            return
        }
        hideWorkItem?.cancel()
        hideWorkItem = nil

        if activeItemId == shelfFile.id, let p = panel, p.isVisible, p.alphaValue > 0.9 {
            return
        }

        if pendingItemId == shelfFile.id && showWorkItem != nil {
            return
        }

        showWorkItem?.cancel()
        pendingItemId = shelfFile.id
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.performShow(shelfFile: shelfFile, edge: edge, palette: palette, drawerWidth: drawerWidth)
            }
        }
        showWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func performShow(shelfFile: ShelfFileItem, edge: MountEdge, palette: ThemePalette, drawerWidth: CGFloat, isPinned: Bool = false) {
        pendingItemId = nil
        activeItemId = shelfFile.id

        let url = shelfFile.resolvedURL ?? DropShelfDrawerView.ensureDragURL(for: shelfFile)
        let didStartAccess = shelfFile.bookmarkData != nil ? url.startAccessingSecurityScopedResource() : false
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "icns", "svg"]
        let ext = (shelfFile.fileExtension.isEmpty ? url.pathExtension : shelfFile.fileExtension).lowercased()

        var convertedItem: ClipboardItem? = nil

        // 1. Image preview (downsampled; the full bitmap is never decoded)
        if imageExtensions.contains(ext), let preview = PurahFilePreviewLoader.loadImagePreview(at: url) {
            let byteSize = shelfFile.fileSize > 0 ? shelfFile.fileSize : ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
            convertedItem = ClipboardItem(
                id: shelfFile.id,
                type: .image(
                    filePath: url.path,
                    thumbnailPath: "",
                    pixelWidth: preview.pixelWidth,
                    pixelHeight: preview.pixelHeight,
                    byteSize: byteSize
                )
            )
        }
        // 2. Text / Code / Config preview
        else {
            let textExtensions: Set<String> = [
                "txt", "text", "md", "markdown", "json", "yaml", "yml", "xml", "plist",
                "toml", "csv", "tsv", "swift", "c", "cpp", "h", "hpp", "m", "mm",
                "rs", "go", "py", "rb", "sh", "zsh", "bash", "js", "ts", "jsx", "tsx",
                "html", "css", "scss", "lua", "sql", "env", "conf", "ini", "log",
                "java", "kt", "dart", "gradle", "properties"
            ]
            let byteSize = shelfFile.fileSize > 0 ? shelfFile.fileSize : ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
            // The extension check used to bypass the size gate entirely, so a
            // `.log` of any size was read whole. Always go through the bounded
            // reader.
            if textExtensions.contains(ext) || byteSize <= 512 * 1024,
               let previewText = PurahFilePreviewLoader.loadTextPreview(at: url) {
                convertedItem = ClipboardItem(
                    id: shelfFile.id,
                    type: .text(previewText)
                )
            }
        }

        let view = ClipboardHoverApertureView(
            shelfFile: shelfFile,
            url: url,
            item: convertedItem,
            palette: palette,
            isPinned: isPinned,
            onClosePinned: { [weak self] in
                self?.forceHide()
            }
        )
        presentApertureView(view, edge: edge, drawerWidth: drawerWidth, isInteractive: isPinned)
    }

    private func performShow(
        item: ClipboardItem,
        edge: MountEdge,
        palette: ThemePalette,
        drawerWidth: CGFloat,
        isPinned: Bool = false,
        prefersMarkdown: Bool = false,
        customTitle: String? = nil
    ) {
        pendingItemId = nil
        activeItemId = item.id

        let view = ClipboardHoverApertureView(
            item: item,
            palette: palette,
            isPinned: isPinned,
            prefersMarkdown: prefersMarkdown,
            customTitle: customTitle,
            onClosePinned: { [weak self] in
                self?.forceHide()
            }
        )
        presentApertureView(view, edge: edge, drawerWidth: drawerWidth, isInteractive: isPinned)
    }

    private func presentApertureView(_ view: ClipboardHoverApertureView, edge: MountEdge, drawerWidth: CGFloat, isInteractive: Bool = false) {
        // Resolve destination screen before allocating or attaching hostingView
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }

        let targetPanel = getOrCreatePanel()
        targetPanel.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(
            showInFullScreenSpaces: (boundStore ?? store)?.showInFullScreenSpaces ?? true
        )
        targetPanel.ignoresMouseEvents = !isInteractive
        targetPanel.appearance = ThemeManager.shared.resolvedNSAppearance

        let hostingView = NSHostingView(rootView: view)
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.wantsLayer = true
        targetPanel.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()

        let cornerRadius = CGFloat(ThemeManager.shared.activeThemePack.geometry.drawerOuterRadius)
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.cornerRadius = cornerRadius
        hostingView.layer?.cornerCurve = .continuous
        hostingView.layer?.masksToBounds = true

        let fittingSize = hostingView.fittingSize
        let rawWidth = fittingSize.width.isFinite ? fittingSize.width : 360
        let rawHeight = fittingSize.height.isFinite ? fittingSize.height : 200
        let width = min(max(ceil(rawWidth), 280), 400)
        let height = min(max(ceil(rawHeight), 100), 460)

        // Calculate detached sidecar position right adjacent to the drawer
        let visibleRect = screen.visibleFrame
        let mouseLoc = NSEvent.mouseLocation

        let x: CGFloat = {
            if edge == .left {
                // To the right of the drawer
                return min(visibleRect.minX + drawerWidth + 4.0, visibleRect.maxX - width - 4.0)
            } else {
                // To the left of the drawer
                return max(visibleRect.maxX - drawerWidth - width - 4.0, visibleRect.minX + 4.0)
            }
        }()

        // Vertically centered on mouse cursor, clamped safely within visible screen boundaries
        let rawY = mouseLoc.y - (height / 2.0)
        let y = min(max(rawY, visibleRect.minY + 10.0), visibleRect.maxY - height - 10.0)

        targetPanel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        targetPanel.invalidateShadow()
        // Cancel any residual animator state and present at full opacity synchronously
        // (matching TransientHUDController & PurahContextMenu) so inactive LSUIElement
        // panels never stall at alpha == 0 under NSAnimationContext.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            targetPanel.animator().alphaValue = 1.0
        }
        targetPanel.alphaValue = 1.0
        targetPanel.orderFrontRegardless()
    }

    public func hide(forItemId itemId: String? = nil) {
        if pinnedItemId != nil {
            return
        }
        if let itemId {
            if let pending = pendingItemId, pending != itemId {
                return
            }
            if pendingItemId == nil, let active = activeItemId, active != itemId {
                return
            }
        }
        pendingItemId = nil
        showWorkItem?.cancel()
        showWorkItem = nil
        hideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.performHide()
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    public func forceHide() {
        pinnedItemId = nil
        boundStore?.activePreviewScreenFrame = nil
        panel?.ignoresMouseEvents = true
        showWorkItem?.cancel()
        showWorkItem = nil
        hideWorkItem?.cancel()
        hideWorkItem = nil
        performHide()
    }

    private func performHide() {
        activeItemId = nil
        guard let panel = panel else { return }

        // hide() already debounces by 0.14s; tear down synchronously so no
        // in-flight fade animator can ever race with a rapid re-hover or togglePin().
        panel.alphaValue = 0.0
        panel.orderOut(nil)
        // Immediately drop strong reference to hostingView and image bitmaps to release 100% memory!
        panel.contentView = nil
    }

    private func getOrCreatePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.level = NSWindow.Level(NSWindow.Level.floating.rawValue + 1)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true // Zero mouse hijacking, clicks pass through or stay with parent
        p.collectionBehavior = PurahWorkspaceStore.overlayCollectionBehavior(
            showInFullScreenSpaces: (boundStore ?? store)?.showInFullScreenSpaces ?? true
        )
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false

        self.panel = p
        return p
    }
}
