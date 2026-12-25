// Sources/PurahUI/DrawerPanels/AIAssistantDrawerView.swift
import SwiftUI
import AppKit
import QuartzCore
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
                        cardWidth: geo.size.width,
                        cardHeight: geo.size.height,
                        onTogglePin: {
                            withAnimation(PurahMotionPolicy.pin) {
                                store.togglePinItem(id: "ai")
                            }
                        }
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    AIAssistantThreadView(
                        role: role,
                        state: state,
                        store: store,
                        cardWidth: geo.size.width,
                        cardHeight: geo.size.height
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                }

                if state.isShowingHistoryPanel {
                    AISearchAndSavedOverlayView(state: state, store: store)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(20)
                }

                if state.isShowingMemoryBook {
                    AIMemoryBookOverlayView(state: state, store: store)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(21)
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

    @State private var isSteppedDropTargeted: Bool = false
    @State private var isContentHovered: Bool = false
    @State private var measuredContentWidth: CGFloat? = nil
    @State private var measuredContentHeight: CGFloat? = nil
    @FocusState private var isSteppedInputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var roleInputBinding: Binding<String> {
        Binding(
            get: { state.steppedInputs[role.id] ?? "" },
            set: { state.steppedInputs[role.id] = $0 }
        )
    }

    private var roleInput: String {
        state.steppedInputs[role.id] ?? ""
    }

    private var roleOutput: String {
        state.steppedOutputs[role.id] ?? ""
    }

    private var isRoleRunning: Bool {
        state.steppedRunningRoleIds.contains(role.id)
    }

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
                        if let toolReq = state.pendingToolPermission {
                            let accent = toolReq.isDestructive ? tokens.dangerAccent : tokens.warningAccent
                            HStack(spacing: 5) {
                                Image(systemName: toolReq.isDestructive ? "exclamationmark.shield.fill" : "lock.shield.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(toolReq.toolName)
                                            .font(tokens.displayFont(size: 9, weight: .bold))
                                            .foregroundColor(ink)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        if let src = toolReq.sourceLabel, !src.isEmpty {
                                            Text(src)
                                                .font(tokens.monoFont(size: 7.5, weight: .semibold))
                                                .foregroundColor(accent)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                        }
                                        TimelineView(.periodic(from: .now, by: 1.0)) { timeline in
                                            let rem = max(0, Int(ceil(toolReq.expiresAt.timeIntervalSince(timeline.date))))
                                            Text("\(rem)s")
                                                .font(tokens.monoFont(size: 7.5, weight: .bold))
                                                .foregroundColor(rem <= 10 ? tokens.dangerAccent : tokens.hudSecondaryInk)
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        Text(toolReq.isDestructive ? "ai.permission.destructiveBadge".localized : "ai.permission.agentBadge".localized)
                                            .font(tokens.monoFont(size: 7, weight: .bold))
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.horizontal, 3.5)
                                            .padding(.vertical, 0.5)
                                            .background(accent.opacity(0.18))
                                            .foregroundColor(accent)
                                            .cornerRadius(3)
                                    }
                                    Text((toolReq.context?.isEmpty == false ? "\(toolReq.context!) · " : "") + toolReq.commandPreview)
                                        .font(tokens.monoFont(size: 8, weight: .regular))
                                        .foregroundColor(ink.opacity(0.78))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .frame(minWidth: 64, maxWidth: .infinity, alignment: .leading)
                                Spacer(minLength: 2)
                                Button {
                                    state.resolveToolPermission(.allow)
                                } label: {
                                    Text("ai.permission.allow".localized)
                                        .font(tokens.bodyFont(size: 8.5, weight: .bold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundColor(tokens.successAccent.contrastingSolidInk)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(tokens.successAccent)
                                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                                }
                                .buttonStyle(.plain)
                                if let key = toolReq.sessionApprovalKey ?? toolReq.suggestionsDescription, !key.isEmpty {
                                    Button {
                                        state.resolveToolPermission(.alwaysAllow)
                                    } label: {
                                        Text(String(format: "ai.permission.alwaysAllow".localized, AIDestructiveActionPolicy.humanReadableLabel(forApprovalKey: key)))
                                            .font(tokens.bodyFont(size: 8, weight: .semibold))
                                            .foregroundColor(ink)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(tokens.controlFill)
                                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                                    }
                                    .buttonStyle(.plain)
                                    .frame(maxWidth: 92)
                                    .layoutPriority(-1)
                                }
                                Button {
                                    state.resolveToolPermission(.deny)
                                } label: {
                                    Text("ai.permission.deny".localized)
                                        .font(tokens.bodyFont(size: 8.5, weight: .medium))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundColor(tokens.hudSecondaryInk)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(tokens.controlFill)
                                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .fill(accent.opacity(tokens.isDark ? 0.16 : 0.12))
                            )
                        } else if roleOutput.isEmpty && !isRoleRunning {
                            // Input / Drop Box
                            HStack(spacing: 4) {
                                TextField(
                                    String(format: "ai.stepped.inputPlaceholder".localized, role.title),
                                    text: roleInputBinding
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
                                        state.steppedInputs[role.id] = pb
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
            // Stepped runs live on `state`, so collapsing or paging the rail never kills an active turn.
            ClipboardHoverPreviewController.shared.hide(forItemId: "ai-\(role.id)")
        }
    }

    private func resetSteppedState() {
        state.resetSteppedTurn(roleId: role.id)
    }

    private func stopSteppedRun() {
        state.stopSteppedTurn(roleId: role.id)
    }

    private func copyRoleOutput() {
        guard !roleOutput.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(roleOutput, forType: .string)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        context.showToast("ai.stepped.copied".localized, "checkmark.circle.fill")
    }

    private func runSingleTurn(input: String) {
        state.runSteppedTurn(role: role, input: input)
    }

    private static let steppedReadableTextExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "yaml", "yml", "toml", "xml", "csv", "log",
        "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "java", "kt", "c", "cpp", "h", "hpp",
        "sh", "zsh", "bash", "html", "css", "sql", "rb", "php", "env", "ini", "cfg", "conf"
    ]

    /// Starts a turn directly from the drop without blocking the main thread on large/binary files.
    private func handleSteppedTurnFromDrag() -> Bool {
        let pasteboard = NSPasteboard(name: .drag)
        if let fileURL = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            let path = fileURL.standardizedFileURL.path
            state.steppedInputs[role.id] = path
            let ext = fileURL.pathExtension.lowercased()
            let shouldReadText = Self.steppedReadableTextExtensions.contains(ext)
            let capturedRole = role
            let capturedState = state
            Task.detached(priority: .userInitiated) {
                var promptInput = path
                if shouldReadText,
                   let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                   values.isRegularFile == true,
                   let size = values.fileSize,
                   size > 0 && size <= 2 * 1024 * 1024,
                   let text = try? String(contentsOf: fileURL, encoding: .utf8),
                   !text.isEmpty {
                    promptInput = "\(path)\n\n\(text)"
                }
                await MainActor.run {
                    capturedState.runSteppedTurn(role: capturedRole, input: promptInput)
                }
            }
            return true
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            state.steppedInputs[role.id] = text
            runSingleTurn(input: text)
            return true
        }
        return false
    }
}

// MARK: - Stepped Playbook Mini-Drawer View (Decomposed Mode)
public struct AIPlaybookSteppedDrawerView: View {
    public let playbook: AIPersonalPlaybook
    @Bindable public var state: AIAssistantPluginState
    public let context: PurahPluginContext
    public let minChipHeight: CGFloat

    @State private var isContentHovered: Bool = false
    @State private var measuredContentWidth: CGFloat? = nil
    @State private var measuredContentHeight: CGFloat? = nil
    @FocusState private var isSteppedInputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(
        playbook: AIPersonalPlaybook,
        state: AIAssistantPluginState,
        context: PurahPluginContext,
        minChipHeight: CGFloat
    ) {
        self.playbook = playbook
        self.state = state
        self.context = context
        self.minChipHeight = minChipHeight
    }

    private var steppedKey: String { "playbook-\(playbook.id)" }
    private var subItemId: String { "ai-playbook-\(playbook.id)" }
    private var palette: ThemePalette { ThemeManager.shared.palette }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }
    private var ink: Color { tokens.hudPrimaryInk }

    private var inputBinding: Binding<String> {
        Binding(
            get: { state.steppedInputs[steppedKey] ?? "" },
            set: { state.steppedInputs[steppedKey] = $0 }
        )
    }

    private var outputText: String {
        state.steppedOutputs[steppedKey] ?? ""
    }

    private var isRunning: Bool {
        state.steppedRunningRoleIds.contains(steppedKey)
    }

    public var body: some View {
        let isPinned = context.isItemPinned(subItemId)
        let isExpanded = context.isExpanded || isPinned
        let barW = CGFloat(context.store.railBarWidth)
        let slotH = context.slotHeight
        let cardH = PurahSteppedCardMetrics.cardHeight(slotHeight: slotH, minChipHeight: minChipHeight)
        let drawerW = context.drawerWidth
        let edge = context.edge
        let accentColor = tokens.primaryAccent
        let scale = PurahSteppedCardMetrics.rowScale(cardHeight: cardH)
        let iconSize = 26 * scale
        let font = 10 * scale
        let previewFont = NSFont.systemFont(ofSize: font)
        let availableHeight = max(measuredContentHeight ?? (cardH - 4), 0)
        let lineH = AIChipTextOverflow.lineHeight(font: previewFont, lineSpacing: 2)
        let maxLines = max(1, Int(floor(availableHeight / lineH)))
        let isPreviewPinned = ClipboardHoverPreviewController.shared.isPinned(id: subItemId)
        let showsInlineTools = isRunning || !outputText.isEmpty || isPreviewPinned
        let headerToolsWidth = 2 * PurahHeaderMetrics.hitSize + PurahHeaderMetrics.groupSpacing + 4
        let inlineToolsWidth = showsInlineTools ? 32 + 12 * scale : 0
        let contentW = max(drawerW - 30 - iconSize - 12 * scale - headerToolsWidth - inlineToolsWidth, 1)
        let previewItem = ClipboardItem(id: subItemId, type: .text(outputText))
        let chipPreview = QuickNotesMarkdownHelper.inlinePreviewAttributedString(
            from: outputText,
            fontSize: font,
            ink: ink,
            accentColor: accentColor.adaptiveInk(for: colorScheme)
        )
        let isPreviewAvailable: Bool = {
            guard !isRunning, !outputText.isEmpty else { return false }
            return AIChipTextOverflow.isTruncated(
                text: chipPreview.plainText.isEmpty ? outputText : chipPreview.plainText,
                width: measuredContentWidth ?? contentW,
                font: previewFont,
                lineSpacing: 2,
                maxLines: maxLines
            )
        }()

        let refreshPreview: (Bool) -> Void = { hovering in
            if hovering && isPreviewAvailable {
                ClipboardHoverPreviewController.shared.show(
                    item: previewItem,
                    edge: edge,
                    palette: palette,
                    drawerWidth: drawerW,
                    dwell: 0.4,
                    prefersMarkdown: true,
                    customTitle: playbook.resolvedTitle
                )
            } else {
                ClipboardHoverPreviewController.shared.hide(forItemId: subItemId)
            }
        }

        let activeBarH = isExpanded ? cardH : slotH
        ZStack(alignment: edge == .right ? .topTrailing : .topLeading) {
            ZStack(alignment: .top) {
                Color.clear
                    .frame(width: barW, height: activeBarH)

                if isRunning {
                    PurahActivitySweepView(isAnimated: !reduceMotion)
                        .frame(width: barW, height: activeBarH)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: barW, height: activeBarH)

            if isExpanded {
                HStack(alignment: .center, spacing: 6 * scale) {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius) * scale, style: .continuous)
                        .fill(accentColor.opacity(0.18))
                        .frame(width: iconSize, height: iconSize)
                        .overlay(
                            Image(systemName: playbook.systemIcon)
                                .font(.system(size: 14 * scale, weight: .semibold))
                                .foregroundColor(accentColor)
                        )

                    ZStack(alignment: .leading) {
                        if outputText.isEmpty && !isRunning {
                            HStack(spacing: 4) {
                                TextField(playbook.resolvedTitle, text: inputBinding)
                                    .textFieldStyle(.plain)
                                    .font(tokens.bodyFont(size: 11 * scale, weight: .regular))
                                    .foregroundColor(ink)
                                    .focused($isSteppedInputFocused)
                                    .onSubmit {
                                        runSteppedPlaybook()
                                    }

                                Button {
                                    runSteppedPlaybook()
                                } label: {
                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundColor(accentColor)
                                        .frame(width: 20, height: 20)
                                }
                                .buttonStyle(.plain)
                                .help("ai.playbook.steppedRunHelp".localized)
                                .accessibilityLabel("ai.playbook.steppedRunHelp".localized)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .purahRecessedWell(
                                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                                isFocused: isSteppedInputFocused,
                                accentColor: accentColor
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if isRunning && outputText.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                AIShimmerSingleLineView(roleColor: accentColor, widthFraction: 1.0)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                HStack(spacing: 8) {
                                    AIShimmerSingleLineView(roleColor: accentColor, widthFraction: 1.0)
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
                                state.stopStreaming()
                            }
                        } else if !outputText.isEmpty {
                            Text(chipPreview.attributed)
                                .lineSpacing(2)
                                .lineLimit(maxLines, reservesSpace: true)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if isRunning {
                                        state.stopStreaming()
                                    } else {
                                        copyOutput()
                                    }
                                }
                                .purahContextMenu(store: context.store) {
                                    var entries: [PurahDropdownEntry] = [
                                        .item(PurahDropdownItem(
                                            id: "ai-playbook-copy-\(playbook.id)",
                                            title: "ai.action.copy".localized,
                                            systemImage: "doc.on.doc",
                                            showsCheckmark: false
                                        ) {
                                            copyOutput()
                                        })
                                    ]
                                    if let payload = AIAssistantDrawerView.replyHandoffPayload(
                                        text: outputText,
                                        roleTitle: playbook.resolvedTitle
                                    ),
                                       let sendTo = PurahHandoffRouter.sendToSubmenuEntry(
                                        for: payload,
                                        store: context.store
                                       ) {
                                        entries.append(.separator("ai-playbook-handoff-sep-\(playbook.id)"))
                                        entries.append(sendTo)
                                    }
                                    return entries
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .preference(key: AIContentColumnWidthPreferenceKey.self, value: proxy.size.width)
                                .preference(key: AIContentColumnHeightPreferenceKey.self, value: proxy.size.height)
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
                    .onChange(of: isPreviewAvailable) { _, available in
                        if available { refreshPreview(isContentHovered) }
                    }

                    HStack(spacing: 6 * scale) {
                        if showsInlineTools {
                            Button {
                                if isRunning { state.stopStreaming() }
                                state.steppedRunningRoleIds.remove(steppedKey)
                                state.steppedInputs[steppedKey] = ""
                                state.steppedOutputs[steppedKey] = ""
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
                                    customTitle: playbook.resolvedTitle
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
                            tintColor: accentColor,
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
                    accentColor: accentColor
                )
                .transition(.move(edge: edge == .right ? .trailing : .leading))
            }
        }
        .frame(height: activeBarH, alignment: .top)
        .animation(isExpanded ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit, value: isExpanded)
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                isContentHovered = false
                ClipboardHoverPreviewController.shared.hide(forItemId: subItemId)
            }
        }
        .onDisappear {
            ClipboardHoverPreviewController.shared.hide(forItemId: subItemId)
        }
    }

    private func runSteppedPlaybook() {
        let typed = (state.steppedInputs[steppedKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        state.runPlaybook(
            playbook,
            customInput: typed.isEmpty ? nil : typed,
            store: context.store,
            fromSteppedChip: true
        )
    }

    private func copyOutput() {
        guard !outputText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(outputText, forType: .string)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        context.showToast("ai.stepped.copied".localized, "checkmark.circle.fill")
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
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text("/\(item.trigger)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(itemColor.opacity(isSelected ? 1.0 : 0.85))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 4)

                        // Kind indicator pill
                        switch item.kind {
                        case .role:
                            Text("ROLE")
                                .font(.system(size: 7.5, weight: .bold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundColor(itemColor.opacity(0.90))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(itemColor.opacity(0.16))
                                )
                        case .skill(let skill):
                            Text(skill.source.displayName.uppercased())
                                .font(.system(size: 7.5, weight: .bold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundColor(tokens.successAccent.opacity(0.90))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(tokens.successAccent.opacity(0.16))
                                )
                        case .playbook:
                            Text("ai.playbook.slashBadge".localized)
                                .font(.system(size: 7.5, weight: .bold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundColor(itemColor.opacity(0.90))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(itemColor.opacity(0.16))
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
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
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
                .fixedSize(horizontal: true, vertical: false)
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
                    }
                },
                iconForOption: { tab in
                    switch tab {
                    case .all: return "clock"
                    case .starred: return "star.fill"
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                            .truncationMode(.tail)

                        Text(relativeTimeString(from: message.timestamp))
                            .font(tokens.monoFont(size: 8, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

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
        PurahAIShimmerBarRepresentable(
            trackColor: ink.opacity(0.08),
            accentColor: roleColor,
            highlightColor: isDark ? tokens.innerSpecularBorder : roleColor,
            cornerRadius: min(CGFloat(tokens.geometry.controlRadius), 3),
            widthFraction: widthFraction,
            isDark: isDark,
            isAnimated: !reduceMotion
        )
        .frame(height: 6)
        .allowsHitTesting(false)
    }
}

private struct PurahAIShimmerBarRepresentable: NSViewRepresentable {
    let trackColor: Color
    let accentColor: Color
    let highlightColor: Color
    let cornerRadius: CGFloat
    let widthFraction: CGFloat
    let isDark: Bool
    let isAnimated: Bool

    func makeNSView(context: Context) -> AIShimmerBarLayerView {
        let view = AIShimmerBarLayerView()
        view.apply(
            trackColor: trackColor,
            accentColor: accentColor,
            highlightColor: highlightColor,
            cornerRadius: cornerRadius,
            widthFraction: widthFraction,
            isDark: isDark,
            isAnimated: isAnimated
        )
        return view
    }

    func updateNSView(_ view: AIShimmerBarLayerView, context: Context) {
        view.apply(
            trackColor: trackColor,
            accentColor: accentColor,
            highlightColor: highlightColor,
            cornerRadius: cornerRadius,
            widthFraction: widthFraction,
            isDark: isDark,
            isAnimated: isAnimated
        )
    }
}

/// Pure Core Animation shimmer skeleton bar. Transparent, click-through, and
/// driven on the render server via `CABasicAnimation` so leaving and re-entering
/// a drawer during `Connecting…` never triggers per-frame SwiftUI invalidations.
private final class AIShimmerBarLayerView: NSView {
    private let trackLayer = CALayer()
    private let sweepLayer = CAGradientLayer()

    private var widthFraction: CGFloat = 0.72
    private var barCornerRadius: CGFloat = 3
    private var isAnimated: Bool = true

    private var lastSize: CGSize = .zero
    private var lastWidthFraction: CGFloat = -1
    private var lastAnimated: Bool?
    private var animationEpoch: CFTimeInterval = 0

    private static let cycle: CFTimeInterval = 1.4
    private static let animationKey = "aiShimmerSweep"

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        trackLayer.masksToBounds = true
        trackLayer.cornerCurve = .continuous

        sweepLayer.startPoint = CGPoint(x: 0, y: 0.5)
        sweepLayer.endPoint = CGPoint(x: 1, y: 0.5)
        sweepLayer.locations = [0.0, 0.35, 0.5, 0.65, 1.0]

        trackLayer.addSublayer(sweepLayer)
        layer?.addSublayer(trackLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(
        trackColor: Color,
        accentColor: Color,
        highlightColor: Color,
        cornerRadius: CGFloat,
        widthFraction: CGFloat,
        isDark: Bool,
        isAnimated: Bool
    ) {
        let clampedFraction = min(max(widthFraction, 0), 1)
        let clampedRadius = min(max(cornerRadius, 0), 3)

        let resolvedColors = Self.resolveColors(
            track: trackColor,
            accent: accentColor,
            highlight: highlightColor,
            isDark: isDark
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = NSColor.clear.cgColor
        trackLayer.backgroundColor = resolvedColors.track
        trackLayer.cornerRadius = clampedRadius
        sweepLayer.colors = [
            NSColor.clear.cgColor,
            resolvedColors.accent40,
            resolvedColors.highlight65,
            resolvedColors.accent40,
            NSColor.clear.cgColor
        ]
        CATransaction.commit()

        let layoutChanged = self.widthFraction != clampedFraction
            || self.barCornerRadius != clampedRadius
            || self.isAnimated != isAnimated

        self.widthFraction = clampedFraction
        self.barCornerRadius = clampedRadius
        self.isAnimated = isAnimated

        if layoutChanged {
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            sweepLayer.removeAnimation(forKey: Self.animationKey)
            animationEpoch = 0
            lastAnimated = nil
        } else {
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        let size = bounds.size
        let trackWidth = max(0, size.width * widthFraction)
        let trackHeight = max(0, size.height)
        let sweepWidth = max(trackWidth * 0.65, 24)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = CGRect(x: 0, y: 0, width: trackWidth, height: trackHeight)
        trackLayer.cornerRadius = min(barCornerRadius, trackHeight / 2)
        sweepLayer.bounds = CGRect(x: 0, y: 0, width: sweepWidth, height: trackHeight)
        CATransaction.commit()

        guard window != nil else {
            sweepLayer.removeAnimation(forKey: Self.animationKey)
            animationEpoch = 0
            lastAnimated = nil
            return
        }

        let sizeChanged = size != lastSize
        let fractionChanged = widthFraction != lastWidthFraction
        let animationChanged = lastAnimated != isAnimated
        let animationMissing = isAnimated && sweepLayer.animation(forKey: Self.animationKey) == nil

        guard sizeChanged || fractionChanged || animationChanged || animationMissing else {
            return
        }

        let phase = animationChanged ? 0 : currentAnimationPhase()
        lastSize = size
        lastWidthFraction = widthFraction
        lastAnimated = isAnimated
        installAnimation(trackWidth: trackWidth, trackHeight: trackHeight, sweepWidth: sweepWidth, phase: phase)
    }

    private func currentAnimationPhase() -> Double {
        guard isAnimated,
              lastAnimated == true,
              animationEpoch > 0,
              sweepLayer.animation(forKey: Self.animationKey) != nil else {
            return 0
        }
        let elapsed = max(CACurrentMediaTime() - animationEpoch, 0)
        return elapsed.truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
    }

    private func installAnimation(
        trackWidth: CGFloat,
        trackHeight: CGFloat,
        sweepWidth: CGFloat,
        phase: Double
    ) {
        sweepLayer.removeAnimation(forKey: Self.animationKey)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard isAnimated, trackWidth > 0, trackHeight > 0 else {
            animationEpoch = 0
            sweepLayer.opacity = 0.45
            sweepLayer.position = CGPoint(x: trackWidth / 2, y: trackHeight / 2)
            return
        }

        sweepLayer.opacity = 1.0

        let anim = CABasicAnimation(keyPath: "position.x")
        anim.fromValue = -sweepWidth / 2
        anim.toValue = trackWidth + sweepWidth / 2
        anim.duration = Self.cycle
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.isRemovedOnCompletion = false
        anim.timeOffset = phase * Self.cycle
        sweepLayer.position = CGPoint(x: trackWidth + sweepWidth / 2, y: trackHeight / 2)
        sweepLayer.add(anim, forKey: Self.animationKey)
        animationEpoch = CACurrentMediaTime() - phase * Self.cycle
    }

    private struct ResolvedColors {
        let track: CGColor
        let accent40: CGColor
        let highlight65: CGColor
    }

    private static func resolveColors(
        track: Color,
        accent: Color,
        highlight: Color,
        isDark: Bool
    ) -> ResolvedColors {
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        var resolvedTrack = NSColor.clear.cgColor
        var resolvedAccent40 = NSColor.clear.cgColor
        var resolvedHighlight65 = NSColor.clear.cgColor

        let extract: () -> Void = {
            let nsTrack = NSColor(track)
            resolvedTrack = (nsTrack.usingColorSpace(.sRGB) ?? nsTrack).cgColor

            let nsAccent = NSColor(accent.opacity(0.40))
            resolvedAccent40 = (nsAccent.usingColorSpace(.sRGB) ?? nsAccent).cgColor

            let nsHighlight = NSColor(highlight.opacity(0.65))
            resolvedHighlight65 = (nsHighlight.usingColorSpace(.sRGB) ?? nsHighlight).cgColor
        }

        if let appearance {
            appearance.performAsCurrentDrawingAppearance(extract)
        } else {
            extract()
        }

        return ResolvedColors(
            track: resolvedTrack,
            accent40: resolvedAccent40,
            highlight65: resolvedHighlight65
        )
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

