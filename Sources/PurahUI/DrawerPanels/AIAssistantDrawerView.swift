// Sources/PurahUI/DrawerPanels/AIAssistantDrawerView.swift
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PurahCore

private struct AIContentColumnWidthPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
private struct AIContentColumnHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Composite Full Drawer View
public struct AIAssistantDrawerView: View {
    @Bindable public var state: AIAssistantPluginState
    public let store: PurahWorkspaceStore

    public init(state: AIAssistantPluginState, store: PurahWorkspaceStore) {
        self.state = state
        self.store = store
    }

    /// Builds a validated cross-pod handoff payload for an AI reply.
    public static func replyHandoffPayload(
        text: String,
        roleTitle: String? = nil
    ) -> PurahHandoffPayload? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return PurahHandoffPayload(
            kind: .text,
            text: trimmed,
            title: roleTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? roleTitle : nil,
            sourcePluginId: "ai"
        ).validated()
    }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    public var body: some View {
        let isPinned = store.isItemPinned(id: "ai")
        let role = state.selectedRole
        let isTransform = AIRoleCapabilityPolicy.resolve(for: role).tier == .transform
        GeometryReader { geo in
            ZStack {
                if isTransform {
                    AIAssistantRoleWorkbenchView(
                        role: role,
                        state: state,
                        store: store,
                        showRoleSwitcher: true,
                        isPinned: isPinned,
                        cardHeight: geo.size.height,
                        onTogglePin: {
                            withAnimation(PurahMotionPolicy.pin) {
                                store.togglePinItem(id: "ai")
                            }
                        }
                    )
                } else {
                    AIAssistantThreadView(
                        role: role,
                        state: state,
                        store: store,
                        cardHeight: geo.size.height
                    )
                }

                if state.isShowingHistoryPanel {
                    AISearchAndSavedOverlayView(state: state, store: store)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(20)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onChange(of: store.activeDrawerPodId) { _, newPodId in
                if newPodId != "ai", !isPinned, !state.isStreaming, state.selectedRole.isTransform {
                    state.returnToAssistantTimeline()
                }
            }
        }
    }
}

// MARK: - Stepped Mini-Drawer View (Decomposed Mode)
public struct AIAssistantSteppedDrawerView: View {
    public let role: AIRolePreset
    @Bindable public var state: AIAssistantPluginState
    public let context: PurahPluginContext
    public let minChipHeight: CGFloat

    @State private var roleInput: String = ""
    @State private var roleOutput: String = ""
    @State private var rawSteppedStream: String = ""
    @State private var isRoleRunning: Bool = false
    @State private var isSteppedDropTargeted: Bool = false
    @State private var isContentHovered: Bool = false
    @State private var measuredContentWidth: CGFloat? = nil
    @State private var measuredContentHeight: CGFloat? = nil
    @State private var currentStreamTask: Task<Void, Never>? = nil
    @State private var currentRunID = UUID()
    @FocusState private var isSteppedInputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(role: AIRolePreset, state: AIAssistantPluginState, context: PurahPluginContext, minChipHeight: CGFloat) {
        self.role = role
        self.state = state
        self.context = context
        self.minChipHeight = minChipHeight
    }

    public init(action: AIQuickActionType, state: AIAssistantPluginState, context: PurahPluginContext, minChipHeight: CGFloat) {
        self.role = AIRolePreset.from(action: action)
        self.state = state
        self.context = context
        self.minChipHeight = minChipHeight
    }

    private var palette: ThemePalette { ThemeManager.shared.palette }
    /// The chip sits on the same themed card as every other pod now, so text
    /// follows the palette instead of assuming a dark navy background.
    private var ink: Color { tokens.hudPrimaryInk }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    public var body: some View {
        let subItemId = "ai-\(role.id)"
        let isPinned = context.isItemPinned(subItemId)
        let isExpanded = context.isExpanded || isPinned
        let barW = CGFloat(context.store.railBarWidth)
        let slotH = context.slotHeight
        let cardH = PurahSteppedCardMetrics.cardHeight(slotHeight: slotH, minChipHeight: minChipHeight)
        let drawerW = context.drawerWidth
        let edge = context.edge
        let roleColor = Color(hex: role.colorHex)
        let scale = PurahSteppedCardMetrics.rowScale(cardHeight: cardH)
        let iconSize = 26 * scale
        let font = 10 * scale
        let previewFont = NSFont.systemFont(ofSize: font)
        let availableHeight = max(measuredContentHeight ?? (cardH - 4), 0)
        let lineH = AIChipTextOverflow.lineHeight(font: previewFont, lineSpacing: 2)
        let maxLines = max(1, Int(floor(availableHeight / lineH)))
        let isPreviewPinned = ClipboardHoverPreviewController.shared.isPinned(id: "ai-\(role.id)")
        // The eye stays mounted while its panel is pinned: clearing the answer
        // would otherwise unmount the only control that can unpin it.
        let showsInlineTools = isRoleRunning || !roleOutput.isEmpty || isPreviewPinned
        let headerToolsWidth = 2 * PurahHeaderMetrics.hitSize + PurahHeaderMetrics.groupSpacing + 4
        let inlineToolsWidth = showsInlineTools ? 32 + 12 * scale : 0
        let contentW = max(drawerW - 30 - iconSize - 12 * scale - headerToolsWidth - inlineToolsWidth, 1)
        let previewItem = ClipboardItem(id: "ai-\(role.id)", type: .text(roleOutput))
        let chipPreview = QuickNotesMarkdownHelper.inlinePreviewAttributedString(
            from: roleOutput,
            fontSize: font,
            ink: ink,
            accentColor: roleColor.adaptiveInk(for: colorScheme)
        )
        let isPreviewAvailable: Bool = {
            guard !isRoleRunning, !roleOutput.isEmpty else { return false }
            // The arithmetic estimate is only the pre-measurement fallback.
            // Once SwiftUI reports the content column's real width, use that.
            return AIChipTextOverflow.isTruncated(
                text: chipPreview.plainText.isEmpty ? roleOutput : chipPreview.plainText,
                width: measuredContentWidth ?? contentW,
                font: previewFont,
                lineSpacing: 2,
                maxLines: maxLines
            )
        }()
        // A pointer already resting on the card never re-fires onHover, so a run
        // that finishes under the cursor would never open the preview.
        let refreshPreview: (Bool) -> Void = { hovering in
            if hovering && isPreviewAvailable {
                ClipboardHoverPreviewController.shared.show(
                    item: previewItem,
                    edge: edge,
                    palette: palette,
                    drawerWidth: drawerW,
                    dwell: 0.4,
                    prefersMarkdown: true,
                    customTitle: role.title
                )
            } else {
                ClipboardHoverPreviewController.shared.hide(forItemId: "ai-\(role.id)")
            }
        }

        let activeBarH = isExpanded ? cardH : slotH
        ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
            // Host owns the in-rail indicator bar; only overlay the activity sweep when this role is running
            ZStack(alignment: .top) {
                Color.clear
                    .frame(width: barW, height: activeBarH)

                if isRoleRunning {
                    PurahActivitySweepView(isAnimated: !reduceMotion)
                        .frame(width: barW, height: activeBarH)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: barW, height: activeBarH)

            // 2. Expanded Floating Role Stepped Card (1:1 Co-Planar Height)
            if isExpanded {
                HStack(alignment: .center, spacing: 6 * scale) {
                    // Same 26pt tinted icon block every chip leads with.
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius) * scale, style: .continuous)
                        .fill(roleColor.opacity(0.18))
                        .frame(width: iconSize, height: iconSize)
                        .overlay(
                            Image(systemName: role.systemIcon)
                                .font(.system(size: 14 * scale, weight: .semibold))
                                .foregroundColor(roleColor)
                        )

                    ZStack(alignment: .leading) {
                        if roleOutput.isEmpty && !isRoleRunning {
                            // Input / Drop Box
                            HStack(spacing: 4) {
                                TextField(
                                    String(format: "ai.stepped.inputPlaceholder".localized, role.title),
                                    text: $roleInput
                                )
                                .textFieldStyle(.plain)
                                .font(tokens.bodyFont(size: 11 * scale, weight: .regular))
                                .foregroundColor(ink)
                                .focused($isSteppedInputFocused)
                                .onSubmit {
                                    runSingleTurn(input: roleInput)
                                }

                                Button {
                                    if let pb = NSPasteboard.general.string(forType: .string), !pb.isEmpty {
                                        roleInput = pb
                                        runSingleTurn(input: pb)
                                    } else if !roleInput.isEmpty {
                                        runSingleTurn(input: roleInput)
                                    }
                                } label: {
                                    Image(systemName: roleInput.isEmpty ? "doc.on.clipboard" : "arrow.up.circle.fill")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(roleColor)
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                .help(roleInput.isEmpty ? "ai.stepped.pasteAndRun".localized : "ai.stepped.run".localized)
                                .accessibilityLabel(roleInput.isEmpty ? "ai.stepped.pasteAndRun".localized : "ai.stepped.run".localized)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .purahRecessedWell(
                                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                                isFocused: isSteppedInputFocused,
                                accentColor: roleColor
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if isRoleRunning && roleOutput.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                AIShimmerSingleLineView(roleColor: roleColor, widthFraction: 1.0)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                // The hint rides the end of the last line instead of
                                // sitting under a 72%-wide bar: the column reads full,
                                // and "click to stop" lands beside the tools the eye
                                // is already heading for.
                                HStack(spacing: 8) {
                                    AIShimmerSingleLineView(roleColor: roleColor, widthFraction: 1.0)
                                    Text("ai.stepped.tapToStop".localized)
                                        .font(tokens.bodyFont(size: 8, weight: .medium))
                                        .foregroundColor(ink.opacity(0.55))
                                        .fixedSize()
                                        .layoutPriority(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                stopSteppedRun()
                            }
                        } else if !roleOutput.isEmpty {
                            // Result Ready -> Click anywhere to copy!
                            Text(chipPreview.attributed)
                                .lineSpacing(2)
                                .lineLimit(maxLines, reservesSpace: true)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if isRoleRunning {
                                        stopSteppedRun()
                                    } else {
                                        copyRoleOutput()
                                    }
                                }
                                .purahContextMenu(store: context.store) {
                                    var entries: [PurahDropdownEntry] = [
                                        .item(PurahDropdownItem(
                                            id: "ai-stepped-copy-\(role.id)",
                                            title: "ai.action.copy".localized,
                                            systemImage: "doc.on.doc",
                                            showsCheckmark: false
                                        ) {
                                            copyRoleOutput()
                                        })
                                    ]
                                    if let payload = AIAssistantDrawerView.replyHandoffPayload(
                                        text: roleOutput,
                                        roleTitle: role.title
                                    ),
                                       let sendTo = PurahHandoffRouter.sendToSubmenuEntry(
                                        for: payload,
                                        store: context.store
                                       ) {
                                        entries.append(.separator("ai-stepped-handoff-sep-\(role.id)"))
                                        entries.append(sendTo)
                                    }
                                    return entries
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(isSteppedDropTargeted ? roleColor.opacity(0.14) : Color.clear)
                            GeometryReader { proxy in
                                Color.clear
                                    .preference(
                                        key: AIContentColumnWidthPreferenceKey.self,
                                        value: proxy.size.width
                                    )
                                    .preference(
                                        key: AIContentColumnHeightPreferenceKey.self,
                                        value: proxy.size.height
                                    )
                            }
                        }
                    )
                    .onPreferenceChange(AIContentColumnWidthPreferenceKey.self) { width in
                        measuredContentWidth = width
                    }
                    .onPreferenceChange(AIContentColumnHeightPreferenceKey.self) { height in
                        measuredContentHeight = height > 0 ? height : nil
                    }
                    .onHover { hovering in
                        isContentHovered = hovering
                        refreshPreview(hovering)
                    }
                    .onContinuousHover { phase in
                        let hovering: Bool
                        switch phase {
                        case .active:
                            hovering = true
                        case .ended:
                            hovering = false
                        }
                        isContentHovered = hovering
                        refreshPreview(hovering)
                    }
                    .onChange(of: isPreviewAvailable) { _, available in
                        if available { refreshPreview(isContentHovered) }
                    }
                    .onDrop(of: AISingleZoneDropDelegate.acceptedTypes, isTargeted: $isSteppedDropTargeted) { _ in
                        handleSteppedTurnFromDrag()
                    }

                    HStack(spacing: 6 * scale) {
                        if showsInlineTools {
                            Button {
                                resetSteppedState()
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 8.5))
                                    .foregroundColor(ink.opacity(0.65))
                                    .frame(width: 16, height: 16)
                                    .background(ink.opacity(0.06))
                                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            }
                            .buttonStyle(.plain)
                            .help("ai.stepped.reset".localized)
                            .accessibilityLabel("ai.stepped.reset".localized)

                            Button {
                                ClipboardHoverPreviewController.shared.togglePin(
                                    item: previewItem,
                                    edge: edge,
                                    palette: palette,
                                    drawerWidth: drawerW,
                                    store: context.store,
                                    prefersMarkdown: true,
                                    customTitle: role.title
                                )
                            } label: {
                                Image(systemName: isPreviewPinned ? "eye.slash" : "eye")
                                    .font(.system(size: 8.5))
                                    .foregroundColor(ink.opacity(0.65))
                                    .frame(width: 16, height: 16)
                                    .background(ink.opacity(0.06))
                                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            }
                            .buttonStyle(.plain)
                            .opacity(isPreviewAvailable || isPreviewPinned ? 1 : 0.35)
                            .disabled(!isPreviewAvailable && !isPreviewPinned)
                            .help("ai.stepped.preview".localized)
                            .accessibilityLabel("ai.stepped.preview".localized)
                        }

                        PurahDrawerHeaderTools(
                            onSettings: { context.store.openPluginSettings(id: "ai") },
                            settingsHelp: "ai.stepped.openSettings".localized,
                            isPinned: isPinned,
                            tintColor: roleColor,
                            onTogglePin: { context.togglePin(subItemId) }
                        )
                    }
                }
                .padding(.leading, edge == .left ? 12 : 18)
                .padding(.trailing, edge == .left ? 18 : 12)
                .padding(.vertical, PurahSteppedCardMetrics.verticalPadding)
                .frame(width: drawerW, height: cardH, alignment: edge == .left ? .leading : .trailing)
                .liquidDrawerBackground(
                    shape: PurahDrawerShape.stepped(edge: edge, radius: CGFloat(tokens.geometry.steppedOuterRadius)),
                    accentColor: roleColor
                )
                .transition(.move(edge: edge == .right ? .trailing : .leading))
            }
        }
        .frame(height: activeBarH, alignment: .top)
        .animation(isExpanded ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit, value: isExpanded)
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                isContentHovered = false
                ClipboardHoverPreviewController.shared.hide(forItemId: "ai-\(role.id)")
            }
        }
        .onDisappear {
            // The chip is conditionally mounted, so a collapsing drawer destroys
            // this view's state: a run that outlived it could never be shown.
            currentStreamTask?.cancel()
            currentStreamTask = nil
            currentRunID = UUID()
            ClipboardHoverPreviewController.shared.hide(forItemId: "ai-\(role.id)")
        }
    }

    private func resetSteppedState() {
        currentStreamTask?.cancel()
        currentStreamTask = nil
        currentRunID = UUID()
        isRoleRunning = false
        roleInput = ""
        roleOutput = ""
        rawSteppedStream = ""
    }

    private func stopSteppedRun() {
        currentStreamTask?.cancel()
        currentStreamTask = nil
        currentRunID = UUID()
        isRoleRunning = false
    }

    private func copyRoleOutput() {
        guard !roleOutput.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(roleOutput, forType: .string)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        context.showToast("ai.stepped.copied".localized, "checkmark.circle.fill")
    }

    private func runSingleTurn(input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let runID = UUID()
        currentRunID = runID
        isRoleRunning = true
        roleOutput = ""
        rawSteppedStream = ""
        currentStreamTask?.cancel()

        let rolePolicy = AIRoleCapabilityPolicy.resolve(for: role, action: nil)
        let now = Date()
        let (skillEnriched, _) = AIAssistantService.enrichPromptWithLocalSkills(
            trimmed,
            skills: state.skillConfig,
            allowedPaths: nil
        )
        var dynamicParts: [String] = []
        if rolePolicy.allowsToolsAndActionDrafts {
            dynamicParts.append(AIActionDraftParser.clockContextLine(now: now))
        }
        if state.isLongTermMemoryEnabled && rolePolicy.readsLongTermMemory {
            let allowedNS = rolePolicy.allowedReadNamespaces(roleId: role.id)
            let dynamicMem = state.memoryStore.dynamicRecallBlock(
                query: trimmed,
                roleId: role.id,
                allowedNamespaces: allowedNS,
                now: now
            )
            if !dynamicMem.isEmpty {
                dynamicParts.append(dynamicMem)
            }
        }
        if rolePolicy.attachesWorkspaceContext {
            let context = state.workspaceContextSnapshot(now: now).promptBlock()
            if !context.isEmpty {
                dynamicParts.append(context)
            }
        }
        dynamicParts.append(skillEnriched)
        let enriched = dynamicParts.filter { !$0.isEmpty }.joined(separator: "\n\n")

        var systemPrompt = role.systemPrompt
        if role.id == "translate" {
            if AITargetLanguage.isPrimarilyChinese(trimmed) {
                systemPrompt = """
                You are a professional translator. Translate the user's Chinese text into natural, fluent, idiomatic English.
                CRITICAL RULES:
                1. Your output MUST be in English ONLY. Do NOT output Chinese.
                2. Output ONLY the English translation without any explanation, quotes, or conversational filler.
                """
            } else {
                systemPrompt = """
                You are a professional translator. Translate the user's text into natural, fluent Simplified Chinese (\u{7B80}\u{4F53}\u{4E2D}\u{6587}).
                CRITICAL RULES:
                1. Your output MUST be in Simplified Chinese ONLY.
                2. Output ONLY the Chinese translation without any explanation, quotes, or conversational filler.
                """
            }
        }
        if state.isLongTermMemoryEnabled && rolePolicy.readsLongTermMemory {
            let coreBlock = state.memoryStore.staticCoreProfileBlock()
            if !coreBlock.isEmpty {
                systemPrompt = [systemPrompt, coreBlock]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
            }
        }
        if rolePolicy.allowsToolsAndActionDrafts {
            let declaredActions = state.pluginAIBridge.allDeclaredActions()
            systemPrompt = [systemPrompt, AIActionDraftParser.staticInstructions(pluginActions: declaredActions)]
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
        }

        let userMsg = AIChatMessage(
            role: .user,
            content: enriched,
            timestamp: Date(),
            systemPromptOverride: systemPrompt,
            roleTitle: role.title,
            roleId: role.id
        )

        currentStreamTask = Task { @MainActor in
            do {
                _ = try await state.streamEphemeralTurn(
                    messages: [userMsg],
                    role: role,
                    systemPromptOverride: systemPrompt,
                    onChunk: { chunk in
                        Task { @MainActor in
                            guard currentRunID == runID else { return }
                            self.rawSteppedStream += chunk
                            let parsed = AIThinkAndChoicesParser.parse(raw: self.rawSteppedStream)
                            self.roleOutput = parsed.cleanText
                        }
                    }
                )
            } catch {
                if !Task.isCancelled {
                    roleOutput = "Error: \(error.localizedDescription)"
                }
            }
            guard currentRunID == runID else { return }
            isRoleRunning = false
            currentStreamTask = nil
        }
    }

    /// Starts a turn directly from the drop.
    ///
    /// Reads `NSPasteboard(name: .drag)` synchronously: the drag pasteboard is only valid inside
    /// the drop callback, and awaiting `NSItemProvider.loadItem` lost the payload entirely.
    private func handleSteppedTurnFromDrag() -> Bool {
        let pasteboard = NSPasteboard(name: .drag)
        if let fileURL = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            let path = fileURL.standardizedFileURL.path
            let fileText = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            roleInput = path
            runSingleTurn(input: fileText.isEmpty ? path : "\(path)\n\n\(fileText)")
            return true
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            roleInput = text
            runSingleTurn(input: text)
            return true
        }
        return false
    }
}

