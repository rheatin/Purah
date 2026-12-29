import SwiftUI
import AppKit
import ImageIO
import PurahCore
import UniformTypeIdentifiers

@MainActor
private enum ClipboardThumbnailCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    static func cachedImage(for thumbPath: String) -> NSImage? {
        cache.object(forKey: thumbPath as NSString)
    }

    static func loadAsync(thumbPath: String, fallbackPath: String) async -> NSImage? {
        let key = thumbPath as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let decoded: CGImage? = await Task.detached(priority: .userInitiated) {
            Self.decodeThumbnailCGImage(atPath: thumbPath)
                ?? Self.decodeThumbnailCGImage(atPath: fallbackPath)
        }.value
        guard let cgImage = decoded else { return nil }
        let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(img, forKey: key)
        return img
    }

    private nonisolated static func decodeThumbnailCGImage(atPath path: String) -> CGImage? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 128
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

private struct ClipboardAsyncThumbnailView: View {
    let thumbPath: String
    let fallbackPath: String
    let size: CGFloat
    let cornerRadius: CGFloat
    let placeholderIconSize: CGFloat
    let placeholderBackground: Color
    let borderColor: Color?

    @State private var loadedImage: NSImage? = nil

    var body: some View {
        let displayImage = loadedImage ?? ClipboardThumbnailCache.cachedImage(for: thumbPath)
        Group {
            if let nsImg = displayImage {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .cornerRadius(cornerRadius)
                    .clipped()
                    .overlay {
                        if let borderColor {
                            RoundedRectangle(cornerRadius: cornerRadius)
                                .stroke(borderColor, lineWidth: 1)
                        }
                    }
            } else {
                Image(systemName: "photo")
                    .font(.system(size: placeholderIconSize))
                    .frame(width: size, height: size)
                    .background(placeholderBackground)
                    .cornerRadius(cornerRadius)
            }
        }
        .task(id: thumbPath) {
            if let cached = ClipboardThumbnailCache.cachedImage(for: thumbPath) {
                loadedImage = cached
                return
            }
            loadedImage = await ClipboardThumbnailCache.loadAsync(
                thumbPath: thumbPath,
                fallbackPath: fallbackPath
            )
        }
    }
}

public struct ClipboardPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "clipboard",
        displayName: "Clipboard",
        systemIcon: "doc.on.clipboard.fill",
        author: "Project Purah",
        version: "0.1.0",
        description: "Zero-memory transient clipboard history, color specialist & disk cache",
        defaultEdge: .left,
        preferredZone: .goldenAction,
        ergonomicWeight: 30.0,
        minLengthRatio: 0.16,
        defaultColorHex: "#FF9F0A",
        defaultDrawerWidth: 260.0,
        category: .lightweight,
        permissions: [.pasteboard, .fileSystem]
    )

    public let state: ClipboardPluginState

    public init(state: ClipboardPluginState = ClipboardPluginState()) {
        self.state = state
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
        state.startListening()
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
        state.stopListening()
    }

    public func dynamicBarColor(context: PurahPluginContext) -> Color? {
        if let latestColor = state.items.first?.type.colorHex {
            return Color(hex: latestColor)
        }
        return nil
    }

    // 1. In-rail view: Host-rendered solid gradient pill
    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        let activeColor = dynamicBarColor(context: context) ?? context.accentColor
        return .solid(color: activeColor, hasContent: true, isGradient: true)
    }

    // 2. Capability Provider: Decomposed Mode
    public var podId: String { "clipboard" }
    public var supportedDrawerModes: Set<PurahDrawerMode> { [.composite, .stepped] }
    public var isDecomposed: Bool { state.isDecomposed }
    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return state.isDecomposed
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        state.isDecomposed = decomposed
        state.save()
        if decomposed { store.ensurePodFitsDecomposedChips(podId: manifest.id) }
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let lines = state.items.prefix(5).map(AIContextFormatter.clipboardLine)
        guard !lines.isEmpty else { return nil }
        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "Recent clipboard items",
            summary: "\(state.items.count) recent item(s)",
            items: Array(lines)
        )
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        [
            PurahAIActionDescriptor(
                actionId: "copy_text",
                podId: manifest.id,
                title: "Copy to Clipboard",
                description: "Copy text to the system clipboard and Clipboard history",
                parameters: [
                    PurahAIActionParameter(name: "text", type: "string", description: "Text to copy", required: true)
                ],
                parametersHint: "text (required)",
                requiresApproval: true
            )
        ]
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        guard actionId == "copy_text" else {
            return .failure("Unknown Clipboard action '\(actionId)'.")
        }
        let text = parameters["text"] ?? parameters["content"] ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure("Clipboard copy requires non-empty text.")
        }
        let item = ClipboardItem(type: .text(text))
        if PurahWorkspaceStore.isTestingEnvironment {
            state.items.insert(item, at: 0)
        } else {
            state.copyItem(item)
        }
        return .success("Copied text to clipboard.")
    }

    public var decomposedPolicy: PurahDecomposedPolicy {
        PurahDecomposedPolicy(
            maxRailItems: state.maxRailItems,
            minChipHeight: 42.0,
            maxChipHeight: 185.0,
            spacing: 2.5,
            overflowStrategy: .smartFold
        )
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return max(state.items.count, 1)
    }
    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        if state.items.isEmpty { return index == 0 ? "clipboard-empty" : nil }
        guard index >= 0 && index < state.items.count else { return nil }
        return "clipboard-\(state.items[index].id)"
    }
    public func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        if state.items.isEmpty { return index == 0 ? "Clipboard Empty" : nil }
        guard index >= 0 && index < state.items.count else { return nil }
        return state.items[index].type.summary
    }
    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        itemId.hasPrefix("clipboard-") || itemId == "clipboard" || itemId == "clipboard_more_items"
    }
    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) {
            return 150.0
        }
        return decomposedPolicy.calculateMinimumHeight(activeCount: state.items.count)
    }
    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat { 280.0 }
    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 380.0 }
    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 320.0, maximum: 520.0)
    }
    /// A clipboard chip is a drawer-sized card, but it is drawn at 290 so the
    /// hover preview can sit beside it instead of on top of it.
    public func steppedDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 290.0 }
    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        if store.isItemPinned(id: "clipboard_more_items") { return true }
        // A pin whose item was deleted or cleared is not a pinned child: the
        // pod stayed docked and could not be retracted with nothing in it.
        let pinned = store.pinnedDrawerItemIds.filter { $0.hasPrefix("clipboard-") }
        guard !pinned.isEmpty else { return false }
        let liveIds = Set(state.items.map { "clipboard-\($0.id)" })
        return pinned.contains { liveIds.contains($0) }
    }

    // 3. Header Accessory & Trailing Tools (Directly integrated into Card Header Row 1)
    public func headerAccessory(context: PurahPluginContext) -> PurahHeaderAccessoryDescriptor? {
        if state.isPaused {
            return .badge("clipboard.pausedBadge".localized, colorHex: "#FF9F0A")
        }
        if state.isFiltering {
            return .badge("\(state.filteredItems.count)/\(state.items.count)", colorHex: "#FF9F0A")
        }
        return .badge("\(state.items.count)", colorHex: "#FF9F0A")
    }

    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        return AnyView(
            PurahHeaderGroup {
                ClipboardPauseButton(
                    state: state,
                    accentColor: ThemeManager.shared.palette.warningAccent,
                    context: context
                )

                if !state.items.isEmpty {
                    ClipboardSearchButton(
                        state: state,
                        accentColor: ThemeManager.shared.palette.warningAccent,
                        context: context
                    )

                    ClipboardClearHistoryButton(state: state, context: context)
                }
            }
        )
    }

    // 4. Stepped Items for SteppedRailContainerView
    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        if state.items.isEmpty {
            return [
                PurahPluginSubItem(
                    id: "clipboard-empty",
                    title: "Clipboard Empty",
                    systemIcon: "doc.on.clipboard",
                    state: .normal,
                    gaugeRatio: nil,
                    gaugeStyle: .solid,
                    tintColorHex: nil,
                    isPinned: context.store.isItemPinned(id: "clipboard-empty")
                )
            ]
        }
        // Return the full list so RailSpatialEngine.resolveSteppedSlice can fold
        // overflow into "+N More" and report visibleSubItemIds cleanly.
        return state.items.map { item in
            let subId = "clipboard-\(item.id)"
            let icon: String = {
                switch item.type {
                case .color: return "paintpalette.fill"
                case .image: return "photo.fill"
                case .text: return "doc.text.fill"
                }
            }()
            let colorHex: String? = {
                if case .color(let hex, _, _, _, _) = item.type {
                    return hex
                }
                return nil
            }()
            return PurahPluginSubItem(
                id: subId,
                title: item.type.summary,
                systemIcon: icon,
                state: .normal,
                gaugeRatio: nil,
                gaugeStyle: .solid,
                tintColorHex: colorHex,
                isPinned: context.isItemPinned(subId)
            )
        }
    }

    // 4b. Merged "+N More" Overview Content (host supplies overviewShell)
    public func makeOverviewDrawerContent(context: PurahPluginContext) -> AnyView? {
        let railIDs = context.visibleSubItemIds
        let overflow: [ClipboardItem]
        if railIDs.isEmpty {
            let visibleCount = max(1, context.store.clipboardMaxRailItems - 1)
            overflow = Array(state.items.dropFirst(visibleCount))
        } else {
            overflow = state.items.filter { !railIDs.contains("clipboard-\($0.id)") }
        }
        let starred = overflow.filter(\.isFavorite)
        let unstarred = overflow.filter { !$0.isFavorite }
        let primaryItems = starred.isEmpty ? unstarred : starred
        let secondaryItems = starred.isEmpty ? [] : unstarred

        return AnyView(
            PurahOverviewList(
                showsHeader: false,
                icon: "doc.on.clipboard.fill",
                title: manifest.displayName,
                count: overflow.count,
                accent: context.accentColor,
                showsBoundary: !starred.isEmpty && !unstarred.isEmpty,
                boundaryTitle: "Recent",
                boundaryColor: context.accentColor,
                primary: {
                    if primaryItems.isEmpty {
                        ClipboardOverviewEmptyLabel(text: "clipboard.empty.subtitle".localized)
                    } else {
                        ForEach(primaryItems) { item in
                            ClipboardOverviewRow(item: item, state: state, context: context)
                        }
                    }
                },
                secondary: {
                    ForEach(secondaryItems) { item in
                        ClipboardOverviewRow(item: item, state: state, context: context)
                    }
                },
                footerCaption: "\(state.items.count) clips"
            )
        )
    }

    // 5. Stepped Drawer View (Single item popout; SteppedRailContainerView renders the in-rail indicator bar)
    public func makeSteppedDrawerView(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId) else { return nil }
        let cleanId = subItemId.replacingOccurrences(of: "clipboard-", with: "")
        let item = state.items.first(where: { $0.id == cleanId || $0.id == subItemId })
        let isPinned = context.isItemPinned(subItemId)
        let drawerState: ItemDrawerState = (context.isExpanded || isPinned) ? .expandedDrawer : .dockedFlush

        return AnyView(
            ClipboardItemDrawerView(
                item: item,
                subItemId: subItemId,
                edge: context.edge,
                state: drawerState,
                isPinned: isPinned,
                height: context.slotHeight,
                pluginState: self.state,
                store: context.store,
                onTogglePin: {
                    withAnimation(PurahMotionPolicy.pin) {
                        context.togglePin(subItemId)
                    }
                }
            )
        )
    }

    // 6. Full Drawer View (Composite)
    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(
            ClipboardFullDrawerView(state: state, context: context)
        )
    }

    // 7. Settings View
    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(
            ClipboardPluginSettingsView(state: state, store: store)
        )
    }

    // MARK: - Cross-Pod Handoff

    public var handoffTargets: [PurahHandoffTarget] {
        [
            PurahHandoffTarget(
                id: "copy",
                title: "handoff.target.copy_to_clipboard".localized,
                systemImage: "doc.on.clipboard",
                acceptedKinds: [.text, .url, .color, .file, .image],
                autoExpandDrawer: false
            )
        ]
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        guard targetId == "copy" else { return false }
        guard state.receiveHandoff(payload) else { return false }
        context.showToast("handoff.copiedToClipboard".localized, "doc.on.clipboard.fill")
        return true
    }

    public static func handoffPayload(
        for item: ClipboardItem,
        state: ClipboardPluginState
    ) -> PurahHandoffPayload? {
        switch item.type {
        case .text(let inlineText):
            let estimatedBytes = item.fullTextByteCount ?? inlineText.utf8.count
            guard estimatedBytes > 0, estimatedBytes <= PurahHandoffPayload.maximumTextBytes else {
                return nil
            }
            let text = state.fullText(for: item) ?? inlineText
            guard text.utf8.count <= PurahHandoffPayload.maximumTextBytes else { return nil }
            guard text.contains(where: { !$0.isWhitespace }) else { return nil }
            if text.utf8.count <= 8_192 {
                // Fast-path check before allocating a trimmed copy: an HTTP(S) URL starts with
                // "http"/"HTTP" after optional whitespace and contains no internal newline.
                let firstNonWS = text.utf8.first(where: { $0 != 0x20 && ($0 < 0x09 || $0 > 0x0D) })
                if firstNonWS == UInt8(ascii: "h") || firstNonWS == UInt8(ascii: "H") || (firstNonWS ?? 0) >= 0x80 {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.contains(where: \.isNewline),
                       let parsed = URL(string: trimmed),
                       let scheme = parsed.scheme?.lowercased(),
                       (scheme == "http" || scheme == "https") {
                        return .url(trimmed, sourcePluginId: "clipboard")
                    }
                }
            }
            return .text(text, sourcePluginId: "clipboard")
        case .image(let path, _, _, _, _):
            guard !path.isEmpty else { return nil }
            return .files([path], kind: .image, sourcePluginId: "clipboard")
        case .color(let hex, _, _, _, _):
            guard !hex.isEmpty else { return nil }
            return .color(hex, sourcePluginId: "clipboard")
        }
    }
}

