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
    public var onClosePinned: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(item: ClipboardItem, palette: ThemePalette, isPinned: Bool = false, onClosePinned: (() -> Void)? = nil) {
        self.item = item
        self.shelfFile = nil
        self.shelfURL = nil
        self.palette = palette
        self.isPinned = isPinned
        self.onClosePinned = onClosePinned
    }

    public init(shelfFile: ShelfFileItem, url: URL, item: ClipboardItem? = nil, palette: ThemePalette, isPinned: Bool = false, onClosePinned: (() -> Void)? = nil) {
        self.item = item
        self.shelfFile = shelfFile
        self.shelfURL = url
        self.palette = palette
        self.isPinned = isPinned
        self.onClosePinned = onClosePinned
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

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.fill")
                    .foregroundColor(tokens.warningAccent)
                    .font(.caption)
                Text(shelfFile?.name ?? "Text Snippet Full Preview")
                    .font(tokens.monoFont(size: 12, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                Spacer()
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
    private weak var boundStore: PurahWorkspaceStore? = nil

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var activeItemId: String?
    @ObservationIgnored private var pendingItemId: String?
    @ObservationIgnored private var showWorkItem: DispatchWorkItem?
    @ObservationIgnored private var hideWorkItem: DispatchWorkItem?
    @ObservationIgnored private var presentationGeneration: UInt64 = 0

    private init() {}

    public func isPinned(id: String) -> Bool {
        pinnedItemId == id
    }

    public func togglePin(item: ClipboardItem, edge: MountEdge, palette: ThemePalette, drawerWidth: CGFloat, store: PurahWorkspaceStore? = nil) {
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
            performShow(item: item, edge: edge, palette: palette, drawerWidth: drawerWidth, isPinned: true)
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

    public func show(item: ClipboardItem, edge: MountEdge, palette: ThemePalette, drawerWidth: CGFloat, dwell: TimeInterval = 0.12) {
        if pinnedItemId != nil {
            return
        }
        hideWorkItem?.cancel()
        hideWorkItem = nil

        if activeItemId == item.id, panel?.isVisible == true {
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
                self?.performShow(item: item, edge: edge, palette: palette, drawerWidth: drawerWidth)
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

        if activeItemId == shelfFile.id, panel?.isVisible == true {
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

    private func performShow(item: ClipboardItem, edge: MountEdge, palette: ThemePalette, drawerWidth: CGFloat, isPinned: Bool = false) {
        pendingItemId = nil
        activeItemId = item.id

        let view = ClipboardHoverApertureView(
            item: item,
            palette: palette,
            isPinned: isPinned,
            onClosePinned: { [weak self] in
                self?.forceHide()
            }
        )
        presentApertureView(view, edge: edge, drawerWidth: drawerWidth, isInteractive: isPinned)
    }

    private var shouldSkipWindowFadeAnimation: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || CGDisplayIsAsleep(CGMainDisplayID()) != 0
            || CGDisplayIsActive(CGMainDisplayID()) == 0
    }

    private func presentApertureView(_ view: ClipboardHoverApertureView, edge: MountEdge, drawerWidth: CGFloat, isInteractive: Bool = false) {
        presentationGeneration &+= 1
        let targetPanel = getOrCreatePanel()
        targetPanel.ignoresMouseEvents = !isInteractive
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
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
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

        let wasVisible = targetPanel.isVisible
        let gen = presentationGeneration
        targetPanel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        targetPanel.invalidateShadow()
        if !wasVisible {
            targetPanel.alphaValue = 0.0
        }
        targetPanel.orderFrontRegardless()

        if isInteractive || shouldSkipWindowFadeAnimation {
            // A pinned preview is a direct response to a click. Fading it in
            // makes the panel briefly untouchable and lets a busy main thread
            // leave it at alpha 0; show it at full opacity immediately.
            // Also skip implicit window alpha animation under Reduce Motion or
            // when the display is asleep/inactive so CVDisplayLink never stalls it.
            targetPanel.alphaValue = 1.0
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.16
                context.allowsImplicitAnimation = true
                targetPanel.animator().alphaValue = 1.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // If this non-pinned preview was hidden or superseded while fading in,
                    // guarantee it never lingers ordered-in at alpha == 0.
                    if self.presentationGeneration != gen && self.activeItemId == nil && self.pinnedItemId == nil {
                        self.panel?.alphaValue = 0.0
                        self.panel?.orderOut(nil)
                        self.panel?.contentView = nil
                    }
                }
            })
        }
    }

    public func hide() {
        if pinnedItemId != nil {
            return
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
        presentationGeneration &+= 1
        pinnedItemId = nil
        boundStore?.activePreviewScreenFrame = nil
        panel?.ignoresMouseEvents = true
        showWorkItem?.cancel()
        showWorkItem = nil
        hideWorkItem?.cancel()
        hideWorkItem = nil
        performHide(immediate: true)
    }

    private func performHide(immediate: Bool = false) {
        activeItemId = nil
        guard let panel = panel else { return }

        // If immediate, already effectively invisible (alpha == 0), or fade
        // animations are disabled (Reduce Motion / asleep display), tear down
        // synchronously so an alpha=0 window never lingers ordered-in on screen.
        if immediate || !panel.isVisible || panel.alphaValue <= 0.01 || shouldSkipWindowFadeAnimation {
            panel.alphaValue = 0.0
            panel.orderOut(nil)
            panel.contentView = nil
            return
        }

        let gen = presentationGeneration
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.allowsImplicitAnimation = true
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self, self.presentationGeneration == gen, self.activeItemId == nil else { return }
                self.panel?.alphaValue = 0.0
                self.panel?.orderOut(nil)
                // Immediately drop strong reference to hostingView and image bitmaps to release 100% memory!
                self.panel?.contentView = nil
            }
        })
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
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false

        self.panel = p
        return p
    }
}