public struct AISingleZoneDropDelegate: DropDelegate {
    public static let acceptedTypes: [UTType] = [
        .fileURL, .url, .image, .png, .tiff, .pdf, .utf8PlainText, .plainText
    ]

    public let state: AIAssistantPluginState
    public let target: AIDropZoneTarget
    @Binding public var isDropTargeted: Bool
    @Binding public var dropSessionConcluded: Bool
    public let onDropStaged: () -> Void

    public init(
        state: AIAssistantPluginState,
        target: AIDropZoneTarget,
        isDropTargeted: Binding<Bool>,
        dropSessionConcluded: Binding<Bool>,
        onDropStaged: @escaping () -> Void
    ) {
        self.state = state
        self.target = target
        self._isDropTargeted = isDropTargeted
        self._dropSessionConcluded = dropSessionConcluded
        self.onDropStaged = onDropStaged
    }

    public func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: Self.acceptedTypes) || Self.dragPasteboardHasPayload
    }

    public func dropEntered(info: DropInfo) {
        dropSessionConcluded = false
        if !isDropTargeted {
            isDropTargeted = true
        }
    }

    public func dropUpdated(info: DropInfo) -> DropProposal? {
        guard !dropSessionConcluded else { return DropProposal(operation: .copy) }
        if !isDropTargeted {
            isDropTargeted = true
        }
        return DropProposal(operation: .copy)
    }

    public func dropExited(info: DropInfo) {
        isDropTargeted = false
    }

    private static var dragPasteboardHasPayload: Bool {
        let pasteboard = NSPasteboard(name: .drag)
        return pasteboard.canReadObject(forClasses: [NSURL.self], options: nil)
            || pasteboard.data(forType: .png) != nil
            || pasteboard.data(forType: .tiff) != nil
            || pasteboard.string(forType: .string) != nil
    }

    public func performDrop(info: DropInfo) -> Bool {
        dropSessionConcluded = true
        isDropTargeted = false

        if state.ingestDropFromDrag(target: target) {
            onDropStaged()
            return true
        }

        let accepted = state.handleDroppedProviders(
            info.itemProviders(for: Self.acceptedTypes),
            target: target
        ) { [onDropStaged] in
            onDropStaged()
        }
        return accepted
    }
}