// MARK: - Clipboard Stepped Item Drawer View
public struct ClipboardItemDrawerView: View {
    public let item: ClipboardItem?
    public let subItemId: String
    public let edge: MountEdge
    public let state: ItemDrawerState
    public let isPinned: Bool
    public let height: CGFloat
    public let pluginState: ClipboardPluginState
    public let store: PurahWorkspaceStore
    public let onTogglePin: () -> Void
    @State private var isHovered: Bool = false

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var drawerShape: UnevenRoundedRectangle {
        // A clipboard sub-item card is drawer-sized rather than chip-sized, so
        // it keeps the composite radius even though it is a stepped view.
        PurahDrawerShape.composite(edge: edge, radius: CGFloat(tokens.geometry.drawerOuterRadius))
    }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    public var body: some View {
        let isExpanded = (state == .expandedDrawer)
        let cardH = max(height, 42.0)
        let itemColor: Color = {
            if let item = item, case .color(let hex, _, _, _, _) = item.type {
                return Color(hex: hex)
            }
            return tokens.warningAccent
        }()
        let barW = CGFloat(store.railBarWidth)
        // Same declared width the click-through hit box uses, so the card and
        // its interactive area cannot drift apart.
        let drawerW: CGFloat = store.capabilityProvider(for: "clipboard")?
            .steppedDrawerWidth(store: store) ?? 290.0

        ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
            // Host (`SteppedRailContainerView`) renders the physical in-rail indicator bar
            Color.clear
                .frame(width: barW, height: isExpanded ? cardH : height)

            if isExpanded {
                steppedCard(cardH: cardH, itemColor: itemColor, drawerW: drawerW)
                    .transition(.move(edge: edge == .right ? .trailing : .leading))
            }
        }
        .frame(height: isExpanded ? cardH : height)
        .animation(state == .expandedDrawer ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit, value: state)
    }

    @ViewBuilder
    private func steppedCard(cardH: CGFloat, itemColor: Color, drawerW: CGFloat) -> some View {
        HStack(spacing: 10) {
            if let item = item {
                switch item.type {
                case .color(let hex, _, _, _, _):
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                        .fill(Color(hex: hex))
                        .frame(width: 32, height: 32)
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .stroke(tokens.innerSpecularBorder, lineWidth: 1)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hex.uppercased())
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("clipboard.hint.hex".localized)
                            .font(.system(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                case .image(let path, let thumbPath, let w, let h, _):
                    ClipboardAsyncThumbnailView(
                        thumbPath: thumbPath,
                        fallbackPath: path,
                        size: 32,
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        placeholderIconSize: 14,
                        placeholderBackground: tokens.hudSecondaryInk.opacity(0.1),
                        borderColor: nil
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "clipboard.imageSize".localized, w, h))
                            .font(tokens.bodyFont(size: 11, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("clipboard.hint.file".localized)
                            .font(.system(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                case .text(let text):
                    let textLineLimit = max(2, Int((cardH - 18.0) / 13.0))
                    let cardPreview = String(text.purahSafeUTF8Prefix(maxBytes: 600))
                    let largeBytes: Int? = item.fullTextByteCount ?? (text.utf8.count > 8_192 ? text.utf8.count : nil)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cardPreview)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(textLineLimit)
                            .foregroundColor(tokens.hudPrimaryInk)
                        if largeBytes == nil, isHovered, !ClipboardTextFormatter.availableActions(for: text).isEmpty {
                            ClipboardFormatPills(
                                text: text,
                                tint: itemColor,
                                onToast: { message, icon in store.onToast?(message, icon) }
                            )
                        } else if let totalBytes = largeBytes {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(tokens.hudSecondaryInk)
                        } else {
                            Text(String(format: "clipboard.hint.text".localized, text.count))
                                .font(.system(size: 9))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                    }
                }
            } else {
                Text("clipboard.empty.title".localized)
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
            }

            Spacer()

            if let item = item {
                let isPreviewPinned = ClipboardHoverPreviewController.shared.pinnedItemId == item.id
                Button {
                    ClipboardHoverPreviewController.shared.togglePin(
                        item: item,
                        edge: edge,
                        palette: palette,
                        drawerWidth: 290.0,
                        store: store
                    )
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Image(systemName: isPreviewPinned ? "eye.fill" : "eye")
                        .font(.system(size: 11))
                        .foregroundColor(isPreviewPinned ? palette.primaryAccent : (tokens.hudPrimaryInk))
                }
                .buttonStyle(.tactile)
                .help(isPreviewPinned ? "Unpin preview" : "Pin interactive preview")
                .accessibilityLabel(isPreviewPinned ? "Unpin preview" : "Pin interactive preview")

            }

            // Gear + pin are the host's: tapping the card already copies, so a
            // separate copy button was a second control for the same action.
            PurahDrawerHeaderTools(
                onSettings: { store.openPluginSettings(id: "clipboard") },
                settingsHelp: String(format: "help.openSettingsNamed".localized, "Clipboard"),
                isPinned: isPinned,
                tintColor: itemColor,
                onTogglePin: onTogglePin
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: drawerW, height: max(cardH, 42.0))
        .liquidDrawerBackground(
            shape: drawerShape,
            accentColor: itemColor
        )
        .onDrag {
            // Tells `EdgeMouseMonitor` a Purah drag is in flight: an in-app drag session
            // delivers no dragged events, so this flag is the only signal the rail has.
            store.isDraggingFromDrawer = true
            if let item = item {
                return makeDragProvider(for: item)
            }
            return NSItemProvider()
        }
        .onTapGesture {
            if let item = item {
                pluginState.copyItem(item)
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                withAnimation(PurahMotionPolicy.drawerExit) {
                    store.activeDrawerItemId = nil
                }
            }
        }
        .onPurahHover { isHovering in
            isHovered = isHovering
            if let item = item {
                if isHovering {
                    ClipboardHoverPreviewController.shared.show(
                        item: item,
                        edge: edge,
                        palette: palette,
                        drawerWidth: 290.0
                    )
                } else {
                    ClipboardHoverPreviewController.shared.hide(forItemId: item.id)
                }
            }
        }
        .onDisappear {
            if let item {
                ClipboardHoverPreviewController.shared.hide(forItemId: item.id)
            }
        }
        .purahContextMenu(store: store) {
            steppedContextEntries()
        }
    }

    private func steppedContextEntries() -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = []
        if let item = item {
            entries.append(.item(PurahDropdownItem(
                id: "clipboard-stepped-favorite",
                title: (item.isFavorite ? "contextMenu.clipboard.unstarItem" : "contextMenu.clipboard.starItem").localized,
                showsCheckmark: false,
                action: {
                    pluginState.toggleFavorite(id: item.id)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )))
            entries.append(.separator("clipboard-stepped-copy-group"))
            entries.append(.item(PurahDropdownItem(
                id: "clipboard-stepped-copy",
                title: "contextMenu.clipboard.copyToClipboard".localized,
                showsCheckmark: false,
                action: {
                    pluginState.copyItem(item)
                    store.onToast?("Copied to Clipboard", nil)
                }
            )))
            if let handoffPayload = ClipboardPlugin.handoffPayload(for: item, state: pluginState),
               let sendToEntry = PurahHandoffRouter.sendToSubmenuEntry(for: handoffPayload, store: store) {
                entries.append(sendToEntry)
            }
            if let css = item.cssColorSnippet {
                entries.append(.item(PurahDropdownItem(
                    id: "clipboard-stepped-copy-css",
                    title: DailyPodsUXCopy.format("contextMenu.clipboard.copyCSSColor", fallback: "Copy CSS Color (%@)", css),
                    showsCheckmark: false,
                    action: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(css, forType: .string)
                        store.onToast?(DailyPodsUXCopy.text("clipboard.copiedCSSColor", fallback: "Copied CSS Color"), nil)
                    }
                )))
            }
            if let snippet = item.swiftUIColorSnippet {
                entries.append(.item(PurahDropdownItem(
                    id: "clipboard-stepped-copy-swift",
                    title: String(format: "contextMenu.clipboard.copySwiftUICode".localized, snippet),
                    showsCheckmark: false,
                    action: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(snippet, forType: .string)
                        store.onToast?("Copied SwiftUI Code", nil)
                    }
                )))
            }
            entries.append(.separator("clipboard-stepped-host-group"))
        }

        entries.append(.item(PurahDropdownItem(
            id: "clipboard-stepped-configure",
            title: String(format: "contextMenu.configure".localized, "Clipboard"),
            systemImage: "gearshape",
            showsCheckmark: false,
            action: { store.openPluginSettings(id: "clipboard") }
        )))
        entries.append(.item(PurahDropdownItem(
            id: "clipboard-stepped-pin",
            title: (isPinned ? "contextMenu.unpinItem" : "contextMenu.pinItem").localized,
            systemImage: isPinned ? "pin.slash" : "pin",
            showsCheckmark: false,
            action: onTogglePin
        )))

        if let item = item {
            entries.append(.separator("clipboard-stepped-delete-group"))
            entries.append(.item(PurahDropdownItem(
                id: "clipboard-stepped-delete",
                title: "contextMenu.clipboard.delete".localized,
                systemImage: "trash",
                isDestructive: true,
                showsCheckmark: false,
                action: {
                    pluginState.deleteItem(id: item.id)
                    store.unpinItem(id: subItemId)
                }
            )))
        }
        return entries
    }

    private func makeDragProvider(for item: ClipboardItem) -> NSItemProvider {
        switch item.type {
        case .text(let fallbackText):
            let full = pluginState.fullText(for: item) ?? fallbackText
            return NSItemProvider(object: full as NSString)
        case .color(let hex, _, _, _, _):
            return NSItemProvider(object: hex as NSString)
        case .image(let path, _, _, _, _):
            return NSItemProvider(contentsOf: URL(fileURLWithPath: path)) ?? NSItemProvider()
        }
    }
}

/// Empty-state label for Clipboard's `+N More` Merged Overview. It is a view
/// so the token comes from the environment instead of a non-view builder.
private struct ClipboardOverviewEmptyLabel: View {
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundColor(PurahSurfaceTokens(colorScheme: colorScheme).hudSecondaryInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
    }
}

/// Compact tactile row rendered inside Clipboard's `+N More` Merged Overview.
private struct ClipboardOverviewRow: View {
    let item: ClipboardItem
    let state: ClipboardPluginState
    let context: PurahPluginContext

    @State private var isHovered: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { context.palette }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    private var rowAccent: Color {
        if item.isFavorite { return tokens.warningAccent }
        if case .color(let hex, _, _, _, _) = item.type { return Color(hex: hex) }
        return context.accentColor
    }

    var body: some View {
        HStack(spacing: 8) {
            switch item.type {
            case .color(let hex, let r, let g, let b, _):
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .fill(Color(hex: hex))
                    .frame(width: 24, height: 24)
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .stroke(tokens.innerSpecularBorder, lineWidth: 0.9)
                    )
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(hex.uppercased())
                        .font(tokens.monoFont(size: 11, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    Text("RGB(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)))")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }

            case .image(let path, let thumbPath, let w, let h, let bytes):
                ClipboardAsyncThumbnailView(
                    thumbPath: thumbPath,
                    fallbackPath: path,
                    size: 26,
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    placeholderIconSize: 12,
                    placeholderBackground: tokens.hudSecondaryInk.opacity(0.12),
                    borderColor: nil
                )
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("clipboard.imageClip".localized)
                        .font(tokens.monoFont(size: 10.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    Text(String(format: "clipboard.imageMeta".localized, w, h, max(bytes / 1024, 1)))
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }

            case .text(let text):
                let rowPreview = String(text.purahSafeUTF8Prefix(maxBytes: 600))
                let largeBytes: Int? = item.fullTextByteCount ?? (text.utf8.count > 8_192 ? text.utf8.count : nil)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(rowPreview)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    Text(
                        largeBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                            ?? String(format: "clipboard.preview.charCount".localized, text.count)
                    )
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                let isPreviewPinned = ClipboardHoverPreviewController.shared.pinnedItemId == item.id
                Button {
                    ClipboardHoverPreviewController.shared.togglePin(
                        item: item,
                        edge: context.edge,
                        palette: palette,
                        drawerWidth: context.drawerWidth,
                        store: context.store
                    )
                    context.performHaptic(.alignment)
                } label: {
                    Image(systemName: isPreviewPinned ? "eye.fill" : "eye")
                        .font(.system(size: 10))
                        .foregroundColor(isPreviewPinned ? palette.primaryAccent : tokens.hudSecondaryInk.opacity(isHovered ? 0.95 : 0.45))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPreviewPinned ? "Unpin preview" : "Pin interactive preview")
                .accessibilityLabel(isPreviewPinned ? "Unpin preview" : "Pin interactive preview")

                Button {
                    state.toggleFavorite(id: item.id)
                    context.performHaptic(.alignment)
                } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 10))
                        .foregroundColor(item.isFavorite ? tokens.warningAccent : (isHovered ? rowAccent : .secondary.opacity(0.45)))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.isFavorite ? "Unstar item" : "Star item")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .purahItemCard(
            accent: rowAccent,
            isHovered: isHovered,
            isActive: false,
            cornerRadius: CGFloat(tokens.geometry.cardRadius)
        )
        .contentShape(Rectangle())
        .onPurahHover { hovering in
            let wasHovered = isHovered
            withAnimation(PurahMotionPolicy.hover) { isHovered = hovering }
            if hovering {
                ClipboardHoverPreviewController.shared.show(
                    item: item,
                    edge: context.edge,
                    palette: palette,
                    drawerWidth: context.drawerWidth
                )
            } else if wasHovered {
                ClipboardHoverPreviewController.shared.hide(forItemId: item.id)
            }
        }
        .onDisappear {
            ClipboardHoverPreviewController.shared.hide(forItemId: item.id)
        }
        .onTapGesture {
            state.copyItem(item)
            context.performHaptic(.levelChange)
            context.showToast("Copied", "checkmark.circle.fill")
            if !context.isPinned {
                context.requestDismiss()
            }
        }
    }
}

// MARK: - Clipboard Full Drawer View (Polished Apple Design with Fuzzy Search)

/// Reorders only on drop, never while dragging.
///
/// `dropEntered` used to move the item as the cursor swept across neighbours,
/// so the order changed mid-flight and settling on "no drop" left the list
/// rearranged. The dragged card now simply previews its target slot, and the
/// move commits in `performDrop` — i.e. only when the release happens inside
/// the clipboard card.
struct ClipboardItemDropDelegate: DropDelegate {
    let targetItem: ClipboardItem
    let state: ClipboardPluginState
    @Binding var draggedItem: ClipboardItem?
    @Binding var dropTargetId: String?

    func dropEntered(info: DropInfo) {
        guard let dragged = draggedItem, dragged.id != targetItem.id else { return }
        dropTargetId = targetItem.id
    }

    func dropExited(info: DropInfo) {
        if dropTargetId == targetItem.id { dropTargetId = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggedItem = nil
            dropTargetId = nil
        }
        guard let dragged = draggedItem, dragged.id != targetItem.id,
              // An aborted drag leaves `draggedItem` set (SwiftUI's `.onDrag`
              // has no end callback), so a later drop of unrelated text would
              // otherwise look like an internal reorder. Confirm the drag
              // pasteboard still carries this item before committing.
              dragged.isPayloadOnDragPasteboard,
              let from = state.items.firstIndex(where: { $0.id == dragged.id }),
              let to = state.items.firstIndex(where: { $0.id == targetItem.id }),
              from != to else { return false }

        withAnimation(PurahMotionPolicy.surfaceSoft) {
            state.moveItem(from: from, to: to)
        }
        return true
    }
}

private extension ClipboardItem {
    /// True when the in-flight drag pasteboard carries this item's payload.
    var isPayloadOnDragPasteboard: Bool {
        let pasteboard = NSPasteboard(name: .drag)
        switch type {
        case .text(let text):
            guard let dragged = pasteboard.string(forType: .string) else { return false }
            if let expectedBytes = fullTextByteCount {
                return dragged.utf8.count == expectedBytes && dragged.hasPrefix(text)
            }
            return dragged == text
        case .color(let hex, _, _, _, _):
            return pasteboard.string(forType: .string) == hex
        case .image(let path, _, _, _, _):
            let urls = pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL] ?? []
            return urls.contains { $0.standardizedFileURL.path == (path as NSString).standardizingPath }
        }
    }
}