// MARK: - Slash Command Suggestions Popup
public struct AISlashSuggestionsPopupView: View {
    @Bindable public var state: AIAssistantPluginState
    public let palette: ThemePalette
    public var maxListHeight: CGFloat
    public let onSelect: (AISlashCommandItem) -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(
        state: AIAssistantPluginState,
        palette: ThemePalette = ThemeManager.shared.palette,
        maxListHeight: CGFloat = 180.0,
        onSelect: @escaping (AISlashCommandItem) -> Void
    ) {
        self.state = state
        self.palette = palette
        self.maxListHeight = maxListHeight
        self.onSelect = onSelect
    }

    private var isDark: Bool { colorScheme == .dark }
    private var ink: Color { tokens.hudPrimaryInk }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    public var body: some View {
        let commands = state.filteredSlashCommands
        let shape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            // Header hint row
            HStack(spacing: 4) {
                Image(systemName: "slash.circle.fill")
                    .font(.system(size: 9.5))
                    .foregroundColor(tokens.primaryAccent)
                Text("ai.drawer.commandsAndSkills".localized)
                    .font(tokens.monoFont(size: 8.5, weight: .bold))
                    .foregroundColor(ink.opacity(0.78))
                Spacer()
                Text("ai.drawer.navHint".localized)
                    .font(.system(size: 7.5, weight: .medium))
                    .foregroundColor(ink.opacity(0.55))
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)
            .padding(.bottom, 5)

            Divider()
                .background(palette.borderColor.opacity(0.20))

            // Suggestions List
            ScrollViewReader { proxy in
                PurahScrollableBody(
                    .vertical,
                    indicators: commands.count > 4 ? .automatic : .hidden,
                    contentInsets: EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
                ) {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(commands.enumerated()), id: \.element.id) { index, item in
                            let isSelected = index == state.selectedSlashIndex
                            suggestionRow(item: item, isSelected: isSelected)
                                .id(item.id)
                                .onHover { hovering in
                                    if hovering {
                                        state.selectedSlashIndex = index
                                    }
                                }
                        }
                    }
                }
                .frame(maxHeight: min(CGFloat(commands.count) * 40.0 + 8.0, maxListHeight))
                .onChange(of: state.selectedSlashIndex) { _, newIndex in
                    if commands.indices.contains(newIndex) {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(commands[newIndex].id, anchor: .center)
                        }
                    }
                }
            }
        }
        .clipShape(shape)
        .background {
            PurahMenuSurfaceBackground(
                shape: shape,
                tokens: tokens,
                placement: .withinWindow
            )
            .shadow(color: tokens.ambientShadow, radius: 14, x: 0, y: -4)
        }
    }

    private func suggestionRow(item: AISlashCommandItem, isSelected: Bool) -> some View {
        let itemColor = Color(hex: item.colorHex)
        return Button {
            onSelect(item)
        } label: {
            HStack(spacing: 8) {
                // Kind badge / Icon
                ZStack {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                        .fill(itemColor.opacity(isSelected ? 0.35 : 0.18))
                        .frame(width: 24, height: 24)
                    Image(systemName: item.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(itemColor)
                }

                // Title + Subtitle / trigger + Description
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(tokens.monoFont(size: 11, weight: .bold))
                            .foregroundColor(isSelected ? ink : ink.opacity(0.90))

                        Text("/\(item.trigger)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(itemColor.opacity(isSelected ? 1.0 : 0.85))

                        Spacer(minLength: 4)

                        // Kind indicator pill
                        switch item.kind {
                        case .role:
                            Text("ROLE")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundColor(itemColor.opacity(0.90))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(itemColor.opacity(0.16))
                                )
                        case .skill(let skill):
                            Text(skill.source.displayName.uppercased())
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundColor(tokens.successAccent.opacity(0.90))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(tokens.successAccent.opacity(0.16))
                                )
                        }
                    }

                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(.system(size: 9.5))
                            .foregroundColor(ink.opacity(isSelected ? 0.75 : 0.55))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .fill(isSelected ? itemColor.opacity(0.20) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .stroke(isSelected ? itemColor.opacity(0.50) : Color.clear, lineWidth: 0.8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(TactileButtonStyle())
    }
}

public struct AISearchAndSavedOverlayView: View {
    @Bindable public var state: AIAssistantPluginState
    public let store: PurahWorkspaceStore

    @State private var searchQuery: String = ""
    @State private var selectedTab: AISearchFilterTab = .all
    @State private var searchTapNonce: Int = 0
    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var effectiveSearchFocusTrigger: Int {
        state.historySearchFocusNonce &+ searchTapNonce
    }

    public init(state: AIAssistantPluginState, store: PurahWorkspaceStore) {
        self.state = state
        self.store = store
    }

    private var isDark: Bool { tokens.isDark }
    private var ink: Color { tokens.hudPrimaryInk }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var results: [AISearchLookupResult] {
        state.searchAndSavedResults(query: searchQuery, filter: selectedTab)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        return VStack(spacing: 7) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            searchTapNonce &+= 1
                            isSearchFocused = true
                        }
                    TextField("ai.search.placeholder".localized, text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(tokens.bodyFont(size: 10.5, weight: .regular))
                        .focused($isSearchFocused)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                            searchTapNonce &+= 1
                            isSearchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 9))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .buttonStyle(.plain)
                        .help("help.clearSearch".localized)
                        .accessibilityLabel("help.clearSearch".localized)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4.5)
                .purahRecessedWell(
                    cornerRadius: controlRadius,
                    isFocused: isSearchFocused
                )
                .purahAutoFocusTextField(trigger: effectiveSearchFocusTrigger, selectAll: false)

                if let active = state.activeSession, !active.messages.isEmpty {
                    Button {
                        exportSession(active)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .fill(tokens.controlFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("help.exportMarkdown".localized)
                    .accessibilityLabel("help.exportMarkdown".localized)
                }

                Button {
                    closeOverlay()
                } label: {
                    Text("ai.history.done".localized)
                        .font(tokens.bodyFont(size: 10, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(palette.primaryAccent.opacity(0.14))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(palette.primaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                        )
                }
                .buttonStyle(.plain)
                .help("ai.history.done".localized)
                .accessibilityLabel("ai.history.done".localized)
            }

            PurahThemedSegmentedPicker(
                options: AISearchFilterTab.allCases,
                selection: $selectedTab,
                titleForOption: { tab in
                    switch tab {
                    case .all: return "ai.search.tab.all".localized
                    case .starred: return "ai.search.tab.starred".localized
                    case .digests: return "ai.search.tab.digests".localized
                    }
                },
                iconForOption: { tab in
                    switch tab {
                    case .all: return "clock"
                    case .starred: return "star.fill"
                    case .digests: return "text.book.closed"
                    }
                }
            )

            if results.isEmpty {
                VStack(spacing: 5) {
                    Spacer(minLength: 0)
                    Image(systemName: selectedTab == .starred ? "star" : "text.magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))
                    Text("ai.search.empty".localized)
                        .font(tokens.bodyFont(size: 10, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PurahScrollableBody(indicators: .automatic) {
                    LazyVStack(spacing: 5) {
                        ForEach(results) { item in
                            resultRow(item, radius: controlRadius)
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
        .padding(8)
        .clipShape(shape)
        .background {
            PurahMenuSurfaceBackground(
                shape: shape,
                tokens: tokens,
                placement: .withinWindow
            )
            .shadow(color: tokens.ambientShadow, radius: 10, x: 0, y: 4)
        }
        .onAppear {
            state.refreshMemorySnapshot()
            if state.historySearchFocusNonce != 0 {
                isSearchFocused = true
            }
        }
        .onDisappear {
            state.historySearchFocusNonce = 0
        }
        .onChange(of: state.historySearchFocusNonce) { _, newValue in
            if newValue != 0 {
                isSearchFocused = true
            }
        }
        .onExitCommand {
            closeOverlay()
        }
    }

    private func closeOverlay() {
        state.historySearchFocusNonce = 0
        withAnimation(PurahMotionPolicy.surfaceSoft) {
            state.isShowingHistoryPanel = false
        }
    }

    @ViewBuilder
    private func resultRow(_ result: AISearchLookupResult, radius: CGFloat) -> some View {
        switch result {
        case .timelineMessage(let sessionId, _, let message):
            let isUser = message.role == .user
            let roleLabel = isUser ? "ai.search.roleUser".localized : (message.roleTitle ?? "ai.mode.assistant".localized)
            let cleanSnippet = message.content
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: isUser ? "person.fill" : "sparkles")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(isUser ? tokens.primaryAccent : palette.secondaryAccent)
                    .frame(width: 16, height: 16)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(roleLabel)
                            .font(tokens.displayFont(size: 9.5, weight: .bold))
                            .tracking(tokens.titleTracking)
                            .foregroundColor(ink.opacity(0.90))
                            .lineLimit(1)

                        Text(relativeTimeString(from: message.timestamp))
                            .font(tokens.monoFont(size: 8, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)

                        Spacer(minLength: 0)
                    }

                    Text(cleanSnippet)
                        .font(tokens.bodyFont(size: 10, weight: .regular))
                        .foregroundColor(ink.opacity(0.80))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    state.requestScrollToMessage(message.id, inSession: sessionId)
                    closeOverlay()
                }

                Button {
                    state.toggleStarMessage(id: message.id, inSession: sessionId)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Image(systemName: message.isStarred ? "star.fill" : "star")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(message.isStarred ? tokens.warningAccent : tokens.hudSecondaryInk)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(message.isStarred ? tokens.warningAccent.opacity(0.14) : tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help("ai.turn.starHelp".localized)
                .accessibilityLabel("ai.turn.starHelp".localized)
            }
            .padding(6.5)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(tokens.controlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
            )

        case .episodicDigest(let digest):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "text.book.closed")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(palette.secondaryAccent)
                    .frame(width: 16, height: 16)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(digest.title)
                            .font(tokens.displayFont(size: 9.5, weight: .bold))
                            .tracking(tokens.titleTracking)
                            .foregroundColor(ink.opacity(0.92))
                            .lineLimit(1)

                        Text("ai.search.digestBadge".localized)
                            .font(tokens.monoFont(size: 7.5, weight: .bold))
                            .foregroundColor(palette.secondaryAccent)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(palette.secondaryAccent.opacity(0.14)))

                        Spacer(minLength: 0)

                        Text(relativeTimeString(from: digest.updatedAt))
                            .font(tokens.monoFont(size: 8, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                    Text(digest.summary)
                        .font(tokens.bodyFont(size: 9.5, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    state.currentInputText = digest.summary
                    if state.selectedRole.isTransform,
                       state.rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
                        state.selectedRoleId = AIQuickActionType.ask.id
                    }
                    state.focusRequestCounter &+= 1
                    closeOverlay()
                }
            }
            .padding(6.5)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(tokens.controlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
            )
        }
    }

    private func exportSession(_ session: AIChatSession) {
        guard let url = PurahExportPathManager.exportMarkdown(
            state.exportSessionMarkdown(session: session),
            suggestedTitle: session.title,
            fallbackName: "ChatTimeline"
        ) else { return }

        store.onCapacityWarningToast?(String(format: "ai.search.exportedTo".localized, url.lastPathComponent))
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
    }

    private func relativeTimeString(from date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 {
            return "ai.time.justNow".localized
        } else if seconds < 3600 {
            return String(format: "ai.time.minutesAgo".localized, seconds / 60)
        } else if seconds < 86400 {
            return String(format: "ai.time.hoursAgo".localized, seconds / 3600)
        } else {
            return String(format: "ai.time.daysAgo".localized, seconds / 86400)
        }
    }
}

public typealias AISessionHistoryManagerView = AISearchAndSavedOverlayView

// MARK: - Single Line Shimmer Skeleton View
struct AIShimmerSingleLineView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let roleColor: Color
    /// Share of the proposed width the bar fills. 0.72 suits the composite
    /// drawer; a chip line wants the whole column.
    var widthFraction: CGFloat = 0.72

    private var isDark: Bool { colorScheme == .dark }
    private var ink: Color { tokens.hudPrimaryInk }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }


    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let phase = CGFloat((t.truncatingRemainder(dividingBy: 1.4)) / 1.4)

            GeometryReader { geo in
                let w = geo.size.width * widthFraction
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                        .fill(ink.opacity(0.08))

                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                        .fill(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: max(0, phase - 0.25)),
                                    .init(color: roleColor.opacity(0.40), location: phase),
                                    .init(color: (isDark ? tokens.innerSpecularBorder : roleColor).opacity(0.65), location: min(1, phase + 0.1)),
                                    .init(color: roleColor.opacity(0.40), location: min(1, phase + 0.2)),
                                    .init(color: .clear, location: min(1, phase + 0.4))
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                .frame(width: w, height: 6)
            }
            .frame(height: 6)
        }
    }
}

// MARK: - In-Drawer Dropdown

/// One option row inside an in-drawer dropdown panel.
struct InDrawerDropdownOption: Identifiable {
    let id: String
    let title: String
    let systemIcon: String?
    let isSelected: Bool
    let action: () -> Void
}

/// Drawer-sized adapter over `PurahDropdown`.
///
/// The presentation rules (inline panel, pointer-frame reporting, click-outside
/// dismissal) live in `PurahDropdown`; this keeps the call sites in the AI
/// drawer on the small option model they already use.
struct InDrawerDropdown<Trigger: View>: View {
    let trigger: Trigger
    let options: [InDrawerDropdownOption]
    var expandsUpward: Bool = false
    var triggerHeight: CGFloat = 22
    var panelWidth: CGFloat = 152

    init(
        expandsUpward: Bool = false,
        triggerHeight: CGFloat = 22,
        panelWidth: CGFloat = 152,
        options: [InDrawerDropdownOption],
        @ViewBuilder trigger: () -> Trigger
    ) {
        self.trigger = trigger()
        self.options = options
        self.expandsUpward = expandsUpward
        self.triggerHeight = triggerHeight
        self.panelWidth = panelWidth
    }

    var body: some View {
        PurahDropdown(
            entries: options.map { option in
                .item(PurahDropdownItem(
                    id: option.id,
                    title: option.title,
                    systemImage: option.systemIcon,
                    isSelected: option.isSelected,
                    showsCheckmark: false,
                    action: option.action
                ))
            },
            presentation: .inline(expandsUpward: expandsUpward),
            panelWidth: panelWidth,
            panelMaxHeight: 190,
            triggerHeight: triggerHeight
        ) {
            trigger
        }
    }
}