public struct ClipboardFullDrawerView: View {
    public let state: ClipboardPluginState
    public let context: PurahPluginContext
    @State private var draggedItem: ClipboardItem? = nil
    @State private var dropTargetId: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        context.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var isCompact: Bool {
        context.slotHeight < 220.0
    }


    public var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 4 : 6) {
            if state.items.isEmpty {
                emptyClipboardView
            } else {
                if state.isPaused {
                    pausedStatusStrip
                }

                let itemsToDisplay = state.filteredItems
                if state.isFiltering && !state.isSearchPresented {
                    activeFilterStrip(matchCount: itemsToDisplay.count)
                }

                if itemsToDisplay.isEmpty {
                    emptySearchView
                } else {
                    let selectedId = state.selectedItemId
                    let referenceNow = Date()
                    // A clipping list is long-form by nature — an overlay
                    // scroller is the only cue that more entries exist.
                    ScrollViewReader { scrollProxy in
                        PurahScrollableBody(indicators: .automatic) {
                            LazyVStack(spacing: isCompact ? 6 : 8) {
                                ForEach(Array(itemsToDisplay.enumerated()), id: \.element.id) { index, item in
                                    ClipboardFullCardRowView(
                                        item: item,
                                        isCompact: isCompact,
                                        isSelected: selectedId == item.id,
                                        shortcutSlot: index < 9 ? (index + 1) : nil,
                                        ageText: item.relativeAgeLabel(relativeTo: referenceNow),
                                        isDropTarget: dropTargetId == item.id,
                                        canReorder: state.searchText.isEmpty && state.selectedFilter == .all,
                                        state: state,
                                        context: context,
                                        palette: palette,
                                        draggedItem: $draggedItem,
                                        dropTargetId: $dropTargetId
                                    )
                                    .id(item.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                        .onChange(of: state.keyboardScrollNonce) { _, _ in
                            if let targetId = state.selectedItemId {
                                withAnimation(PurahMotionPolicy.microLight) {
                                    scrollProxy.scrollTo(targetId, anchor: .center)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(keyboardShortcutsOverlay)
        .onDisappear {
            // Only clear lingering previews when the entire drawer actually dismissed;
            // switching to a stepped card or another pod relies on each row's item-scoped
            // `hide(forItemId:)` so this exit transition never nukes the newly active preview.
            if context.store.activeDrawerPodId == nil && context.store.activeDrawerItemId == nil {
                let ownedIds = Set(state.items.map(\.id))
                if let activeId = ClipboardHoverPreviewController.shared.activeItemId, ownedIds.contains(activeId) {
                    ClipboardHoverPreviewController.shared.hide(forItemId: activeId)
                }
                if let pendingId = ClipboardHoverPreviewController.shared.pendingItemId, ownedIds.contains(pendingId) {
                    ClipboardHoverPreviewController.shared.hide(forItemId: pendingId)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyClipboardView: some View {
        VStack(spacing: 8) {
            Spacer()

            Image(systemName: state.isPaused ? "pause.circle.fill" : "doc.on.clipboard")
                .font(.system(size: isCompact ? 24 : 32, weight: .regular))
                .foregroundColor(tokens.warningAccent)

            Text(
                state.isPaused
                    ? DailyPodsUXCopy.text("clipboard.pausedEmpty.title", fallback: "Clipboard recording is paused")
                    : "clipboard.empty.subtitle".localized
            )
            .font(tokens.displayFont(size: isCompact ? 11.5 : 13, weight: .semibold))
            .tracking(tokens.titleTracking)
            .foregroundColor(tokens.hudPrimaryInk)

            if state.isPaused {
                Button {
                    state.setPaused(false)
                    context.performHaptic(.alignment)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8.5, weight: .bold))
                        Text(DailyPodsUXCopy.text("clipboard.resumeRecording.action", fallback: "Resume Recording"))
                            .font(tokens.displayFont(size: 9.5, weight: .semibold))
                            .tracking(tokens.titleTracking)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .fill(tokens.warningAccent.opacity(0.18))
                    )
                    .foregroundColor(tokens.warningAccent)
                }
                .buttonStyle(.tactile)
                .help("clipboard.resumeRecording.help".localized)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pausedStatusStrip: some View {
        HStack(spacing: 6) {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(tokens.warningAccent)
            Text(DailyPodsUXCopy.text("clipboard.pausedBanner.label", fallback: "Recording paused"))
                .font(tokens.displayFont(size: 9.5, weight: .semibold))
                .tracking(tokens.titleTracking)
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                state.setPaused(false)
                context.performHaptic(.alignment)
            } label: {
                Text(DailyPodsUXCopy.text("clipboard.resumeRecording.short", fallback: "Resume"))
                    .font(tokens.displayFont(size: 9, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.warningAccent)
            }
            .buttonStyle(.plain)
            .help("clipboard.resumeRecording.help".localized)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .fill(tokens.warningAccent.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .stroke(tokens.warningAccent.opacity(0.28), lineWidth: 0.7)
        )
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }

    private func activeFilterStrip(matchCount: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                state.openSearch()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.warningAccent)
                    Text(state.activeFilterSummary)
                        .font(tokens.displayFont(size: 9.5, weight: .semibold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    Text("\(matchCount)/\(state.items.count)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(DailyPodsUXCopy.text("clipboard.search.editFilterHelp", fallback: "Edit search or category filter (⌘F)"))

            Spacer(minLength: 4)

            Button {
                state.clearFilters()
                context.performHaptic(.alignment)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .buttonStyle(.plain)
            .help("clipboard.clearFilters".localized)
            .accessibilityLabel("clipboard.clearFilters".localized)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .fill(tokens.hudPrimaryInk.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: 0.7)
        )
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }

    private var keyboardShortcutsOverlay: some View {
        Group {
            Button("") { state.openSearch() }
                .keyboardShortcut("f", modifiers: .command)
            Button("") { copyQuickSlot(1) }
                .keyboardShortcut("1", modifiers: .command)
            Button("") { copyQuickSlot(2) }
                .keyboardShortcut("2", modifiers: .command)
            Button("") { copyQuickSlot(3) }
                .keyboardShortcut("3", modifiers: .command)
            Button("") { copyQuickSlot(4) }
                .keyboardShortcut("4", modifiers: .command)
            Button("") { copyQuickSlot(5) }
                .keyboardShortcut("5", modifiers: .command)
            Button("") { copyQuickSlot(6) }
                .keyboardShortcut("6", modifiers: .command)
            Button("") { copyQuickSlot(7) }
                .keyboardShortcut("7", modifiers: .command)
            Button("") { copyQuickSlot(8) }
                .keyboardShortcut("8", modifiers: .command)
            Button("") { copyQuickSlot(9) }
                .keyboardShortcut("9", modifiers: .command)
            Button("") {
                if state.toggleFavoriteForSelected() != nil {
                    context.performHaptic(.alignment)
                }
            }
            .keyboardShortcut("d", modifiers: .command)
            Button("") {
                if let deletedId = state.deleteSelectedItem() {
                    context.store.unpinItem(id: "clipboard-\(deletedId)")
                    context.performHaptic(.alignment)
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
    }

    private func copyQuickSlot(_ oneBasedIndex: Int) {
        guard state.copyFilteredItem(at: oneBasedIndex) != nil else { return }
        context.performHaptic(.levelChange)
        context.showToast("handoff.copiedToClipboard".localized, nil)
        if !context.isPinned {
            context.requestDismiss()
        }
    }

    @ViewBuilder
    private var emptySearchView: some View {
        let queryTerm = state.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let labelSubject = queryTerm.isEmpty ? state.selectedFilter.rawValue : queryTerm
        VStack(spacing: isCompact ? 4 : 8) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: isCompact ? 18 : 26))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.6))
            Text(String(format: "clipboard.noResults".localized, labelSubject))
                .font(tokens.displayFont(size: isCompact ? 10.5 : 12, weight: .semibold))
                .tracking(tokens.titleTracking)
                .foregroundColor(tokens.hudSecondaryInk)
            Button {
                state.clearFilters()
            } label: {
                Text("clipboard.clearFilters".localized)
                    .font(.system(size: isCompact ? 9 : 10, weight: .medium))
                    .foregroundColor(palette.primaryAccent)
            }
            .buttonStyle(.tactile)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Static display metrics computed once per text card outside the hover-state boundary.
@MainActor
private struct ClipboardTextCardMetrics: Equatable {
    let preview: String
    let largeBytes: Int?
    let primaryMetaText: String
    let linesMetaText: String?

    init(text: String, fullTextByteCount: Int?) {
        self.preview = Self.boundedPreview(of: text, maxBytes: 320, maxNewlines: 4)
        let large: Int? = fullTextByteCount ?? (text.utf8.count > 8_192 ? text.utf8.count : nil)
        self.largeBytes = large
        if let totalBytes = large {
            self.primaryMetaText = ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
            self.linesMetaText = nil
        } else {
            let charCount = text.count
            let lineCount = Self.utf8LineCount(of: text)
            self.primaryMetaText = String(format: "clipboard.preview.charCount".localized, charCount)
            self.linesMetaText = lineCount > 1
                ? String(format: "clipboard.linesPrefixed".localized, lineCount)
                : nil
        }
    }

    /// Slices at most `maxBytes` UTF-8 bytes and stops after `maxNewlines` line breaks
    /// so CoreText never shapes invisible lines past `.lineLimit(3)`.
    private static func boundedPreview(of text: String, maxBytes: Int, maxNewlines: Int) -> String {
        let prefix = text.purahSafeUTF8Prefix(maxBytes: maxBytes)
        let utf8 = prefix.utf8
        var newlines = 0
        var idx = utf8.startIndex
        while idx < utf8.endIndex {
            if utf8[idx] == 0x0A {
                newlines &+= 1
                if newlines >= maxNewlines {
                    return String(prefix[..<idx])
                }
            }
            idx = utf8.index(after: idx)
        }
        return String(prefix)
    }

    private static func utf8LineCount(of text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let countLines: (UnsafeBufferPointer<UInt8>) -> Int = { buffer in
            guard let base = buffer.baseAddress else { return 0 }
            let total = buffer.count
            var lines = 1
            var offset = 0
            while offset < total {
                guard let found = memchr(base.advanced(by: offset), 0x0A, total &- offset) else {
                    break
                }
                lines &+= 1
                offset = (UnsafeRawPointer(found) - UnsafeRawPointer(base)) &+ 1
            }
            return lines
        }
        if let count = text.utf8.withContiguousStorageIfAvailable(countLines) {
            return count
        }
        return 1 + text.utf8.reduce(into: 0) { count, byte in
            if byte == 0x0A { count &+= 1 }
        }
    }
}

private struct ClipboardReorderDropModifier: ViewModifier {
    let isEnabled: Bool
    let targetItem: ClipboardItem
    let state: ClipboardPluginState
    @Binding var draggedItem: ClipboardItem?
    @Binding var dropTargetId: String?

    func body(content: Content) -> some View {
        if isEnabled {
            content.onDrop(
                of: [.text, .fileURL],
                delegate: ClipboardItemDropDelegate(
                    targetItem: targetItem,
                    state: state,
                    draggedItem: $draggedItem,
                    dropTargetId: $dropTargetId
                )
            )
        } else {
            content
        }
    }
}

private struct ClipboardTextPreviewBlock: View, Equatable {
    let preview: String
    let isCompact: Bool
    let primaryInk: Color

    var body: some View {
        Text(preview)
            .font(.system(size: isCompact ? 10.5 : 11, design: .monospaced))
            .lineLimit(isCompact ? 2 : 3)
            .lineSpacing(isCompact ? 1 : 2)
            .foregroundColor(primaryInk)
            .padding(.trailing, 38)
    }
}

private struct ClipboardTextMetaBlock: View, Equatable {
    let primaryMetaText: String
    let linesMetaText: String?
    let ageText: String
    let isCompact: Bool
    let secondaryInk: Color

    var body: some View {
        HStack(spacing: 4) {
            Text(primaryMetaText)
                .font(.system(size: isCompact ? 8 : 9, design: .monospaced))
                .foregroundColor(secondaryInk)

            if let linesText = linesMetaText {
                Text(linesText)
                    .font(.system(size: isCompact ? 8 : 9, design: .monospaced))
                    .foregroundColor(secondaryInk)
            }

            if !ageText.isEmpty {
                Text("• \(ageText)")
                    .font(.system(size: isCompact ? 8 : 9, design: .monospaced))
                    .foregroundColor(secondaryInk.opacity(0.8))
            }
        }
    }
}

/// Isolated per-card row view for `ClipboardFullDrawerView`.
/// Keeps drag/drop/tap/context-menu and static text metrics outside the hover-state
/// boundary (`ClipboardFullCardSurfaceView`), so hovering/unhovering during scrolling
/// re-renders only this card's lightweight hover surface instead of invalidating the
/// full drawer list or recomputing context menus and character/line counts.
private struct ClipboardFullCardRowView: View {
    let item: ClipboardItem
    let isCompact: Bool
    let isSelected: Bool
    let shortcutSlot: Int?
    let ageText: String
    let isDropTarget: Bool
    let canReorder: Bool
    let state: ClipboardPluginState
    let context: PurahPluginContext
    let palette: ThemePalette
    @Binding var draggedItem: ClipboardItem?
    @Binding var dropTargetId: String?

    var body: some View {
        let textMetrics: ClipboardTextCardMetrics? = {
            if case .text(let text) = item.type {
                return ClipboardTextCardMetrics(text: text, fullTextByteCount: item.fullTextByteCount)
            }
            return nil
        }()

        ClipboardFullCardSurfaceView(
            item: item,
            textMetrics: textMetrics,
            isCompact: isCompact,
            isSelected: isSelected,
            shortcutSlot: shortcutSlot,
            ageText: ageText,
            isDropTarget: isDropTarget,
            state: state,
            context: context,
            palette: palette
        )
        .onDrag {
            if canReorder {
                draggedItem = item
            }
            context.store.isDraggingFromDrawer = true
            return makeDragProvider(for: item)
        }
        .modifier(ClipboardReorderDropModifier(
            isEnabled: canReorder,
            targetItem: item,
            state: state,
            draggedItem: $draggedItem,
            dropTargetId: $dropTargetId
        ))
        .onTapGesture {
            state.copyItem(item)
            context.performHaptic(.levelChange)
            context.showToast("Copied to Clipboard", nil)
            context.requestDismiss()
        }
        .purahContextMenu(store: context.store) {
            clipboardContextEntries(for: item)
        }
    }

    private func clipboardContextEntries(for item: ClipboardItem) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "clipboard-favorite",
                title: (item.isFavorite ? "contextMenu.clipboard.unstarItem" : "contextMenu.clipboard.starItem").localized,
                showsCheckmark: false,
                action: {
                    state.toggleFavorite(id: item.id)
                    context.performHaptic(.alignment)
                }
            )),
            .separator("clipboard-copy-group"),
            .item(PurahDropdownItem(
                id: "clipboard-copy",
                title: "contextMenu.clipboard.copyToClipboard".localized,
                showsCheckmark: false,
                action: {
                    state.copyItem(item)
                    context.showToast("Copied to Clipboard", nil)
                }
            ))
        ]

        if let handoffPayload = ClipboardPlugin.handoffPayload(for: item, state: state),
           let sendToEntry = PurahHandoffRouter.sendToSubmenuEntry(for: handoffPayload, store: context.store) {
            entries.append(sendToEntry)
        }

        if let css = item.cssColorSnippet {
            entries.append(.item(PurahDropdownItem(
                id: "clipboard-copy-css",
                title: DailyPodsUXCopy.format("contextMenu.clipboard.copyCSSColor", fallback: "Copy CSS Color (%@)", css),
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(css, forType: .string)
                    context.showToast(DailyPodsUXCopy.text("clipboard.copiedCSSColor", fallback: "Copied CSS Color"), nil)
                }
            )))
        }

        if let snippet = item.swiftUIColorSnippet {
            entries.append(.item(PurahDropdownItem(
                id: "clipboard-copy-swift",
                title: String(format: "contextMenu.clipboard.copySwiftUICode".localized, snippet),
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet, forType: .string)
                    context.showToast("Copied SwiftUI Code", nil)
                }
            )))
        }

        entries.append(.separator("clipboard-delete-group"))
        entries.append(.item(PurahDropdownItem(
            id: "clipboard-delete",
            title: "contextMenu.clipboard.delete".localized,
            systemImage: "trash",
            isDestructive: true,
            showsCheckmark: false,
            action: {
                state.deleteItem(id: item.id)
                context.store.unpinItem(id: "clipboard-\(item.id)")
            }
        )))
        return entries
    }

    private func handoffPayload(for item: ClipboardItem) -> PurahHandoffPayload? {
        ClipboardPlugin.handoffPayload(for: item, state: state)
    }

    private func makeDragProvider(for item: ClipboardItem) -> NSItemProvider {
        switch item.type {
        case .text(let fallbackText):
            let full = state.fullText(for: item) ?? fallbackText
            return NSItemProvider(object: full as NSString)
        case .color(let hex, _, _, _, _):
            return NSItemProvider(object: hex as NSString)
        case .image(let path, _, _, _, _):
            return NSItemProvider(contentsOf: URL(fileURLWithPath: path)) ?? NSItemProvider()
        }
    }
}

/// Non-observable reference box holding the per-card format-pill settle timer so
/// scheduling or cancelling during 120Hz hover sweeps never triggers a SwiftUI `@State` invalidation.
@MainActor
private final class ClipboardHoverSettleTimer {
    nonisolated(unsafe) private var workItem: DispatchWorkItem?
    private var generation: UInt64 = 0

    deinit {
        workItem?.cancel()
    }

    func schedule(delay: TimeInterval, perform action: @escaping @MainActor () -> Void) {
        workItem?.cancel()
        generation &+= 1
        let expectedGeneration = generation
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == expectedGeneration else { return }
                self.workItem = nil
                action()
            }
        }
        workItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancel() {
        generation &+= 1
        workItem?.cancel()
        workItem = nil
    }
}

private struct ClipboardFullCardSurfaceView: View {
    let item: ClipboardItem
    let textMetrics: ClipboardTextCardMetrics?
    let isCompact: Bool
    let isSelected: Bool
    let shortcutSlot: Int?
    let ageText: String
    let isDropTarget: Bool
    let state: ClipboardPluginState
    let context: PurahPluginContext
    let palette: ThemePalette

    @State private var isHovered: Bool = false
    @State private var settledFormatActions: [ClipboardTextFormatter.Action]? = nil
    @State private var formatSettleTimer = ClipboardHoverSettleTimer()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: isCompact ? 4 : 8) {
            switch item.type {
            case .color(let hex, let r, let g, let b, let a):
                HStack(spacing: isCompact ? 8 : 12) {
                    // Tactile glass swatch
                    RoundedRectangle(cornerRadius: isCompact ? controlRadius : cardRadius, style: .continuous)
                        .fill(Color(hex: hex))
                        .frame(width: isCompact ? 24 : 42, height: isCompact ? 24 : 42)
                        .overlay(
                            RoundedRectangle(cornerRadius: isCompact ? controlRadius : cardRadius, style: .continuous)
                                .stroke(tokens.innerSpecularBorder, lineWidth: 1)
                        )
                        .shadow(color: Color(hex: hex).opacity(0.35), radius: 2, x: 0, y: 1)

                    VStack(alignment: .leading, spacing: isCompact ? 1 : 3) {
                        HStack(spacing: 5) {
                            Text(hex.uppercased())
                                .font(.system(size: isCompact ? 11 : 13, weight: .bold, design: .monospaced))
                                .foregroundColor(tokens.hudPrimaryInk)

                            if !isCompact {
                                Text("COLOR")
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color(hex: hex).opacity(0.2))
                                    .foregroundColor(Color(hex: hex))
                                    .cornerRadius(controlRadius)
                            }
                        }
                        .padding(.trailing, 38)

                        Text("RGB(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)))" + (a < 0.999 ? " • \(Int(a * 100))%" : "") + (ageText.isEmpty ? "" : " • \(ageText)"))
                            .font(.system(size: isCompact ? 8.5 : 9.5, design: .monospaced))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                    Spacer(minLength: 0)

                    // Quick Action Buttons
                    if !isCompact {
                        HStack(spacing: 6) {
                            Button {
                                state.copyItem(item)
                                context.performHaptic(.levelChange)
                                context.showToast("Copied Hex", nil)
                                context.requestDismiss()
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "number")
                                        .font(.system(size: 8.5))
                                    Text("Hex")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                            }
                            .buttonStyle(.tactile)

                            if let snippet = item.swiftUIColorSnippet {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(snippet, forType: .string)
                                    context.performHaptic(.levelChange)
                                    context.showToast("Copied SwiftUI Code", nil)
                                    context.requestDismiss()
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "swift")
                                            .font(.system(size: 8.5))
                                        Text("SwiftUI")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                }
                                .buttonStyle(.tactile)
                                .help(String(format: "help.copyAs".localized, snippet))
                                .accessibilityLabel(String(format: "help.copyAs".localized, snippet))
                            }
                        }
                    } else {
                        Button {
                            state.copyItem(item)
                            context.performHaptic(.levelChange)
                            context.showToast("Copied Hex", nil)
                            context.requestDismiss()
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .buttonStyle(.tactile)
                        .help("clipboard.copyHex".localized)
                    }
                }

            case .image(let path, let thumbPath, let w, let h, let bytes):
                HStack(spacing: isCompact ? 8 : 12) {
                    ClipboardAsyncThumbnailView(
                        thumbPath: thumbPath,
                        fallbackPath: path,
                        size: isCompact ? 28 : 46,
                        cornerRadius: isCompact ? controlRadius : cardRadius,
                        placeholderIconSize: isCompact ? 14 : 18,
                        placeholderBackground: tokens.hudSecondaryInk.opacity(0.12),
                        borderColor: tokens.innerSpecularBorder
                    )

                    VStack(alignment: .leading, spacing: isCompact ? 1 : 3) {
                        HStack(spacing: 5) {
                            Text("clipboard.imageClip".localized)
                                .font(tokens.monoFont(size: isCompact ? 10.5 : 11.5, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)

                            Text("PNG")
                                .font(.system(size: isCompact ? 7.5 : 8.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 3.5)
                                .padding(.vertical, 0.5)
                                .background(tokens.primaryAccent.opacity(0.15))
                                .foregroundColor(tokens.primaryAccent)
                                .cornerRadius(controlRadius)
                        }
                        .padding(.trailing, 38)

                        Text(String(format: "clipboard.imageMeta".localized, w, h, max(bytes / 1024, 1)) + (ageText.isEmpty ? "" : " • \(ageText)"))
                            .font(.system(size: isCompact ? 8.5 : 9.5, design: .monospaced))
                            .foregroundColor(tokens.hudSecondaryInk)

                        if !isCompact {
                            Text("clipboard.hint.hover".localized)
                                .font(.system(size: 8.5))
                                .foregroundColor(isHovered ? palette.primaryAccent : .secondary.opacity(0.8))
                        }
                    }

                    Spacer(minLength: 0)
                }

            case .text(let text):
                let metrics = textMetrics ?? ClipboardTextCardMetrics(text: text, fullTextByteCount: item.fullTextByteCount)
                VStack(alignment: .leading, spacing: isCompact ? 3 : 5) {
                    ClipboardTextPreviewBlock(
                        preview: metrics.preview,
                        isCompact: isCompact,
                        primaryInk: tokens.hudPrimaryInk
                    )
                    .equatable()

                    HStack {
                        ClipboardTextMetaBlock(
                            primaryMetaText: metrics.primaryMetaText,
                            linesMetaText: metrics.linesMetaText,
                            ageText: ageText,
                            isCompact: isCompact,
                            secondaryInk: tokens.hudSecondaryInk
                        )
                        .equatable()

                        Spacer()

                        // Hover swaps the hint for the conversions this text
                        // supports after a brief settle so 120Hz scroll sweeps
                        // never parse JSON/Base64 or churn buttons on brush-past.
                        if let formatActions = settledFormatActions, !formatActions.isEmpty {
                            ClipboardFormatPills(
                                text: text,
                                tint: palette.primaryAccent,
                                precomputedActions: formatActions,
                                onToast: { message, icon in context.showToast(message, icon) }
                            )
                        } else {
                            let slotPrefix = ((isHovered || isSelected) ? shortcutSlot.map { "⌘\($0) • " } : nil) ?? ""
                            Text(slotPrefix + (isHovered ? "Hover for full text • Tap to copy" : (isCompact ? "Tap to copy" : "Click to copy • Drag snippet")))
                                .font(.system(size: isCompact ? 8 : 8.5))
                                .foregroundColor((isHovered || isSelected) ? palette.primaryAccent : .secondary.opacity(0.7))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(isCompact ? 6 : 8)
        .overlay(alignment: .topTrailing) {
            if item.isFavorite {
                RadialGradient(
                    colors: [
                        tokens.warningAccent.opacity(tokens.isDark ? 0.14 : 0.10),
                        .clear
                    ],
                    center: .topTrailing,
                    startRadius: 2,
                    endRadius: 34
                )
                .frame(width: 48, height: 48)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                let isPreviewPinned = ClipboardHoverPreviewController.shared.pinnedItemId == item.id
                Button {
                    ClipboardHoverPreviewController.shared.togglePin(
                        item: item,
                        edge: context.edge,
                        palette: palette,
                        drawerWidth: context.drawerWidth,
                        store: context.store
                    )
                    context.performHaptic(.alignment)
                } label: {
                    Image(systemName: isPreviewPinned ? "eye.fill" : "eye")
                        .font(.system(size: isCompact ? 9 : 10.5))
                        .foregroundColor(isPreviewPinned ? palette.primaryAccent : tokens.hudSecondaryInk.opacity(isHovered ? 0.95 : 0.45))
                        .frame(width: isCompact ? 18 : 20, height: isCompact ? 18 : 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPreviewPinned ? "Unpin preview" : "Pin interactive preview")
                .accessibilityLabel(isPreviewPinned ? "Unpin preview" : "Pin interactive preview")

                Button {
                    state.toggleFavorite(id: item.id)
                    context.performHaptic(.alignment)
                } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .font(.system(size: isCompact ? 9 : 10.5))
                        .foregroundColor(item.isFavorite ? tokens.warningAccent : (isHovered ? palette.primaryAccent : .clear))
                        .scaleEffect(item.isFavorite ? 1.05 : 1.0)
                        .animation(PurahMotionPolicy.hover, value: item.isFavorite)
                        .frame(width: isCompact ? 18 : 20, height: isCompact ? 18 : 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.isFavorite ? "Unstar item" : "Star item (keep permanently)")
                .accessibilityLabel(item.isFavorite ? "Unstar item" : "Star item (keep permanently)")
            }
            .padding(isCompact ? 3 : 4)
        }
        .purahItemCard(
            accent: item.isFavorite ? tokens.warningAccent : palette.primaryAccent,
            isHovered: isHovered,
            isActive: false,
            isSelected: isSelected,
            cornerRadius: cardRadius
        )
        // Drop target only while a card is actually in flight, so the static
        // list never shows a stray highlight.
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: cardRadius)
                    .stroke(palette.primaryAccent, lineWidth: 1.6)
                    .allowsHitTesting(false)
            }
        }
        .scaleEffect(isDropTarget ? 0.985 : 1.0)
        .contentShape(Rectangle())
        .onPurahHover { isHovering in
            let wasHovered = isHovered
            isHovered = isHovering
            formatSettleTimer.cancel()
            if isHovering {
                ClipboardHoverPreviewController.shared.show(
                    item: item,
                    edge: context.edge,
                    palette: palette,
                    drawerWidth: context.drawerWidth
                )
                if case .text(let text) = item.type,
                   (textMetrics?.largeBytes ?? item.fullTextByteCount) == nil,
                   text.utf8.count <= 8_192 {
                    formatSettleTimer.schedule(delay: 0.06) {
                        guard isHovered else { return }
                        let actions = ClipboardTextFormatter.availableActions(for: text)
                        if !actions.isEmpty {
                            settledFormatActions = actions
                        }
                    }
                }
            } else if wasHovered {
                if settledFormatActions != nil {
                    settledFormatActions = nil
                }
                ClipboardHoverPreviewController.shared.hide(forItemId: item.id)
            }
        }
        .onDisappear {
            formatSettleTimer.cancel()
            if settledFormatActions != nil {
                settledFormatActions = nil
            }
            if isHovered {
                isHovered = false
            }
            ClipboardHoverPreviewController.shared.hide(forItemId: item.id)
        }
    }
}

// MARK: - Clipboard Plugin Settings View (100% English)
public struct ClipboardPluginSettingsView: View {
    public let state: ClipboardPluginState
    public let store: PurahWorkspaceStore

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    public init(state: ClipboardPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let isStacked = store.isInSharedMajorPod(podId: "clipboard")

            // Card 1: Rail Chip Capacity (shown when stepped mode is active)
            if !isStacked && state.isDecomposed {
                PurahPluginSettingsCard(
                    title: "Clipboard Sidecar & Rail Chips",
                    subtitle: "Manage physical rail chip decomposition and capacity",
                    icon: "doc.on.clipboard.fill",
                    iconColor: palette.primaryAccent
                ) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("clipboard.maxInRailItems".localized)
                                .font(tokens.monoFont(size: 11, weight: .semibold))
                            Spacer()
                            Text(String(format: "clipboard.chipCount".localized, store.clipboardMaxRailItems))
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(tokens.warningAccent)
                        }

                        Slider(value: Binding(
                            get: { Double(store.clipboardMaxRailItems) },
                            set: {
                                store.clipboardMaxRailItems = Int($0)
                                state.maxRailItems = Int($0)
                                state.save()
                                store.savePersistentState()
                            }
                        ), in: 2...8, step: 1)
                        .accessibilityLabel("clipboard.maxInRailItems".localized)

                        Text("clipboard.maxInRailItems.desc".localized)
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .padding(9)
                    .background(tokens.hudPrimaryInk.opacity(0.025))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(palette.borderColor.opacity(0.15), lineWidth: 0.8)
                    )
                }
            }

            // Card 2: Privacy & Recording Controls
            PurahPluginSettingsCard(
                title: "clipboard.privacy.title".localized,
                subtitle: "clipboard.privacy.subtitle".localized,
                icon: "hand.raised.fill",
                iconColor: tokens.warningAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("clipboard.pauseRecording.title".localized)
                                .font(tokens.bodyFont(size: 11, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("clipboard.pauseRecording.desc".localized)
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: Binding(
                            get: { state.isPaused },
                            set: { state.setPaused($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityLabel("clipboard.pauseRecording.title".localized)
                    }

                    Divider()
                        .opacity(0.3)

                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("clipboard.excludePasswordManagers.title".localized)
                                .font(tokens.bodyFont(size: 11, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("clipboard.excludePasswordManagers.desc".localized)
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: Binding(
                            get: { state.excludePasswordManagers },
                            set: { state.updateExcludePasswordManagers($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityLabel("clipboard.excludePasswordManagers.title".localized)
                    }
                }
            }

            // Card 3: Storage Policy Section
            PurahStoragePolicySection(
                retention: Binding(
                    get: { state.retentionPeriod },
                    set: { state.updateRetention($0) }
                ),
                quota: Binding(
                    get: { state.diskQuota },
                    set: { state.updateDiskQuota($0) }
                ),
                autoPrune: Binding(
                    get: { state.autoPruneOnQuota },
                    set: { state.updateAutoPrune($0) }
                ),
                fileStorage: PurahPluginFileStorage(pluginId: "clipboard"),
                onClearAll: {
                    // `clearAll` already deletes the removed items' image and
                    // thumbnail files. Also wiping the image directories — as
                    // this used to — took the favourites with it, on a button
                    // labelled "Clear Unstarred".
                    state.clearAll()
                    for id in store.pinnedDrawerItemIds where id.hasPrefix("clipboard-") {
                        store.unpinItem(id: id)
                    }
                }
            )
        }
    }
}


// MARK: - Header Pause & Search

struct ClipboardPauseButton: View {
    let state: ClipboardPluginState
    let accentColor: Color
    let context: PurahPluginContext

    var body: some View {
        let helpText = state.isPaused
            ? "clipboard.resumeRecording.help".localized
            : "clipboard.pauseRecording.help".localized
        PurahHeaderButton(
            systemImage: state.isPaused ? "play.fill" : "pause.fill",
            help: helpText,
            tint: accentColor,
            isActive: state.isPaused
        ) {
            state.togglePaused()
            context.performHaptic(.alignment)
        }
    }
}

/// Deleting the whole unpinned history is bulk and irreversible, so the
/// trash arms on the first click and acts on the second.
struct ClipboardClearHistoryButton: View {
    let state: ClipboardPluginState
    let context: PurahPluginContext
    private let injectedArmer: PurahTwoTapDestructiveArmer?

    @State private var ownedArmer = PurahTwoTapDestructiveArmer()

    init(
        state: ClipboardPluginState,
        context: PurahPluginContext,
        armer: PurahTwoTapDestructiveArmer? = nil
    ) {
        self.state = state
        self.context = context
        self.injectedArmer = armer
    }

    private var activeArmer: PurahTwoTapDestructiveArmer {
        injectedArmer ?? ownedArmer
    }

    func performTap() {
        activeArmer.handleTap(onArm: emitArmHint, onConfirm: clearUnstarredHistory)
    }

    private func emitArmHint() {
        context.performHaptic(.alignment)
        context.showToast("destructive.tapAgainToast".localized, "trash.fill")
    }

    private func clearUnstarredHistory() {
        state.clearHistory(keepFavorites: true)
        context.performHaptic(.levelChange)
        context.showToast("Cleared unstarred clipboard items", "trash")
    }

    var body: some View {
        PurahHeaderDestructiveConfirmButton(
            armer: activeArmer,
            restingHelp: "Clear unpinned clipboard history (keeps starred items) — \("destructive.twoTapHelp".localized)",
            armedHelp: "destructive.confirmClearHelp".localized,
            onArm: emitArmHint,
            onConfirm: clearUnstarredHistory
        )
    }
}

/// The clipboard's magnifier. Search used to be a full-width row inside the
/// drawer — 30pt of a 150pt card, always visible, used some of the time. It
/// opens from the header instead, next to the delete button, and the drawer
/// gets its height back.
struct ClipboardSearchButton: View {
    @Bindable var state: ClipboardPluginState
    let accentColor: Color
    let context: PurahPluginContext

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    var body: some View {
        PurahHeaderButton(
            systemImage: "magnifyingglass",
            help: DailyPodsUXCopy.text("clipboard.search.helpShortcut", fallback: "Search clips, colors, hex…  ⌘F"),
            tint: accentColor,
            isActive: state.isSearchPresented || state.isFiltering
        ) {
            if state.isSearchPresented {
                state.closeSearch()
            } else {
                state.openSearch()
            }
        }
        .popover(isPresented: $state.isSearchPresented, arrowEdge: .bottom) {
            ClipboardSearchPanel(state: state, accentColor: accentColor, context: context)
        }
    }
}

private struct ClipboardSearchPanel: View {
    @Bindable var state: ClipboardPluginState
    let accentColor: Color
    let context: PurahPluginContext
    @Environment(\.colorScheme) private var colorScheme

    @FocusState private var isQueryFocused: Bool

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private func commitSelectedClip() {
        guard state.copySelectedOrFirst() != nil else { return }
        context.performHaptic(.levelChange)
        context.showToast("handoff.copiedToClipboard".localized, nil)
        state.closeSearch()
        if !context.isPinned {
            context.requestDismiss()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accentColor)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        state.searchFocusNonce &+= 1
                        isQueryFocused = true
                    }

                TextField("Search clips, colors, hex...", text: $state.searchText)
                    .textFieldStyle(.plain)
                    .font(tokens.bodyFont(size: 11.5, weight: .regular))
                    .focused($isQueryFocused)
                    .onSubmit {
                        commitSelectedClip()
                    }

                if !state.searchText.isEmpty {
                    Button {
                        state.searchText = ""
                        state.searchFocusNonce &+= 1
                        isQueryFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        state.searchFocusNonce &+= 1
                        isQueryFocused = true
                    }
            }
            .purahRecessedWell(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                isFocused: isQueryFocused,
                accentColor: accentColor
            )
            .purahAutoFocusTextField(trigger: state.searchFocusNonce, selectAll: true)

            HStack(spacing: 4) {
                ForEach(ClipboardCategoryFilter.allCases) { filter in
                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.selectedFilter = filter
                            state.syncSelectionForActiveFilter()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: filter.iconName)
                                .font(.system(size: 8.5))
                            Text(filter.rawValue)
                                .font(tokens.displayFont(size: 9.5, weight: .medium))
                                .tracking(tokens.titleTracking)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(state.selectedFilter == filter
                                      ? accentColor.opacity(0.2)
                                      : tokens.hudPrimaryInk.opacity(0.04))
                        )
                        .foregroundColor(state.selectedFilter == filter ? accentColor : .secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Text("\(state.filteredItems.count)/\(state.items.count)")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)

                Text(DailyPodsUXCopy.text("clipboard.search.keyboardHint", fallback: "↑↓ Select · Return Copy"))
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                    .lineLimit(1)

                Spacer(minLength: 0)

                if state.isFiltering {
                    Button {
                        state.clearFilters()
                        state.syncSelectionForActiveFilter()
                    } label: {
                        Text("clipboard.clearFilters".localized)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .frame(width: 300)
        .purahSearchFieldNavigation(
            isEnabled: true,
            onMoveUp: { _ = state.selectOffset(-1) },
            onMoveDown: { _ = state.selectOffset(1) }
        )
        .onChange(of: state.searchText) { _, _ in
            state.syncSelectionForActiveFilter()
        }
        .onExitCommand {
            if !state.searchText.isEmpty {
                state.searchText = ""
                state.syncSelectionForActiveFilter()
            } else {
                state.closeSearch()
            }
        }
        .onAppear {
            isQueryFocused = true
            state.syncSelectionForActiveFilter()
        }
    }
}


// MARK: - Text Conversion Pills

/// The way into `ClipboardTextFormatter`, shown only while the card is hovered.
///
/// A permanent glyph was tried twice and failed twice: in the preview's leading
/// edge it read as a thumbnail and pushed the text inwards, and in the corner
/// it joined the eye and the star to sit on top of the first line — and a bare
/// arrow never said what it would do anyway. Here it costs nothing at rest and
/// names the conversion it offers.
struct ClipboardFormatPills: View {
    let text: String
    var tint: Color = .secondary
    var precomputedActions: [ClipboardTextFormatter.Action]? = nil
    var onToast: ((String, String?) -> Void)? = nil
    @State private var hasMountedMoreDropdown = false
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private static let detectedSet: Set<ClipboardTextFormatter.Action> = [
        .prettyJSON, .minifyJSON, .decodeBase64, .decodePercent
    ]

    var body: some View {
        let all = precomputedActions ?? ClipboardTextFormatter.availableActions(for: text)
        let shown = Array(all.filter { Self.detectedSet.contains($0) }.prefix(2))

        HStack(spacing: 4) {
            ForEach(shown, id: \.self) { action in
                Button {
                    apply(action)
                } label: {
                    Text(action.shortTitle)
                        .font(tokens.displayFont(size: 7.5, weight: .semibold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(tint)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(tint.opacity(0.14)))
                        .overlay(Capsule().stroke(tint.opacity(0.35), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .help(action.title)
                .accessibilityLabel(action.title)
            }

            // The encoders and the YAML/TOML pair do not earn a pill of their
            // own — they are still one click away. Mount `PurahDropdown` lazily
            // on first click so hovering across cards while scrolling avoids
            // installing and tearing down Combine/PreferenceKey dropdown state.
            if all.count > shown.count {
                if hasMountedMoreDropdown {
                    PurahDropdown(
                        entries: all.map { action in
                            .item(PurahDropdownItem(
                                id: action.rawValue,
                                title: action.title,
                                action: { apply(action) }
                            ))
                        },
                        presentation: .inline(expandsUpward: true),
                        panelWidth: 180,
                        panelMaxHeight: 260,
                        startsExpanded: true
                    ) {
                        moreEllipsisLabel
                    }
                    .fixedSize()
                    .help("More conversions")
                    .accessibilityLabel("More conversions")
                } else {
                    Button {
                        hasMountedMoreDropdown = true
                    } label: {
                        moreEllipsisLabel
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("More conversions")
                    .accessibilityLabel("More conversions")
                }
            }
        }
    }

    private var moreEllipsisLabel: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 7.5, weight: .semibold))
            .foregroundColor(tint)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1)
    }

    private func apply(_ action: ClipboardTextFormatter.Action) {
        guard let output = ClipboardTextFormatter.output(of: action, for: text) else {
            onToast?("Could not \(action.title.lowercased())", "exclamationmark.triangle")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        onToast?("\(action.title) · copied", nil)
    }
}
