import SwiftUI
import AppKit
import QuartzCore
import UniformTypeIdentifiers
import PurahCore

/// Bounded in-memory thumbnail cache so repeated SwiftUI layout passes never hit disk
/// via synchronous `NSImage(contentsOfFile:)` decoding.
@MainActor
private enum AIThreadThumbnailCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    static func image(forPath path: String) -> NSImage? {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let loaded = NSImage(contentsOfFile: path) else {
            return nil
        }
        cache.setObject(loaded, forKey: key)
        return loaded
    }
}

public struct AIAssistantThreadView: View {
    public let role: AIRolePreset
    @Bindable public var state: AIAssistantPluginState
    public let store: PurahWorkspaceStore
    public let cardWidth: CGFloat
    public let cardHeight: CGFloat
    private let hasExplicitInitialComposerState: Bool

    @State private var composerFocusRequest: Int = 0
    @State private var composerBlurRequest: Int = 0
    @State private var isComposerExpanded: Bool = false
    @State private var suppressTimelineCollapseUntil: TimeInterval = 0

    @State private var isDropTargeted: Bool = false
    @State private var dropSessionConcluded: Bool = false
    @State private var hoveredUserMessageId: UUID? = nil
    @State private var hoveredAssistantMessageId: UUID? = nil

    static let eagerTimelineWindowLimit = 16
    static let eagerTimelineCharBudget = 12_000
    static let eagerTimelineMinimumMessages = 2
    static let initialFrameMessageLimit = 2
    static let initialFrameCharBudget = 3_200
    static let initialFrameMegaMessagePreviewLength = 1_800
    static let megaMessageCollapseThreshold = 4_000
    static let megaMessagePreviewLength = 2_800

    @State private var isTimelineHydrated: Bool = false
    @State private var expandedReasoningMessageIds: Set<UUID> = []
    @State private var expandedToolTraceMessageIds: Set<UUID> = []
    @State private var hoveredToolTraceMessageId: UUID? = nil
    @State private var expandedSubagentMessageIds: Set<UUID> = []
    @State private var expandedMegaMessageIds: Set<UUID> = []
    @State private var isRitualBannerCollapsed: Bool = false
    @State private var isShowingAllTimelineMessages: Bool = false

    @State private var scrollController = TailFollowScrollController()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        role: AIRolePreset,
        state: AIAssistantPluginState,
        store: PurahWorkspaceStore,
        cardWidth: CGFloat = 394.0,
        cardHeight: CGFloat = 320.0,
        initialComposerExpanded: Bool? = nil
    ) {
        self.role = role
        self.state = state
        self.store = store
        self.cardWidth = cardWidth
        self.cardHeight = cardHeight
        self.hasExplicitInitialComposerState = (initialComposerExpanded != nil)
        self._isComposerExpanded = State(initialValue: initialComposerExpanded ?? false)
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool {
        tokens.isDark
    }

    private var ink: Color {
        tokens.hudPrimaryInk
    }

    private var roleColor: Color {
        Color(hex: role.colorHex)
    }

    private var rolePolicy: AIRoleCapabilityPolicy {
        AIRoleCapabilityPolicy.resolve(for: role)
    }

    private var timelineMessages: [AIChatMessage] {
        (state.activeSession?.messages ?? []).filter { msg in
            if msg.isChapterBoundary { return true }
            return msg.role != .system
        }
    }

    static func windowedTimelineMessages(
        from messages: [AIChatMessage],
        showAll: Bool,
        hasScrollTarget: Bool,
        hydrated: Bool = true
    ) -> (displayed: [AIChatMessage], hiddenCount: Int) {
        guard !showAll,
              !hasScrollTarget else {
            return (messages, 0)
        }

        if !hydrated {
            let cap = min(messages.count, initialFrameMessageLimit)
            let hiddenCount = max(0, messages.count - cap)
            guard hiddenCount > 0 else { return (messages, 0) }
            return (Array(messages.suffix(cap)), hiddenCount)
        }

        guard messages.count > eagerTimelineMinimumMessages else {
            return (messages, 0)
        }

        var count = 0
        var cumulativeChars = 0
        let maxMessages = min(messages.count, eagerTimelineWindowLimit)

        for msg in messages.reversed() {
            guard count < maxMessages else { break }
            let effectiveChars = msg.isChapterBoundary ? 0 : min(msg.content.count, megaMessagePreviewLength)
            if count >= eagerTimelineMinimumMessages && cumulativeChars + effectiveChars > eagerTimelineCharBudget {
                break
            }
            cumulativeChars += effectiveChars
            count += 1
            if count >= eagerTimelineMinimumMessages && cumulativeChars >= eagerTimelineCharBudget {
                break
            }
        }

        let hiddenCount = max(0, messages.count - count)
        guard hiddenCount > 0 else { return (messages, 0) }
        return (Array(messages.suffix(count)), hiddenCount)
    }

    static func megaMessagePreview(
        for text: String,
        maxLength: Int = megaMessagePreviewLength
    ) -> String {
        guard maxLength > 0, text.count > maxLength else { return text }

        let hardEnd = text.index(text.startIndex, offsetBy: maxLength)
        let prefixSlice = text[..<hardEnd]
        let minSnapOffset = max(0, (maxLength * 3) / 4)
        let minSnapIndex = text.index(text.startIndex, offsetBy: minSnapOffset)

        let snapEnd: String.Index
        if let lastNewline = prefixSlice.lastIndex(of: "\n"), lastNewline >= minSnapIndex {
            snapEnd = lastNewline
        } else if let lastWhitespace = prefixSlice.lastIndex(where: { $0.isWhitespace }), lastWhitespace >= minSnapIndex {
            snapEnd = lastWhitespace
        } else {
            snapEnd = hardEnd
        }

        var preview = String(text[..<snapEnd])
        while preview.last?.isWhitespace == true {
            preview.removeLast()
        }

        var fenceCount = 0
        var searchStart = preview.startIndex
        while let range = preview.range(of: "```", range: searchStart..<preview.endIndex) {
            fenceCount += 1
            searchStart = range.upperBound
        }
        if fenceCount % 2 == 1 {
            preview.append("\n```")
        }

        return preview
    }

    private var needsTimelineHydration: Bool {
        guard state.scrollToMessageId == nil, !isShowingAllTimelineMessages else { return false }
        return !timelineMessages.isEmpty
    }

    private var effectiveHydrated: Bool {
        isTimelineHydrated || !needsTimelineHydration
    }

    private var timelineWindow: (displayed: [AIChatMessage], hiddenCount: Int) {
        Self.windowedTimelineMessages(
            from: timelineMessages,
            showAll: isShowingAllTimelineMessages,
            hasScrollTarget: state.scrollToMessageId != nil,
            hydrated: effectiveHydrated
        )
    }

    private var hiddenEarlierMessageCount: Int {
        timelineWindow.hiddenCount
    }

    private var displayedTimelineMessages: [AIChatMessage] {
        timelineWindow.displayed
    }

    private var hasNonBoundaryMessages: Bool {
        timelineMessages.contains { !$0.isChapterBoundary }
    }

    private var latestAssistantMessageId: UUID? {
        timelineMessages.last(where: { $0.role == .assistant })?.id
    }

    private var isUltraCompact: Bool {
        cardHeight < 175
    }

    public var body: some View {
        VStack(spacing: isUltraCompact ? 4 : 6) {
            if state.isCurrentSessionIncognito {
                incognitoStatusStrip
                    .zIndex(13)
            }

            if let notice = state.completedSubagentNotice {
                completedSubagentNoticeBanner(notice: notice)
                    .zIndex(12)
            }

            if let brief = state.activeRitualBrief {
                AIRitualBriefBannerView(
                    brief: brief,
                    accentColor: roleColor,
                    isCollapsed: isRitualBannerCollapsed || isUltraCompact,
                    canCollapse: !isUltraCompact,
                    onToggleCollapse: {
                        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                            isRitualBannerCollapsed.toggle()
                        }
                    },
                    onSynthesize: {
                        scrollController.jumpToBottom()
                        withAnimation(PurahMotionPolicy.surfaceSoft) {
                            state.openActiveRitualInThread(store: store)
                        }
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    },
                    onSaveToNotes: {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.saveActiveRitualToNotes(store: store)
                        }
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                    },
                    onDismiss: {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.dismissActiveRitual()
                        }
                    }
                )
                .zIndex(11)
            }

            if let livingNote = state.currentPinnedLivingNote() {
                pinnedLivingNoteStrip(note: livingNote)
                    .zIndex(10)
            }

            timelineArea
                .frame(
                    maxWidth: .infinity,
                    minHeight: isUltraCompact ? 42 : min(76, cardHeight * 0.32),
                    maxHeight: .infinity
                )
                .background {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard isComposerExpanded else { return }
                            guard ProcessInfo.processInfo.systemUptime >= suppressTimelineCollapseUntil else { return }
                            collapseComposer()
                        }
                }
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard isComposerExpanded else { return }
                        guard ProcessInfo.processInfo.systemUptime >= suppressTimelineCollapseUntil else { return }
                        collapseComposer()
                    }
                )
                .zIndex(1)

            if let req = state.pendingPermissionRequest {
                filePermissionBanner(req: req)
                    .zIndex(15)
            }

            if let toolReq = state.pendingToolPermission {
                toolPermissionBanner(req: toolReq)
                    .zIndex(20)
            }

            AIAssistantComposerDockView(
                role: role,
                state: state,
                store: store,
                cardHeight: cardHeight,
                isUltraCompact: isUltraCompact,
                hasExplicitInitialComposerState: hasExplicitInitialComposerState,
                isComposerExpanded: $isComposerExpanded,
                composerFocusRequest: $composerFocusRequest,
                composerBlurRequest: $composerBlurRequest,
                suppressTimelineCollapseUntil: $suppressTimelineCollapseUntil,
                onFollowTail: {
                    scrollController.jumpToBottom()
                }
            )
            .zIndex(200)
        }
        .frame(width: cardWidth, height: cardHeight)
        .overlay {
            if isDropTargeted {
                dropTargetOverlay
                    .allowsHitTesting(false)
            }
        }
        .onDrop(
            of: AISingleZoneDropDelegate.acceptedTypes,
            delegate: AISingleZoneDropDelegate(
                state: state,
                target: .timelineComposer,
                isDropTargeted: $isDropTargeted,
                dropSessionConcluded: $dropSessionConcluded,
                onDropStaged: {
                    isDropTargeted = false
                    expandComposer(focus: true)
                }
            )
        )
        .task(id: role.id) {
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            state.refreshLightScreenContext(for: role)
        }
        .onChange(of: store.activeDrawerPodId) { _, newPodId in
            if newPodId == "ai" {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled, store.activeDrawerPodId == "ai" else { return }
                    state.evaluateRituals(store: store, triggerRailGlowIfClosed: false)
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled, store.activeDrawerPodId == "ai" else { return }
                    state.refreshLightScreenContext(for: role)
                }
            }
        }
        .onChange(of: state.activeRitualBrief?.id) { _, _ in
            isRitualBannerCollapsed = false
        }
        .onChange(of: state.activeSessionId) { _, _ in
            isShowingAllTimelineMessages = false
            expandedMegaMessageIds.removeAll()
            isTimelineHydrated = true
        }
        .onExitCommand {
            if state.isStreaming {
                state.stopStreaming()
            } else if state.isSlashMenuVisible {
                state.dismissSlashMenu()
            } else if isComposerExpanded {
                collapseComposer()
            }
        }
    }

    @ViewBuilder
    private var timelineArea: some View {
        if !hasNonBoundaryMessages && !state.isStreaming {
            emptyWelcomeState
        } else {
            ScrollViewReader { proxy in
                ZStack(alignment: .bottomTrailing) {
                    PurahScrollableBody(indicators: .automatic) {
                        VStack(alignment: .leading, spacing: 10) {
                            if effectiveHydrated && hiddenEarlierMessageCount > 0 {
                                HStack {
                                    Spacer(minLength: 0)
                                    Button {
                                        withAnimation(PurahMotionPolicy.surfaceSoft) {
                                            isShowingAllTimelineMessages = true
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundColor(roleColor.adaptiveInk(for: colorScheme))
                                            Text(String(format: "ai.timeline.showEarlier".localized, hiddenEarlierMessageCount))
                                                .font(tokens.bodyFont(size: 9, weight: .semibold))
                                                .foregroundColor(tokens.hudSecondaryInk)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            Capsule()
                                                .fill(tokens.controlFill)
                                        )
                                        .overlay(
                                            Capsule()
                                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 2)
                            }

                            ForEach(displayedTimelineMessages) { message in
                                timelineRow(for: message)
                                    .id(message.id)
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("assistantTimelineBottomAnchor")
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 10)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .contentShape(Rectangle())
                    }
                    .purahTailFollow(controller: scrollController)
                    .onChange(of: timelineMessages.count) { oldCount, newCount in
                        if newCount > oldCount, timelineMessages.last?.role == .user {
                            scrollController.jumpToBottom()
                            DispatchQueue.main.async {
                                guard scrollController.hasScrollableOverflow || timelineMessages.count > 4 else { return }
                                scrollController.jumpToBottom {
                                    proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                                }
                            }
                        } else if scrollController.shouldAutoScrollOnContentUpdate {
                            DispatchQueue.main.async {
                                guard scrollController.shouldAutoScrollOnContentUpdate,
                                      scrollController.hasScrollableOverflow || timelineMessages.count > 4 else { return }
                                scrollController.performProgrammaticScrollToBottom(animated: false) {
                                    proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                                }
                            }
                        }
                    }
                    .onChange(of: timelineMessages.last?.content) { _, _ in
                        if scrollController.hasScrollableOverflow || timelineMessages.count > 4 {
                            scrollController.scheduleStreamingTailScroll(using: proxy)
                        }
                    }
                    .onChange(of: timelineMessages.last?.reasoningContent) { _, _ in
                        if scrollController.hasScrollableOverflow || timelineMessages.count > 4 {
                            scrollController.scheduleStreamingTailScroll(using: proxy)
                        }
                    }
                    .onChange(of: timelineMessages.last?.toolSteps.count) { _, _ in
                        if scrollController.hasScrollableOverflow || timelineMessages.count > 4 {
                            scrollController.scheduleStreamingTailScroll(using: proxy)
                        }
                    }
                    .onChange(of: state.liveStatusText) { _, _ in
                        if state.isStreaming && (scrollController.hasScrollableOverflow || timelineMessages.count > 4) {
                            scrollController.scheduleStreamingTailScroll(using: proxy)
                        }
                    }
                    .onChange(of: isComposerExpanded) { _, _ in
                        if scrollController.shouldAutoScrollOnContentUpdate {
                            DispatchQueue.main.async {
                                guard scrollController.shouldAutoScrollOnContentUpdate,
                                      scrollController.hasScrollableOverflow || timelineMessages.count > 4 else { return }
                                scrollController.performProgrammaticScrollToBottom(animated: false) {
                                    proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                                }
                            }
                        }
                    }
                    .onChange(of: store.activeDrawerPodId) { _, newPodId in
                        if newPodId == "ai" && scrollController.shouldAutoScrollOnContentUpdate {
                            DispatchQueue.main.async {
                                guard scrollController.shouldAutoScrollOnContentUpdate,
                                      scrollController.hasScrollableOverflow || timelineMessages.count > 4 else { return }
                                scrollController.performProgrammaticScrollToBottom(animated: false) {
                                    proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                                }
                            }
                        }
                    }
                    .onChange(of: state.scrollToMessageNonce) { _, _ in
                        guard let targetId = state.scrollToMessageId else { return }
                        let needsExpansion = !isShowingAllTimelineMessages
                            && Self.windowedTimelineMessages(
                                from: timelineMessages,
                                showAll: false,
                                hasScrollTarget: false
                            ).hiddenCount > 0
                        if needsExpansion {
                            isShowingAllTimelineMessages = true
                        }
                        scrollController.disengageForManualNavigation()
                        if needsExpansion {
                            DispatchQueue.main.async {
                                withAnimation(PurahMotionPolicy.surface) {
                                    proxy.scrollTo(targetId, anchor: .center)
                                }
                            }
                        } else {
                            withAnimation(PurahMotionPolicy.surface) {
                                proxy.scrollTo(targetId, anchor: .center)
                            }
                        }
                    }
                    .onAppear {
                        scrollController.onReattachedToTail = {
                            scrollController.performProgrammaticScrollToBottom(animated: false) {
                                proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                            }
                        }
                        scrollController.onOverflowBecameAvailable = {
                            guard scrollController.shouldAutoScrollOnContentUpdate else { return }
                            scrollController.performProgrammaticScrollToBottom(animated: false) {
                                proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                            }
                        }
                        if state.scrollToMessageId != nil {
                            if Self.windowedTimelineMessages(
                                from: timelineMessages,
                                showAll: isShowingAllTimelineMessages,
                                hasScrollTarget: false
                            ).hiddenCount > 0 {
                                isShowingAllTimelineMessages = true
                            }
                            DispatchQueue.main.async {
                                if let targetId = state.scrollToMessageId {
                                    proxy.scrollTo(targetId, anchor: .center)
                                }
                            }
                        } else if scrollController.hasScrollableOverflow,
                                  scrollController.shouldAutoScrollOnContentUpdate,
                                  !scrollController.isProgrammaticScrollInFlight {
                            DispatchQueue.main.async {
                                guard scrollController.shouldAutoScrollOnContentUpdate,
                                      scrollController.hasScrollableOverflow,
                                      !scrollController.isProgrammaticScrollInFlight else { return }
                                scrollController.performProgrammaticScrollToBottom(animated: false) {
                                    proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                                }
                            }
                        }
                    }
                    .onDisappear {
                        scrollController.onReattachedToTail = nil
                        scrollController.onOverflowBecameAvailable = nil
                        scrollController.cancelPendingStreamingTailScroll()
                    }

                    if scrollController.showsJumpToBottom {
                        FloatingScrollToBottomButton(accentColor: roleColor) {
                            scrollController.jumpToBottom {
                                proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                            }
                        }
                    }
                }
                .task {
                    guard !isTimelineHydrated, needsTimelineHydration else { return }
                    try? await Task.sleep(for: .milliseconds(320))
                    guard !Task.isCancelled else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        isTimelineHydrated = true
                    }
                    if scrollController.shouldAutoScrollOnContentUpdate {
                        DispatchQueue.main.async {
                            guard scrollController.shouldAutoScrollOnContentUpdate else { return }
                            scrollController.performProgrammaticScrollToBottom(animated: false) {
                                proxy.scrollTo("assistantTimelineBottomAnchor", anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
    }

    private var emptyWelcomeState: some View {
        let suggestions: [(icon: String, text: String)] = [
            ("macwindow", "ai.thread.prompt1".localized),
            ("calendar", "ai.thread.prompt2".localized),
            ("chevron.left.forwardslash.chevron.right", "ai.thread.prompt3".localized)
        ]
        _ = AIHTTPReachabilityTracker.shared.revision
        let availability = state.cachedAvailability ?? AIAssistantAvailability.current(
            storage: state.storage,
            secretStore: state.secretStore
        )
        let detectedCLIs = state.aiService.availableCLIs
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        return PurahScrollableBody {
            VStack(spacing: isUltraCompact ? 4 : 8) {
                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    Image(systemName: role.id == AIQuickActionType.ask.id ? "sparkles" : role.systemIcon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(roleColor)
                    Text(role.id == AIQuickActionType.ask.id ? "ai.thread.welcomeTitle".localized : role.title)
                        .font(tokens.displayFont(size: 11.5, weight: .bold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(ink.opacity(0.90))
                }

                if !isUltraCompact {
                    if availability.state == .unavailable {
                        VStack(spacing: 6) {
                            Text("ai.welcome.setupHint".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.warningAccent)
                                .multilineTextAlignment(.center)

                            HStack(spacing: 6) {
                                if let preferredCLI = detectedCLIs.first(where: { $0 != .custom }) {
                                    Button {
                                        state.quickEnableCLI(preferredCLI)
                                    }                                     label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "terminal.fill")
                                                .font(.system(size: 8.5, weight: .semibold))
                                            Text(String(format: "ai.welcome.useCLI".localized, preferredCLI.displayName))
                                                .font(tokens.bodyFont(size: 9.5, weight: .bold))
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                        }
                                        .foregroundColor(roleColor.contrastingSolidInk)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(roleColor)
                                        .cornerRadius(controlRadius)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    store.openPluginSettings(id: "ai")
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "slider.horizontal.3")
                                            .font(.system(size: 8.5, weight: .semibold))
                                        Text("ai.welcome.openSettings".localized)
                                            .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    .foregroundColor(ink)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(tokens.controlFill)
                                    .cornerRadius(controlRadius)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                            .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .fill(tokens.warningAccent.opacity(isDark ? 0.12 : 0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .stroke(tokens.warningAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                        )
                        .padding(.horizontal, 8)
                    } else {
                        Text(state.selectedProvider == .appleIntelligence
                             ? "ai.welcome.appleLeanHint".localized
                             : "ai.thread.welcomeSubtitle".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    VStack(spacing: 4) {
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { _, item in
                            Button {
                                suppressTimelineCollapseUntil = ProcessInfo.processInfo.systemUptime + 0.15
                                scrollController.jumpToBottom()
                                state.sendPrompt(item.text, role: role, includeHistory: rolePolicy.tier == .assistant)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundColor(roleColor)
                                        .frame(width: 14)
                                    Text(item.text)
                                        .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                        .foregroundColor(ink.opacity(0.84))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.up.circle.fill")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundColor(roleColor.opacity(0.8))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4.5)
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
                        }
                    }
                    .padding(.horizontal, 8)

                    if !state.playbooks.isEmpty {
                        welcomePlaybooksStrip(controlRadius: controlRadius)
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .onChange(of: AIHTTPReachabilityTracker.shared.revision) { _, _ in
            state.refreshAvailability()
        }
    }

    // MARK: - Welcome State Playbooks Strip
    @ViewBuilder
    private func welcomePlaybooksStrip(controlRadius: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "bolt.heart.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(roleColor)
                Text("ai.playbook.sectionTitle".localized)
                    .font(tokens.displayFont(size: 8.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudSecondaryInk)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(state.playbooks) { playbook in
                        Button {
                            suppressTimelineCollapseUntil = ProcessInfo.processInfo.systemUptime + 0.15
                            scrollController.jumpToBottom()
                            state.runPlaybook(playbook, store: store)
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: playbook.systemIcon)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(roleColor.adaptiveInk(for: colorScheme))
                                Text(playbook.resolvedTitle)
                                    .font(tokens.bodyFont(size: 9, weight: .semibold))
                                    .foregroundColor(ink.opacity(0.90))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 7.5)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .fill(tokens.controlFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(roleColor.opacity(0.28), lineWidth: tokens.geometry.borderWidth)
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .help(playbook.resolvedSubtitle.isEmpty ? playbook.resolvedTitle : playbook.resolvedSubtitle)
                        .accessibilityLabel(playbook.resolvedTitle)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 14)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .focusable(false)
            .frame(height: 24)
            .mask(
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 14)
                }
            )
        }
    }

    @ViewBuilder
    private func timelineRow(for message: AIChatMessage) -> some View {
        if message.isChapterBoundary {
            chapterBoundaryRow(message: message)
        } else if message.role == .user {
            userTurnBubble(message: message)
        } else if message.role == .assistant {
            assistantTurnBlock(message: message)
        }
    }

    private func chapterBoundaryRow(message: AIChatMessage) -> some View {
        let iconName: String = {
            switch message.chapterReason {
            case .manualNewTopic:
                return "text.line.first.and.arrowtriangle.forward"
            case .idleGap, .newDay, .none:
                return "clock"
            }
        }()

        let labelText: String = {
            let stamp = message.timestamp.formatted(date: .abbreviated, time: .shortened)
            switch message.chapterReason {
            case .manualNewTopic:
                return "\("ai.chapter.newTopic".localized) · \(stamp)"
            case .newDay, .idleGap, .none:
                return stamp
            }
        }()

        return HStack(spacing: 6) {
            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: 1)

            HStack(spacing: 4) {
                Image(systemName: iconName)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                Text(labelText)
                    .font(tokens.monoFont(size: 8.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(tokens.controlFill)
            )
            .overlay(
                Capsule()
                    .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
            )
            .fixedSize()

            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: 1)
        }
        .padding(.vertical, 3)
    }

    private func userTurnBubble(message: AIChatMessage) -> some View {
        let isHovered = hoveredUserMessageId == message.id
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        return HStack(alignment: .bottom, spacing: 6) {
            Spacer(minLength: 36)

            if isHovered {
                HStack(spacing: 4) {
                    Button {
                        state.toggleStarMessage(id: message.id)
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        Image(systemName: message.isStarred ? "star.fill" : "star")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(message.isStarred ? tokens.warningAccent : tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("ai.turn.starHelp".localized)
                    .accessibilityLabel("ai.turn.starHelp".localized)

                    Text(message.timestamp.formatted(date: .omitted, time: .shortened))
                        .font(tokens.monoFont(size: 8, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .transition(.opacity)
            } else if message.isStarred {
                Image(systemName: "star.fill")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(tokens.warningAccent)
            }

            VStack(alignment: .trailing, spacing: 4) {
                if !message.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(message.attachments) { attachment in
                                userAttachmentPill(attachment, radius: controlRadius)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .focusable(false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                if !message.content.isEmpty {
                    let isMegaUserMessage = message.content.count > Self.megaMessageCollapseThreshold
                    let isMegaExpanded = expandedMegaMessageIds.contains(message.id)
                    let userPreviewLimit = effectiveHydrated
                        ? Self.megaMessagePreviewLength
                        : min(Self.megaMessagePreviewLength, Self.initialFrameMegaMessagePreviewLength)
                    let displayedUserContent = (isMegaUserMessage && !isMegaExpanded)
                        ? Self.megaMessagePreview(for: message.content, maxLength: userPreviewLimit)
                        : message.content

                    Text(displayedUserContent)
                        .font(tokens.bodyFont(size: 11, weight: .regular))
                        .foregroundColor(ink.opacity(0.95))
                        .modifier(PurahConditionalTextSelectionModifier(isEnabled: effectiveHydrated))
                        .multilineTextAlignment(.leading)

                    if isMegaUserMessage {
                        megaMessageToggleButton(
                            messageId: message.id,
                            totalCharCount: message.content.count,
                            isExpanded: isMegaExpanded,
                            accentColor: tokens.primaryAccent
                        )
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(tokens.primaryAccent.opacity(isDark ? 0.18 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .stroke(tokens.primaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
            )
        }
        .onHover { hovering in
            withAnimation(PurahMotionPolicy.hoverSoft) {
                hoveredUserMessageId = hovering ? message.id : (hoveredUserMessageId == message.id ? nil : hoveredUserMessageId)
            }
        }
    }

    @ViewBuilder
    private func userAttachmentPill(_ attachment: AIAttachmentItem, radius: CGFloat) -> some View {
        HStack(spacing: 4) {
            if attachment.kind == .image,
               let path = attachment.filePath,
               let nsImg = AIThreadThumbnailCache.image(forPath: path) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 18, height: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            } else {
                Image(systemName: attachment.kind == .code ? "chevron.left.forwardslash.chevron.right" : "doc.text")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(tokens.primaryAccent)
            }

            Text((attachment.name as NSString).lastPathComponent)
                .font(tokens.monoFont(size: 8.5, weight: .medium))
                .foregroundColor(ink.opacity(0.85))
                .lineLimit(1)
                .frame(maxWidth: 120)
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 2.5)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    private func assistantTurnBlock(message: AIChatMessage) -> some View {
        let isLatestTurn = message.id == latestAssistantMessageId
        let isStreamingThisTurn = state.isStreaming && isLatestTurn
        let afterActionStrip = message.content.contains(AIActionDraftParser.actionFenceTag)
            ? AIActionDraftParser.strippingActionBlock(from: message.content)
            : message.content
        let cleanContent = afterActionStrip.contains(AISubagentDispatchParser.fenceTag)
            ? AISubagentDispatchParser.strippingSubagentBlocks(afterActionStrip)
            : afterActionStrip
        let pendingDrafts = message.content.contains(AIActionDraftParser.actionFenceTag)
            ? AIActionDraftParser.extractAll(from: message.content)
            : []
        let toolSteps = (isStreamingThisTurn && !state.liveToolSteps.isEmpty) ? state.liveToolSteps : message.toolSteps

        return VStack(alignment: .leading, spacing: 5) {
            if let subagentResult = message.subagentResult {
                subagentResultCardView(message: message, payload: subagentResult, fallbackContent: cleanContent)
            } else {
                if !toolSteps.isEmpty {
                    collapsibleToolTraceView(messageId: message.id, steps: toolSteps, isActivelyStreaming: isStreamingThisTurn)
                }

                let hasReasoning = !(message.reasoningContent?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty ?? true)

                if let reasoning = message.reasoningContent,
                   !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    collapsibleReasoningView(messageId: message.id, reasoning: reasoning, isStreamingThisTurn: isStreamingThisTurn && cleanContent.isEmpty)
                }

                if isStreamingThisTurn && cleanContent.isEmpty && !hasReasoning {
                    let statusLabel = state.liveRunningToolTitle
                        ?? state.liveStatusText
                        ?? "ai.status.thinking".localized
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            StreamingCursorPulseView(accentColor: roleColor)
                            Text(statusLabel)
                                .font(tokens.bodyFont(size: 10, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        AIShimmerSingleLineView(roleColor: roleColor, widthFraction: 1.0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .fill(tokens.controlFill.opacity(0.65))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .stroke(roleColor.opacity(0.22), lineWidth: tokens.geometry.borderWidth)
                    )
                } else if !cleanContent.isEmpty {
                    let isMegaMessage = !isStreamingThisTurn && cleanContent.count > Self.megaMessageCollapseThreshold
                    let isMegaExpanded = expandedMegaMessageIds.contains(message.id)
                    let assistantPreviewLimit = (effectiveHydrated || isStreamingThisTurn)
                        ? Self.megaMessagePreviewLength
                        : min(Self.megaMessagePreviewLength, Self.initialFrameMegaMessagePreviewLength)
                    let displayedContent = (isMegaMessage && !isMegaExpanded)
                        ? Self.megaMessagePreview(for: cleanContent, maxLength: assistantPreviewLimit)
                        : cleanContent

                    VStack(alignment: .leading, spacing: 3) {
                        if message.isError {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(tokens.dangerAccent)
                                    .padding(.top, 1.5)
                                Text(displayedContent)
                                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                                    .foregroundColor(tokens.dangerAccent)
                                    .modifier(PurahConditionalTextSelectionModifier(isEnabled: effectiveHydrated))
                            }
                            .padding(7)
                            .background(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .fill(tokens.dangerAccent.opacity(isDark ? 0.14 : 0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .stroke(tokens.dangerAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                            )
                        } else {
                            CachedInlineMarkdownView(
                                markdown: displayedContent,
                                fontSize: 11.5,
                                accentColor: roleColor,
                                isDark: isDark,
                                themePackId: ThemeManager.shared.activeThemePackId,
                                rendersChecklists: true,
                                allowsTextSelection: effectiveHydrated,
                                onToggleChecklist: { lineIndex in
                                    state.toggleChecklistLine(
                                        at: lineIndex,
                                        inMessageId: message.id,
                                        displayedText: cleanContent
                                    )
                                }
                            )
                            .equatable()
                        }

                        if isMegaMessage {
                            megaMessageToggleButton(
                                messageId: message.id,
                                totalCharCount: cleanContent.count,
                                isExpanded: isMegaExpanded,
                                accentColor: message.isError ? tokens.dangerAccent : roleColor
                            )
                            .padding(.top, 2)
                        }

                        if isStreamingThisTurn {
                            StreamingCursorPulseView(accentColor: roleColor)
                        }
                    }
                    .purahContextMenu(store: store) {
                        guard let payload = AIAssistantDrawerView.replyHandoffPayload(
                            text: cleanContent,
                            roleTitle: message.roleTitle ?? role.title
                        ) else {
                            return []
                        }
                        var entries: [PurahDropdownEntry] = [
                            .item(PurahDropdownItem(
                                id: "ai-thread-copy-\(message.id.uuidString)",
                                title: "ai.action.copy".localized,
                                systemImage: "doc.on.doc",
                                showsCheckmark: false
                            ) {
                                copyMessageText(cleanContent)
                            })
                        ]
                        if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
                            entries.append(.separator("ai-thread-handoff-\(message.id.uuidString)"))
                            entries.append(sendTo)
                        }
                        return entries
                    }
                }

                if !pendingDrafts.isEmpty {
                    if pendingDrafts.count >= 2 {
                        AIActionPlanGroupView(
                            messageId: message.id,
                            drafts: pendingDrafts,
                            accentColor: roleColor,
                            state: state,
                            onSaveSingle: { index, editedDraft, container in
                                saveDraft(
                                    editedDraft,
                                    container: container,
                                    messageID: message.id,
                                    draftIndex: index,
                                    totalCount: pendingDrafts.count
                                )
                            },
                            onRunAll: {
                                _ = state.executeActionPlan(
                                    drafts: pendingDrafts,
                                    messageID: message.id,
                                    store: store
                                )
                                SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                            }
                        )
                    } else if let draft = pendingDrafts.first {
                        let draftKey = AIAssistantPluginState.actionDraftKey(messageId: message.id, index: 0)
                        AIActionDraftCard(
                            stableId: draftKey,
                            draft: draft,
                            accentColor: roleColor,
                            isSaved: state.isActionDraftSaved(
                                messageId: message.id,
                                index: 0,
                                totalCount: 1
                            ),
                            isRunning: state.runningActionDraftKeys.contains(draftKey),
                            originalNoteContent: state.originalNoteContent(for: draft)
                        ) { editedDraft, container in
                            saveDraft(
                                editedDraft,
                                container: container,
                                messageID: message.id,
                                draftIndex: 0,
                                totalCount: 1
                            )
                        }
                    }
                }

                let isHovered = hoveredAssistantMessageId == message.id
                if !isStreamingThisTurn && !cleanContent.isEmpty {
                    if effectiveHydrated || isHovered {
                        assistantTurnFooter(
                            message: message,
                            cleanContent: cleanContent,
                            isLatestTurn: isLatestTurn,
                            isHovered: isHovered
                        )
                    } else {
                        Color.clear
                            .frame(height: 18)
                            .accessibilityHidden(true)
                    }
                    if let receipt = message.memoryReceipt {
                        memoryReceiptChip(receipt: receipt, messageId: message.id)
                    }
                }

                if isLatestTurn && !state.isStreaming && !message.choices.isEmpty {
                    if effectiveHydrated || isHovered {
                        AIChoiceButtonsView(choices: message.choices, accentColor: roleColor) { choice in
                            scrollController.jumpToBottom()
                            state.sendPrompt(choice, role: role, includeHistory: true)
                        }
                    } else {
                        Color.clear
                            .frame(height: 20)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredAssistantMessageId = message.id
            } else if hoveredAssistantMessageId == message.id {
                hoveredAssistantMessageId = nil
            }
        }
    }

    @ViewBuilder
    private func megaMessageToggleButton(
        messageId: UUID,
        totalCharCount: Int,
        isExpanded: Bool,
        accentColor: Color
    ) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let effectiveAccent = accentColor.adaptiveInk(for: colorScheme)
        let title = isExpanded
            ? "ai.timeline.collapseLongMessage".localized
            : String(format: "ai.timeline.expandLongMessage".localized, totalCharCount)

        Button {
            withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                if isExpanded {
                    expandedMegaMessageIds.remove(messageId)
                } else {
                    expandedMegaMessageIds.insert(messageId)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                Text(title)
                    .font(tokens.bodyFont(size: 9, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(effectiveAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(accentColor.opacity(isDark ? 0.14 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(accentColor.opacity(0.28), lineWidth: tokens.geometry.borderWidth)
            )
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func subagentResultCardView(
        message: AIChatMessage,
        payload: AISubagentResultPayload,
        fallbackContent: String
    ) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let isFailed = payload.status == .failed
        let statusAccent = isFailed ? tokens.dangerAccent : roleColor
        let isExpanded = expandedSubagentMessageIds.contains(message.id)
        let trimmedSummary = payload.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFull = payload.fullOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMoreDetail = trimmedFull.count > trimmedSummary.count + 24
        let displayedText: String = {
            let preferred = isExpanded ? trimmedFull : trimmedSummary
            if !preferred.isEmpty { return preferred }
            if !trimmedFull.isEmpty { return trimmedFull }
            return fallbackContent.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        let copyPayload = trimmedFull.isEmpty ? displayedText : trimmedFull
        let disclosureTitle = isExpanded
            ? "ai.subagent.hideReport".localized
            : "ai.subagent.showReport".localized

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: isFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(statusAccent)

                Text("ai.subagent.resultBadge".localized)
                    .font(tokens.monoFont(size: 8, weight: .semibold))
                    .foregroundColor(statusAccent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(statusAccent.opacity(isDark ? 0.18 : 0.13))
                    )
                    .fixedSize()

                Text(payload.title)
                    .font(tokens.displayFont(size: 10, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(ink.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(formatSubagentDuration(ms: payload.durationMs))
                    .font(tokens.monoFont(size: 9.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .fixedSize()

                Button {
                    state.currentInputText = String(format: "ai.subagent.followUpPrefix".localized, payload.title)
                    expandComposer(focus: true)
                } label: {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .help("ai.subagent.followUpHelp".localized)
                .accessibilityLabel("ai.subagent.followUpHelp".localized)

                Button {
                    copyMessageText(copyPayload)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .help("ai.action.copy".localized)
                .accessibilityLabel("ai.action.copy".localized)
            }

            if !payload.toolSteps.isEmpty {
                collapsibleToolTraceView(
                    messageId: message.id,
                    steps: payload.toolSteps,
                    isActivelyStreaming: false
                )
            }

            if !displayedText.isEmpty {
                if isFailed {
                    Text(displayedText)
                        .font(tokens.bodyFont(size: 10.5, weight: .medium))
                        .foregroundColor(tokens.dangerAccent)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    CachedInlineMarkdownView(
                        markdown: displayedText,
                        fontSize: 11,
                        accentColor: roleColor,
                        isDark: isDark,
                        themePackId: ThemeManager.shared.activeThemePackId,
                        rendersChecklists: false
                    )
                    .equatable()
                }
            }

            if hasMoreDetail {
                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        if expandedSubagentMessageIds.contains(message.id) {
                            expandedSubagentMessageIds.remove(message.id)
                        } else {
                            expandedSubagentMessageIds.insert(message.id)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                        Text(disclosureTitle)
                            .font(tokens.displayFont(size: 9, weight: .semibold))
                            .tracking(tokens.titleTracking)
                    }
                    .foregroundColor(statusAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(statusAccent.opacity(isDark ? 0.14 : 0.10))
                    )
                }
                .buttonStyle(.plain)
                .help(disclosureTitle)
                .accessibilityLabel(disclosureTitle)
            }

            if let receipt = message.memoryReceipt {
                memoryReceiptChip(receipt: receipt, messageId: message.id)
            }
        }
        .padding(8)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(isFailed ? tokens.dangerAccent.opacity(0.10) : tokens.controlFill)
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(
                        isFailed ? tokens.dangerAccent.opacity(0.32) : tokens.cardBorder,
                        lineWidth: tokens.geometry.borderWidth
                    )
            }
        )
        .purahContextMenu(store: store) {
            guard let handoff = AIAssistantDrawerView.replyHandoffPayload(
                text: copyPayload,
                roleTitle: payload.title
            ) else {
                return []
            }
            var entries: [PurahDropdownEntry] = [
                .item(PurahDropdownItem(
                    id: "ai-subagent-copy-\(message.id.uuidString)",
                    title: "ai.action.copy".localized,
                    systemImage: "doc.on.doc",
                    showsCheckmark: false
                ) {
                    copyMessageText(copyPayload)
                })
            ]
            if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: handoff, store: store) {
                entries.append(.separator("ai-subagent-handoff-\(message.id.uuidString)"))
                entries.append(sendTo)
            }
            return entries
        }
    }

    private func formatSubagentDuration(ms: Int) -> String {
        let clamped = max(0, ms)
        if clamped < 1_000 {
            return "\(clamped)ms"
        }
        let seconds = Double(clamped) / 1_000.0
        if seconds < 10.0 {
            return String(format: "%.1fs", seconds)
        }
        if seconds < 60.0 {
            return "\(Int(seconds.rounded()))s"
        }
        let totalSeconds = Int(seconds.rounded())
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        return remainingSeconds == 0 ? "\(minutes)m" : "\(minutes)m \(remainingSeconds)s"
    }

    private func assistantTurnFooter(
        message: AIChatMessage,
        cleanContent: String,
        isLatestTurn: Bool,
        isHovered: Bool
    ) -> some View {
        let showActionButtons = isLatestTurn || isHovered || message.isError
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let targetAppName = showActionButtons
            ? AmbientPerceptionService.shared.lastExternalAppName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let insertHelpText: String = {
            if let targetAppName, !targetAppName.isEmpty {
                return String(format: "ai.action.insertIntoAppHelp".localized, targetAppName)
            }
            return "ai.action.insertIntoActiveAppHelp".localized
        }()
        let hasPinnedLivingNote = showActionButtons ? (state.currentPinnedLivingNote() != nil) : false
        let livingNoteHelpKey = hasPinnedLivingNote ? "ai.livingNote.updateActionHelp" : "ai.livingNote.pinActionHelp"

        return HStack(spacing: 4) {
            if showActionButtons {
                Button {
                    copyMessageText(cleanContent)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help("ai.action.copy".localized)
                .accessibilityLabel("ai.action.copy".localized)

                Button {
                    insertIntoActiveApp(cleanContent)
                } label: {
                    Image(systemName: "arrow.uturn.backward.square")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help(insertHelpText)
                .accessibilityLabel(insertHelpText)

                Button {
                    state.toggleStarMessage(id: message.id)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Image(systemName: message.isStarred ? "star.fill" : "star")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(message.isStarred ? tokens.warningAccent : tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(message.isStarred ? tokens.warningAccent.opacity(0.14) : tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help("ai.turn.starHelp".localized)
                .accessibilityLabel("ai.turn.starHelp".localized)

                Button {
                    saveToQuickNotes(cleanContent)
                } label: {
                    Image(systemName: "note.text.badge.plus")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help("ai.action.saveToNotes".localized)
                .accessibilityLabel("ai.action.saveToNotes".localized)
                .purahContextMenu(store: store) {
                    [
                        .item(PurahDropdownItem(
                            id: "ai-turn-save-note-\(message.id.uuidString)",
                            title: "ai.action.saveToNotes".localized,
                            systemImage: "note.text.badge.plus",
                            showsCheckmark: false
                        ) {
                            saveToQuickNotes(cleanContent)
                        }),
                        .item(PurahDropdownItem(
                            id: "ai-turn-pin-living-\(message.id.uuidString)",
                            title: "ai.livingNote.pinAction".localized,
                            systemImage: "pin",
                            showsCheckmark: false
                        ) {
                            _ = state.pinTurnAsLivingNote(content: cleanContent, store: store)
                            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                        })
                    ]
                }

                Button {
                    _ = state.pinTurnAsLivingNote(content: cleanContent, store: store)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                } label: {
                    Image(systemName: hasPinnedLivingNote ? "pin.fill" : "pin")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(hasPinnedLivingNote ? roleColor : tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(hasPinnedLivingNote ? roleColor.opacity(0.14) : tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .help(livingNoteHelpKey.localized)
                .accessibilityLabel(livingNoteHelpKey.localized)

                Button {
                    state.retryAssistantMessage(message)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(message.isError ? tokens.dangerAccent : tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(message.isError ? tokens.dangerAccent.opacity(0.14) : tokens.controlFill)
                        )
                }
                .buttonStyle(.plain)
                .disabled(state.isStreaming)
                .help("ai.action.retry".localized)
                .accessibilityLabel("ai.action.retry".localized)
            } else if message.isStarred {
                Image(systemName: "star.fill")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(tokens.warningAccent)
            }

            if let model = message.resolvedModel?.trimmingCharacters(in: .whitespacesAndNewlines),
               !model.isEmpty {
                Text(model)
                    .font(tokens.monoFont(size: 8, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, showActionButtons ? 3 : 0)
            }

            Spacer(minLength: 0)
        }
        .frame(height: 18)
    }

    @ViewBuilder
    private var incognitoStatusStrip: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let accent = palette.secondaryAccent
        HStack(spacing: 5) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(accent)
                .fixedSize()

            Text("ai.incognito.bannerText".localized)
                .font(tokens.bodyFont(size: 9, weight: .medium))
                .foregroundColor(ink.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                    state.toggleCurrentSessionIncognito()
                }
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                Text("ai.incognito.exitAction".localized)
                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                    .foregroundColor(isDark ? ink.opacity(0.96) : accent.adaptiveInk(for: colorScheme))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(accent.opacity(isDark ? 0.34 : 0.16))
                    )
                    .overlay(
                        Capsule()
                            .stroke(accent.opacity(isDark ? 0.62 : 0.38), lineWidth: tokens.geometry.borderWidth)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("ai.incognito.exitHelp".localized)
            .accessibilityLabel("ai.incognito.exitHelp".localized)
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(accent.opacity(isDark ? 0.12 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(accent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
        )
    }

    @ViewBuilder
    private func pinnedLivingNoteStrip(note: NoteDocument) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        HStack(spacing: 5) {
            Image(systemName: "pin.fill")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(roleColor)

            Text(note.title)
                .font(tokens.displayFont(size: 9.5, weight: .semibold))
                .tracking(tokens.titleTracking)
                .foregroundColor(ink.opacity(0.90))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                if let notesPlugin = state.resolveNotesPlugin() {
                    notesPlugin.state.selectedNoteId = note.id
                }
                store.activateDrawer(podId: "notes")
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                Text("ai.livingNote.view".localized)
                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                    .foregroundColor(roleColor.adaptiveInk(for: colorScheme))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(roleColor.opacity(isDark ? 0.18 : 0.12))
                    )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("ai.livingNote.viewHelp".localized)
            .accessibilityLabel("ai.livingNote.viewHelp".localized)

            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.bindSessionToLivingNote(noteId: nil)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("ai.livingNote.unbindHelp".localized)
            .accessibilityLabel("ai.livingNote.unbindHelp".localized)
        }
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(roleColor.opacity(0.30), lineWidth: tokens.geometry.borderWidth)
        )
    }

    // MARK: - Turn Memory Receipt Chip
    private func memoryReceiptChip(receipt: MemoryTurnReceipt, messageId: UUID) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        return HStack(spacing: 5) {
            Button {
                withAnimation(PurahMotionPolicy.surfaceSoft) {
                    state.isShowingMemoryBook = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(receipt.isReverted ? tokens.hudSecondaryInk : palette.primaryAccent)

                    Text(receipt.summaryLabel)
                        .font(tokens.bodyFont(size: 9, weight: .medium))
                        .foregroundColor(receipt.isReverted ? tokens.hudSecondaryInk : ink.opacity(0.84))
                        .strikethrough(receipt.isReverted, color: tokens.hudSecondaryInk.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help("ai.memory.receipt.openHelp".localized)
            .accessibilityLabel("\(receipt.summaryLabel) — \("ai.memory.receipt.openHelp".localized)")

            if receipt.isReverted {
                Text("ai.memory.receipt.reverted".localized)
                    .font(tokens.monoFont(size: 8, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlFill)
                    )
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.undoMemoryReceipt(for: messageId)
                    }
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Text("ai.memory.receipt.undo".localized)
                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(palette.primaryAccent.opacity(isDark ? 0.16 : 0.11))
                        )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("ai.memory.receipt.undoHelp".localized)
                .accessibilityLabel("ai.memory.receipt.undoHelp".localized)
            }
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.controlFill.opacity(0.8))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    @ViewBuilder
    private func collapsibleReasoningView(
        messageId: UUID,
        reasoning: String,
        isStreamingThisTurn: Bool
    ) -> some View {
        let isExpanded = isStreamingThisTurn || expandedReasoningMessageIds.contains(messageId)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(PurahMotionPolicy.surfaceSoft) {
                    if expandedReasoningMessageIds.contains(messageId) {
                        expandedReasoningMessageIds.remove(messageId)
                    } else {
                        expandedReasoningMessageIds.insert(messageId)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text("ai.thought.process".localized)
                        .font(tokens.displayFont(size: 9, weight: .semibold))
                        .tracking(tokens.titleTracking)
                    if isStreamingThisTurn {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.60)
                    }
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7.5, weight: .bold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(tokens.controlFill)
                .foregroundColor(tokens.hudSecondaryInk)
                .cornerRadius(controlRadius)
            }
            .buttonStyle(.plain)
            .help("ai.thought.process".localized)
            .accessibilityLabel("ai.thought.process".localized)

            if isExpanded {
                AIThreadReasoningScrollView(
                    reasoning: reasoning,
                    isStreamingThisTurn: isStreamingThisTurn,
                    accentColor: roleColor,
                    controlRadius: controlRadius
                )
            }
        }
    }

    @ViewBuilder
    private func collapsibleToolTraceView(
        messageId: UUID,
        steps: [AIToolInvocationStep],
        isActivelyStreaming: Bool
    ) -> some View {
        let isExpanded = expandedToolTraceMessageIds.contains(messageId)
        let isHovered = hoveredToolTraceMessageId == messageId
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let hasError = steps.contains(where: \.isError)
        let isActivelyRunningTool = isActivelyStreaming && (state.liveRunningToolTitle?.isEmpty == false)
        let summaryText: String = {
            if isActivelyStreaming, let running = state.liveRunningToolTitle, !running.isEmpty {
                return String(format: "ai.tools.trace.running".localized, running)
            }
            if steps.count == 1 {
                return "ai.tools.trace.usedSingle".localized
            }
            return String(format: "ai.tools.trace.usedPlural".localized, steps.count)
        }()

        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(PurahMotionPolicy.hoverSoft) {
                    if expandedToolTraceMessageIds.contains(messageId) {
                        expandedToolTraceMessageIds.remove(messageId)
                    } else {
                        expandedToolTraceMessageIds.insert(messageId)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if isActivelyRunningTool {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.62)
                            .frame(width: 10, height: 10)
                    }

                    Image(systemName: "wrench.and.screwdriver.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(hasError ? tokens.warningAccent : tokens.primaryAccent)

                    Text(summaryText)
                        .font(tokens.displayFont(size: 9.5, weight: .semibold))
                        .tracking(tokens.titleTracking)
                        .foregroundColor(ink.opacity(0.88))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(isHovered ? tokens.controlElevatedFill : tokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(
                            hasError ? tokens.warningAccent.opacity(0.45) : tokens.cardBorder,
                            lineWidth: tokens.geometry.borderWidth
                        )
                )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(PurahMotionPolicy.hoverSoft) {
                    hoveredToolTraceMessageId = hovering ? messageId : (hoveredToolTraceMessageId == messageId ? nil : hoveredToolTraceMessageId)
                }
            }
            .help("ai.tools.trace.help".localized)
            .accessibilityLabel(summaryText)

            if isExpanded {
                PurahScrollableBody(indicators: .automatic) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(steps) { step in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Image(systemName: step.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundColor(step.isError ? tokens.warningAccent : tokens.successAccent)

                                    Text("\(step.sourceLabel) · \(step.displayTitle)")
                                        .font(tokens.bodyFont(size: 9, weight: .semibold))
                                        .foregroundColor(ink)
                                        .lineLimit(1)

                                    if !step.argumentsSummary.isEmpty {
                                        Text(step.argumentsSummary)
                                            .font(tokens.monoFont(size: 8, weight: .regular))
                                            .foregroundColor(tokens.hudSecondaryInk)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }

                                    Spacer(minLength: 4)

                                    Text("\(step.durationMs)ms")
                                        .font(tokens.monoFont(size: 8, weight: .medium))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                }

                                if !step.resultPreview.isEmpty {
                                    Text(step.resultPreview)
                                        .font(tokens.bodyFont(size: 8.5, weight: .regular))
                                        .foregroundColor(step.isError ? tokens.warningAccent : tokens.hudSecondaryInk)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .fill(tokens.controlFill)
                            )
                        }
                    }
                    .padding(5)
                }
                .frame(maxHeight: 96)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.recessedWellFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                )
            }
        }
    }

    private func expandComposer(focus: Bool = true) {
        suppressTimelineCollapseUntil = ProcessInfo.processInfo.systemUptime + 0.15
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
            isComposerExpanded = true
        }
        if focus {
            composerFocusRequest &+= 1
        }
    }

    private func collapseComposer() {
        guard isComposerExpanded else { return }
        if state.isSlashMenuVisible {
            state.dismissSlashMenu()
        }
        composerBlurRequest &+= 1
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
            isComposerExpanded = false
        }
    }

    private func filePermissionBanner(req: PendingFilePermissionRequest) -> some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tokens.warningAccent)
                Text("\("ai.permission.requestTitle".localized) \(req.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))")
                    .font(tokens.displayFont(size: 9.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(ink)
                    .lineLimit(1)
                Spacer()
            }

            HStack(spacing: 5) {
                Button {
                    state.approvePendingPermission(allowFolder: false)
                } label: {
                    Text("ai.permission.allow".localized)
                        .font(tokens.bodyFont(size: 9, weight: .bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundColor(tokens.successAccent.contrastingSolidInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(tokens.successAccent)
                        .cornerRadius(controlRadius)
                }
                .buttonStyle(.plain)

                Button {
                    state.approvePendingPermission(allowFolder: true)
                } label: {
                    Text("ai.permission.allowFolder".localized)
                        .font(tokens.bodyFont(size: 9, weight: .semibold))
                        .foregroundColor(ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                }
                .buttonStyle(.plain)
                .layoutPriority(-1)

                Button {
                    state.denyPendingPermission()
                } label: {
                    Text("ai.permission.deny".localized)
                        .font(tokens.bodyFont(size: 9, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(tokens.warningAccent.opacity(isDark ? 0.18 : 0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(tokens.warningAccent.opacity(0.45), lineWidth: 1.0)
        )
    }

    private func toolPermissionBanner(req: PendingToolPermissionRequest) -> some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let accent = req.isDestructive ? tokens.dangerAccent : tokens.warningAccent
        let alwaysScope: String? = {
            if let desc = req.suggestionsDescription, !desc.isEmpty {
                return AIDestructiveActionPolicy.humanReadableLabel(forApprovalKey: desc)
            }
            if let key = req.sessionApprovalKey, !key.isEmpty {
                return AIDestructiveActionPolicy.humanReadableLabel(forApprovalKey: key)
            }
            return nil
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: req.isDestructive ? "exclamationmark.shield.fill" : "lock.shield.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(accent)
                Text(req.toolName)
                    .font(tokens.displayFont(size: 9.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let source = req.sourceLabel, !source.isEmpty {
                    Text(source)
                        .font(tokens.monoFont(size: 7.5, weight: .semibold))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(roleColor.opacity(0.16))
                        .foregroundColor(roleColor)
                        .cornerRadius(controlRadius)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 2)
                TimelineView(.periodic(from: .now, by: 1.0)) { timeline in
                    let remaining = max(0, Int(ceil(req.expiresAt.timeIntervalSince(timeline.date))))
                    Text("\(remaining)s")
                        .font(tokens.monoFont(size: 7.5, weight: .bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundColor(remaining <= 10 ? tokens.dangerAccent : tokens.hudSecondaryInk)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                }
                Text(req.isDestructive ? "ai.permission.destructiveBadge".localized : "ai.permission.agentBadge".localized)
                    .font(tokens.monoFont(size: 7.5, weight: .bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(accent.opacity(0.18))
                    .foregroundColor(accent)
                    .cornerRadius(controlRadius)
            }

            if let reason = req.context, !reason.isEmpty {
                Text(reason)
                    .font(tokens.bodyFont(size: 8.5, weight: .medium))
                    .foregroundColor(accent)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text(req.commandPreview)
                .font(tokens.monoFont(size: 8.5, weight: .regular))
                .foregroundColor(ink.opacity(0.86))
                .lineLimit(2)

            HStack(spacing: 5) {
                Button {
                    state.resolveToolPermission(.allow)
                } label: {
                    Text("ai.permission.allow".localized)
                        .font(tokens.bodyFont(size: 9, weight: .bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundColor(tokens.successAccent.contrastingSolidInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(tokens.successAccent)
                        .cornerRadius(controlRadius)
                }
                .buttonStyle(.plain)

                if let scope = alwaysScope, !scope.isEmpty {
                    Button {
                        state.resolveToolPermission(.alwaysAllow)
                    } label: {
                        Text(String(format: "ai.permission.alwaysAllow".localized, scope))
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                            .foregroundColor(ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(tokens.controlFill)
                            .cornerRadius(controlRadius)
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(-1)
                }

                Spacer(minLength: 2)

                Button {
                    state.resolveToolPermission(.deny)
                } label: {
                    Text("ai.permission.deny".localized)
                        .font(tokens.bodyFont(size: 9, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(accent.opacity(isDark ? 0.18 : 0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(accent.opacity(0.55), lineWidth: 1.0)
        )
    }

    private var dropTargetOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .fill(roleColor.opacity(0.16))
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.6, dash: [6, 4]))
                .foregroundColor(roleColor)
            VStack(spacing: 5) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(roleColor)
                Text("ai.drop.activeHint".localized)
                    .font(tokens.displayFont(size: 10.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(ink)
            }
        }
    }

    private func copyMessageText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)
        showToast("ai.toast.copied".localized, icon: "doc.on.doc")
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private func insertIntoActiveApp(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        AIAssistantService.shared.replaceSelectionInTargetApp(with: trimmed)
        let targetApp = AmbientPerceptionService.shared.lastExternalAppName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let targetApp, !targetApp.isEmpty {
            showToast(String(format: "ai.toast.insertedIntoApp".localized, targetApp), icon: "arrow.uturn.backward.square")
        } else {
            showToast("ai.toast.inserted".localized, icon: "arrow.uturn.backward.square")
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
    }

    private func saveToQuickNotes(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let notesPlugin = state.resolveNotesPlugin() {
            _ = notesPlugin.state.createNote(content: trimmed)
            showToast("ai.toast.savedToNotes".localized, icon: "note.text")
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        }
    }

    private func showToast(_ message: String, icon: String? = nil) {
        if let onToast = store.onToast {
            onToast(message, icon)
        } else {
            store.onCapacityWarningToast?(message)
        }
    }

    private func saveDraft(
        _ draft: AIActionDraft,
        container: String?,
        messageID: UUID,
        draftIndex: Int = 0,
        totalCount: Int = 1
    ) -> String? {
        let outcome = state.executeActionDraft(
            draft,
            container: container,
            messageID: messageID,
            draftIndex: draftIndex,
            totalCount: totalCount,
            store: store
        )
        if let error = outcome.error {
            return error
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
        if let toast = outcome.toastMessage {
            showToast(toast, icon: outcome.toastIcon)
        }
        return nil
    }

    @ViewBuilder
    private func completedSubagentNoticeBanner(notice: CompletedSubagentNotice) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let accent = notice.isFailed ? tokens.dangerAccent : tokens.successAccent
        HStack(spacing: 5) {
            Image(systemName: notice.isFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(accent)
            Text(String(format: "ai.subagent.completedInOtherSession".localized, notice.title))
                .font(tokens.bodyFont(size: 8.5, weight: .medium))
                .foregroundColor(ink.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button {
                state.switchSession(to: notice.sessionId)
                state.completedSubagentNotice = nil
            } label: {
                Text("ai.subagent.viewResult".localized)
                    .font(tokens.bodyFont(size: 8.5, weight: .bold))
                    .foregroundColor(accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(accent.opacity(0.16)))
            }
            .buttonStyle(.plain)
            Button {
                state.completedSubagentNotice = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .buttonStyle(.plain)
            .help("ai.action.clear".localized)
            .accessibilityLabel("ai.action.clear".localized)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(accent.opacity(isDark ? 0.14 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(accent.opacity(0.35), lineWidth: tokens.geometry.borderWidth)
        )
    }
}

/// Observation-isolated composer dock so typing in `state.currentInputText` or toggling slash,
/// resonance, triage, or voice controls only invalidates this child view and NEVER triggers
/// `AIAssistantThreadView.body` or `timelineArea` re-evaluation.
struct AIAssistantComposerDockView: View {
    let role: AIRolePreset
    @Bindable var state: AIAssistantPluginState
    let store: PurahWorkspaceStore
    let cardHeight: CGFloat
    let isUltraCompact: Bool
    let hasExplicitInitialComposerState: Bool

    @Binding var isComposerExpanded: Bool
    @Binding var composerFocusRequest: Int
    @Binding var composerBlurRequest: Int
    @Binding var suppressTimelineCollapseUntil: TimeInterval
    let onFollowTail: () -> Void

    @State private var isComposerFocused: Bool = false
    @State private var composerBarHeight: CGFloat = 36
    @State private var measuredComposerHeight: CGFloat = 34
    @State private var hoveredSuggestedSkillId: String? = nil
    @State private var hoveredSuggestedRoleId: String? = nil
    @State private var isSubagentStripExpanded: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool {
        tokens.isDark
    }

    private var ink: Color {
        tokens.hudPrimaryInk
    }

    private var roleColor: Color {
        Color(hex: role.colorHex)
    }

    private var rolePolicy: AIRoleCapabilityPolicy {
        AIRoleCapabilityPolicy.resolve(for: role)
    }

    private func expandComposer(focus: Bool = true) {
        suppressTimelineCollapseUntil = ProcessInfo.processInfo.systemUptime + 0.15
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
            isComposerExpanded = true
        }
        if focus {
            composerFocusRequest &+= 1
        }
    }

    private func collapseComposer() {
        guard isComposerExpanded else { return }
        if state.isSlashMenuVisible {
            state.dismissSlashMenu()
        }
        composerBlurRequest &+= 1
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
            isComposerExpanded = false
        }
        isComposerFocused = false
    }

    var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let canSend = !state.currentInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || state.activeSkill != nil
            || !state.stagedAttachments.isEmpty
            || (state.isScreenContextAttached && state.liveScreenContext?.level == .visualL2)

        let composerTransitionAnimation = PurahMotionPolicy.animation(
            isComposerExpanded ? PurahMotionPolicy.surfaceSoft : PurahMotionPolicy.microLight,
            reduceMotion: reduceMotion
        )

        VStack(alignment: .leading, spacing: isUltraCompact ? 3 : 5) {
            if let oldEngine = state.midStreamSwitchedFromProviderName, state.isStreaming {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.warningAccent)
                    Text(String(format: "ai.thread.midStreamSwitchHint".localized, oldEngine))
                        .font(tokens.bodyFont(size: 8.5, weight: .medium))
                        .foregroundColor(ink.opacity(0.84))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
                .padding(.horizontal, 6.5)
                .frame(height: 20)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.warningAccent.opacity(isDark ? 0.14 : 0.10))
                )
            }

            if state.subagentManager.hasActiveJobs {
                subagentActivityStripView(radius: controlRadius)
            }

            if !state.queuedUserPrompts.isEmpty {
                queuedFollowUpPillView(radius: controlRadius)
            }

            VStack(alignment: .leading, spacing: isUltraCompact ? 3 : 5) {
                if isComposerExpanded {
                    expandedComposerContent(controlRadius: controlRadius, canSend: canSend)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    collapsedComposerContent(canSend: canSend)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, isComposerExpanded ? 5 : 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(tokens.controlElevatedFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .stroke(
                        isComposerExpanded && isComposerFocused ? roleColor.opacity(0.50) : tokens.cardBorder,
                        lineWidth: tokens.geometry.borderWidth
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
            .animation(composerTransitionAnimation, value: isComposerExpanded)
        }
        .background {
            if isComposerExpanded && state.isSlashMenuVisible {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { updateComposerBarHeight(proxy.size.height) }
                        .onChange(of: proxy.size.height) { _, h in updateComposerBarHeight(h) }
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if isComposerExpanded,
               state.isSlashMenuVisible,
               state.slashTarget == .composer,
               !state.filteredSlashCommands.isEmpty,
               cardHeight - composerBarHeight >= 52 {
                AISlashSuggestionsPopupView(
                    state: state,
                    palette: palette,
                    maxListHeight: min(150, max(48, cardHeight - composerBarHeight - 16)),
                    onSelect: { item in
                        withAnimation(PurahMotionPolicy.menuCommit) {
                            state.selectSlashCommand(item)
                        }
                    }
                )
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .padding(.bottom, composerBarHeight + 4)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .bottomLeading)),
                    removal: .opacity
                ))
                .zIndex(200)
            }
        }
        .onAppear {
            if state.currentInputText.isEmpty, let staged = state.stagedDropText, !staged.isEmpty {
                state.currentInputText = staged
                state.stagedDropText = nil
            }
            if state.pendingQuickAskFocus {
                state.pendingQuickAskFocus = false
                expandComposer(focus: true)
            } else if !hasExplicitInitialComposerState,
               (!state.currentInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || state.activeSkill != nil
                || !state.stagedAttachments.isEmpty
                || state.voiceInputService.isRecording) {
                isComposerExpanded = true
            }
        }
        .onChange(of: state.currentInputText) { _, newValue in
            state.scheduleResonanceProbe(for: newValue)
        }
        .onChange(of: state.stagedAttachments.count) { oldCount, newCount in
            if newCount > oldCount && !isComposerExpanded {
                expandComposer(focus: true)
            }
        }
        .onChange(of: state.focusRequestCounter) { _, _ in
            expandComposer(focus: true)
        }
        .onChange(of: state.subagentManager.hasActiveJobs) { _, hasActive in
            if !hasActive {
                isSubagentStripExpanded = false
            }
        }
        .onChange(of: isComposerExpanded) { _, expanded in
            if !expanded {
                isComposerFocused = false
            }
        }
    }

    // MARK: - Personal Resonance Echo Pill
    private func updateComposerBarHeight(_ height: CGFloat) {
        let rounded = height.rounded()
        guard abs(composerBarHeight - rounded) > 0.5 else { return }
        DispatchQueue.main.async {
            if abs(composerBarHeight - rounded) > 0.5 {
                composerBarHeight = rounded
            }
        }
    }

    @ViewBuilder
    private func resonanceEchoPill(radius: CGFloat) -> some View {
        let displayMatches: [PersonalResonanceMatch] = state.activeResonanceMatches.isEmpty
            ? Array(state.attachedResonanceMatches.prefix(3))
            : Array(state.activeResonanceMatches.prefix(3))

        if let topMatch = displayMatches.first {
            let allAttached = displayMatches.allSatisfy { match in
                state.attachedResonanceMatches.contains(where: { $0.id == match.id })
            }
            let anyAttached = displayMatches.contains { match in
                state.attachedResonanceMatches.contains(where: { $0.id == match.id })
            }

            let headerTitle: String = state.isResonancePreviewExpanded
                ? String(format: "ai.resonance.headerExpanded".localized, displayMatches.count)
                : topMatch.candidate.title

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.isResonancePreviewExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "link")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(anyAttached ? palette.primaryAccent.adaptiveInk(for: colorScheme) : tokens.hudSecondaryInk)

                            Text(headerTitle)
                                .font(tokens.bodyFont(size: 9, weight: .medium))
                                .foregroundColor(anyAttached ? ink : ink.opacity(0.84))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            if !state.isResonancePreviewExpanded && displayMatches.count > 1 {
                                Text("+\(displayMatches.count - 1)")
                                    .font(tokens.monoFont(size: 8, weight: .semibold))
                                    .foregroundColor(palette.primaryAccent.adaptiveInk(for: colorScheme))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule()
                                            .fill(palette.primaryAccent.opacity(isDark ? 0.16 : 0.11))
                                    )
                                    .fixedSize()
                            }

                            Image(systemName: state.isResonancePreviewExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .help("ai.resonance.previewHelp".localized)
                    .accessibilityLabel("\(headerTitle) — \("ai.resonance.previewHelp".localized)")

                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            if allAttached {
                                state.detachAllResonance()
                            } else {
                                state.attachAllActiveResonance()
                            }
                        }
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        Text(allAttached ? "ai.resonance.linked".localized : "ai.resonance.link".localized)
                            .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                            .foregroundColor(allAttached ? palette.primaryAccent.adaptiveInk(for: colorScheme) : ink.opacity(0.85))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: radius, style: .continuous)
                                    .fill(allAttached ? palette.primaryAccent.opacity(isDark ? 0.20 : 0.14) : tokens.controlElevatedFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: radius, style: .continuous)
                                    .stroke(allAttached ? palette.primaryAccent.opacity(0.36) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                            )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ai.resonance.linkHelp".localized)
                    .accessibilityLabel("ai.resonance.linkHelp".localized)

                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.dismissActiveResonance()
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("ai.resonance.dismissHelp".localized)
                    .accessibilityLabel("ai.resonance.dismissHelp".localized)
                }

                if state.isResonancePreviewExpanded {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(displayMatches) { match in
                            let isAttached = state.attachedResonanceMatches.contains(where: { $0.id == match.id })
                            HStack(spacing: 5) {
                                Image(systemName: match.candidate.source.systemIcon)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(isAttached ? palette.primaryAccent : tokens.hudSecondaryInk)
                                    .frame(width: 12)

                                VStack(alignment: .leading, spacing: 0.5) {
                                    Text(match.candidate.title)
                                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                                        .foregroundColor(ink.opacity(0.92))
                                        .lineLimit(1)
                                        .truncationMode(.tail)

                                    Text(match.candidate.snippet)
                                        .font(tokens.bodyFont(size: 8, weight: .regular))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Button {
                                    withAnimation(PurahMotionPolicy.microLight) {
                                        state.toggleAttachResonance(match)
                                    }
                                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                                } label: {
                                    Image(systemName: isAttached ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(isAttached ? palette.primaryAccent : tokens.hudSecondaryInk)
                                }
                                .buttonStyle(.plain)
                                .fixedSize()
                                .help("ai.resonance.itemToggleHelp".localized)
                                .accessibilityLabel("ai.resonance.itemToggleHelp".localized)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: radius, style: .continuous)
                                    .fill(isAttached ? palette.primaryAccent.opacity(isDark ? 0.12 : 0.08) : tokens.controlElevatedFill.opacity(0.7))
                            )
                        }
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(tokens.controlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(anyAttached ? palette.primaryAccent.opacity(0.32) : tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
            )
        }
    }

    private func collapsedComposerContent(canSend: Bool) -> some View {
        let trimmedInput = state.currentInputText.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(alignment: .center, spacing: 6) {
            Button {
                expandComposer(focus: true)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(roleColor.opacity(0.85))
                        .frame(width: 14)

                    if !trimmedInput.isEmpty {
                        Text(trimmedInput.replacingOccurrences(of: "\n", with: " "))
                            .font(tokens.bodyFont(size: 10.5, weight: .regular))
                            .foregroundColor(ink.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if let skill = state.activeSkill {
                        Text("/\(skill.trigger)")
                            .font(tokens.monoFont(size: 10, weight: .semibold))
                            .foregroundColor(roleColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        Text("ai.thread.composerPlaceholder".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .regular))
                            .foregroundColor(ink.opacity(0.45))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if !state.stagedAttachments.isEmpty {
                        HStack(spacing: 2.5) {
                            Image(systemName: "paperclip")
                                .font(.system(size: 9, weight: .semibold))
                            Text("\(state.stagedAttachments.count)")
                                .font(tokens.monoFont(size: 8.5, weight: .semibold))
                        }
                        .foregroundColor(tokens.primaryAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(tokens.primaryAccent.opacity(isDark ? 0.16 : 0.12))
                        )
                        .fixedSize()
                    }

                    Spacer(minLength: 4)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("ai.thread.composerPlaceholder".localized)

            voiceMicButton(size: 24, iconSize: 10.5, autoExpandOnStart: true)

            if state.isStreaming {
                Button {
                    state.stopStreaming()
                } label: {
                    ZStack {
                        Circle()
                            .fill(tokens.controlFill)
                        Circle()
                            .stroke(roleColor.opacity(0.65), lineWidth: 1.25)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(tokens.hudPrimaryInk.opacity(0.90))
                            .frame(width: 7.5, height: 7.5)
                    }
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
                }
                .buttonStyle(TactileButtonStyle())
                .help("help.stopGeneration".localized)
                .accessibilityLabel("help.stopGeneration".localized)
            } else if canSend {
                Button {
                    submitComposerTurn()
                } label: {
                    ZStack {
                        Circle()
                            .fill(roleColor)
                            .shadow(
                                color: roleColor.opacity(isDark ? 0.30 : 0.22),
                                radius: 2,
                                x: 0,
                                y: 1
                            )
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(roleColor.contrastingSolidInk)
                    }
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
                }
                .buttonStyle(TactileButtonStyle())
                .help("ai.thread.sendHelp".localized)
                .accessibilityLabel("ai.thread.sendHelp".localized)
            } else {
                ZStack {
                    Circle()
                        .fill(tokens.controlFill)
                    Circle()
                        .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(ink.opacity(0.32))
                }
                .frame(width: 24, height: 24)
                .contentShape(Circle())
                .onTapGesture {
                    expandComposer(focus: true)
                }
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func expandedComposerContent(controlRadius: CGFloat, canSend: Bool) -> some View {
        let hasActiveNonDefaultRole = role.id != AIQuickActionType.ask.id
        let suggestedRoles = contextualSuggestedRoles
        let showsAmbientContextBar = rolePolicy.attachesLightScreenContext && !isUltraCompact
        let maxEditorHeight: CGFloat = isUltraCompact
            ? 28
            : min(68, max(34, floor(cardHeight * 0.26)))
        let effectiveEditorHeight: CGFloat = isUltraCompact
            ? 28
            : min(max(measuredComposerHeight, 34), maxEditorHeight)

        if showsAmbientContextBar {
            ambientContextBar
        }

        if !state.activeResonanceMatches.isEmpty || !state.attachedResonanceMatches.isEmpty {
            resonanceEchoPill(radius: controlRadius)
        }

        if !suggestedRoles.isEmpty && cardHeight >= 210 {
            contextualRoleSuggestionRow(roles: suggestedRoles, radius: controlRadius)
        }

        if !state.stagedAttachments.isEmpty
            && state.hasOnlyAutoAttachmentPlaceholdersInInput
            && !state.triageSuggestions.isEmpty {
            zeroPromptTriageStrip(suggestions: state.triageSuggestions, radius: controlRadius)
        }

        if state.voiceInputService.state != .idle {
            voiceRecordingBanner(controlRadius: controlRadius)
        }

        if hasActiveNonDefaultRole || state.activeSkill != nil || !state.stagedAttachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if hasActiveNonDefaultRole {
                        activeRoleCapsule(role: role)
                    }

                    if let skill = state.activeSkill {
                        activeSkillCapsule(skill: skill)
                    }

                    ForEach(state.stagedAttachments) { attachment in
                        stagedAttachmentChip(attachment, radius: controlRadius)
                    }
                }
            }
            .frame(height: 22)
        }

        HStack(alignment: .center, spacing: 6) {
            ZStack(alignment: .topLeading) {
                PurahAIComposerEditor(
                    text: $state.currentInputText,
                    fontSize: 11,
                    focusRequest: composerFocusRequest,
                    blurRequest: composerBlurRequest,
                    isSlashMenuVisible: state.isSlashMenuVisible,
                    onSlashKeyNavigate: { delta in
                        state.moveSlashSelection(delta: delta)
                        return true
                    },
                    onSlashKeyCommit: {
                        let items = state.filteredSlashCommands
                        guard state.isSlashMenuVisible, !items.isEmpty else { return false }
                        let idx = min(max(0, state.selectedSlashIndex), items.count - 1)
                        withAnimation(PurahMotionPolicy.menuCommit) {
                            state.selectSlashCommand(items[idx])
                        }
                        return true
                    },
                    onSlashDismiss: {
                        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                            state.dismissSlashMenu()
                        }
                    },
                    onTextAndCursorChange: { newText, cursor in
                        state.checkSlashTrigger(in: newText, cursorLocation: cursor, editing: .composer)
                    },
                    onEscape: {
                        if state.isStreaming {
                            state.stopStreaming()
                        } else if state.isSlashMenuVisible {
                            withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                                state.dismissSlashMenu()
                            }
                        } else {
                            collapseComposer()
                        }
                    },
                    onFocusChange: { focused in
                        isComposerFocused = focused
                    },
                    onPasteAttachments: {
                        let handled = state.ingestPasteboardAttachments()
                        if handled {
                            expandComposer(focus: true)
                        }
                        return handled
                    },
                    onMeasuredHeightChange: { newHeight in
                        measuredComposerHeight = newHeight
                    },
                    onSubmit: submitComposerTurn
                )
                .frame(height: effectiveEditorHeight)
                .padding(.horizontal, 4)
                .padding(.vertical, 3)

                if state.currentInputText.isEmpty && state.activeSkill == nil {
                    Text("ai.thread.composerPlaceholder".localized)
                        .font(tokens.bodyFont(size: 10.5, weight: .regular))
                        .foregroundColor(ink.opacity(0.38))
                        .padding(.horizontal, 7)
                        .padding(.top, 5)
                        .allowsHitTesting(false)
                }
            }
            .purahRecessedWell(
                cornerRadius: controlRadius,
                isFocused: isComposerFocused,
                accentColor: roleColor
            )

            let micSize: CGFloat = isUltraCompact ? 24 : 26
            voiceMicButton(size: micSize, iconSize: 10.5, autoExpandOnStart: false)

            if state.isStreaming {
                let stopButtonSize: CGFloat = (canSend || isUltraCompact) ? 26 : 28
                Button {
                    state.stopStreaming()
                } label: {
                    ZStack {
                        Circle()
                            .fill(tokens.controlFill)
                        Circle()
                            .stroke(roleColor.opacity(0.65), lineWidth: 1.25)
                        RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                            .fill(tokens.hudPrimaryInk.opacity(0.90))
                            .frame(width: 8.5, height: 8.5)
                    }
                    .frame(width: stopButtonSize, height: stopButtonSize)
                    .contentShape(Circle())
                }
                .buttonStyle(TactileButtonStyle())
                .help("help.stopGeneration".localized)
                .accessibilityLabel("help.stopGeneration".localized)
            }

            if !state.isStreaming || canSend {
                let sendButtonSize: CGFloat = isUltraCompact ? 26 : 28
                Button {
                    submitComposerTurn()
                } label: {
                    ZStack {
                        if canSend {
                            Circle()
                                .fill(roleColor)
                                .shadow(
                                    color: roleColor.opacity(isDark ? 0.30 : 0.22),
                                    radius: 2.5,
                                    x: 0,
                                    y: 1
                                )
                        } else {
                            Circle()
                                .fill(tokens.controlFill)
                            Circle()
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        }

                        Image(systemName: "arrow.up")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(
                                canSend
                                    ? roleColor.contrastingSolidInk
                                    : tokens.hudSecondaryInk.opacity(0.45)
                            )
                    }
                    .frame(width: sendButtonSize, height: sendButtonSize)
                    .contentShape(Circle())
                }
                .buttonStyle(TactileButtonStyle())
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: [.command])
                .help("ai.thread.sendHelp".localized)
                .accessibilityLabel("ai.thread.sendHelp".localized)
            }

            if !showsAmbientContextBar {
                composerCollapseButton(size: 20, iconSize: 9)
            }
        }
    }

    private func composerCollapseButton(size: CGFloat = 20, iconSize: CGFloat = 9) -> some View {
        Button {
            collapseComposer()
        } label: {
            ZStack {
                Circle()
                    .fill(tokens.controlFill)
                Circle()
                    .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                Image(systemName: "chevron.down")
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(TactileButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
        .help("ai.composer.collapseHelp".localized)
        .accessibilityLabel("ai.composer.collapseHelp".localized)
    }

    @ViewBuilder
    private func subagentActivityStripView(radius: CGFloat) -> some View {
        let activeJobs = state.subagentManager.activeJobs
        if let firstJob = activeJobs.first {
            let countText = activeJobs.count == 1
                ? "ai.subagent.runningSingle".localized
                : String(format: "ai.subagent.runningPlural".localized, activeJobs.count)
            let firstStatus: String = {
                if firstJob.status == .queued {
                    return "ai.subagent.queuedBadge".localized
                }
                return firstJob.liveStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
            }()
            let summaryDetail = firstStatus.isEmpty
                ? firstJob.title
                : "\(firstJob.title) · \(firstStatus)"

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Button {
                        guard !isUltraCompact else { return }
                        withAnimation(PurahMotionPolicy.microLight) {
                            isSubagentStripExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4.5) {
                            StreamingCursorPulseView(accentColor: roleColor)

                            Text(countText)
                                .font(tokens.displayFont(size: 8.5, weight: .bold))
                                .tracking(tokens.titleTracking)
                                .foregroundColor(roleColor)
                                .fixedSize()

                            Text("·")
                                .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)

                            Text(summaryDetail)
                                .font(tokens.bodyFont(size: 8.5, weight: .medium))
                                .foregroundColor(ink.opacity(0.84))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 2)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("ai.subagent.expandHelp".localized)
                    .accessibilityLabel(countText)

                    if activeJobs.count == 1 {
                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                _ = state.subagentManager.cancel(jobId: firstJob.id)
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .buttonStyle(.plain)
                        .help("ai.subagent.cancelHelp".localized)
                        .accessibilityLabel("ai.subagent.cancelHelp".localized)
                    }

                    if !isUltraCompact {
                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                isSubagentStripExpanded.toggle()
                            }
                        } label: {
                            Image(systemName: isSubagentStripExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .frame(width: 14, height: 14)
                        }
                        .buttonStyle(.plain)
                        .help("ai.subagent.expandHelp".localized)
                        .accessibilityLabel("ai.subagent.expandHelp".localized)
                    }
                }
                .padding(.horizontal, 6.5)
                .frame(height: 20)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(roleColor.opacity(isDark ? 0.14 : 0.10))
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .stroke(roleColor.opacity(0.35), lineWidth: tokens.geometry.borderWidth)
                    }
                )

                if isSubagentStripExpanded && !isUltraCompact {
                    PurahScrollableBody(indicators: .automatic) {
                        VStack(alignment: .leading, spacing: 3.5) {
                            ForEach(activeJobs) { job in
                                let liveLine: String = {
                                    if job.status == .queued {
                                        return ""
                                    }
                                    let status = job.liveStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !status.isEmpty { return status }
                                    return job.outputPreview.trimmingCharacters(in: .whitespacesAndNewlines)
                                }()

                                HStack(spacing: 5) {
                                    if job.status == .running {
                                        StreamingCursorPulseView(accentColor: roleColor)
                                    } else {
                                        Image(systemName: "clock")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundColor(tokens.hudSecondaryInk)
                                            .frame(width: 6, height: 11)
                                    }

                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(job.title)
                                                .font(tokens.bodyFont(size: 9, weight: .semibold))
                                                .foregroundColor(ink.opacity(0.92))
                                                .lineLimit(1)
                                                .truncationMode(.tail)

                                            if job.status == .queued {
                                                Text("ai.subagent.queuedBadge".localized)
                                                    .font(tokens.monoFont(size: 7.5, weight: .semibold))
                                                    .foregroundColor(tokens.hudSecondaryInk)
                                                    .padding(.horizontal, 4.5)
                                                    .padding(.vertical, 1)
                                                    .background(
                                                        Capsule()
                                                            .fill(tokens.controlFill)
                                                    )
                                                    .fixedSize()
                                            }
                                        }

                                        if !liveLine.isEmpty {
                                            Text(liveLine)
                                                .font(tokens.monoFont(size: 8, weight: .regular))
                                                .foregroundColor(tokens.hudSecondaryInk)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                        }
                                    }

                                    Spacer(minLength: 4)

                                    Button {
                                        withAnimation(PurahMotionPolicy.microLight) {
                                            _ = state.subagentManager.cancel(jobId: job.id)
                                        }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(tokens.hudSecondaryInk)
                                    }
                                    .buttonStyle(.plain)
                                    .help("ai.subagent.cancelHelp".localized)
                                    .accessibilityLabel("ai.subagent.cancelHelp".localized)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(tokens.controlFill)
                                )
                            }
                        }
                        .padding(4)
                    }
                    .frame(maxHeight: 96)
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(tokens.recessedWellFill)
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func queuedFollowUpPillView(radius: CGFloat) -> some View {
        let queued = state.queuedUserPrompts
        if let first = queued.first {
            let firstPreview: String = {
                let trimmed = first.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed.replacingOccurrences(of: "\n", with: " ")
                }
                if let skill = first.activeSkill {
                    return "/\(skill.trigger)"
                }
                if let attachment = first.attachments.first {
                    return (attachment.name as NSString).lastPathComponent
                }
                return ""
            }()
            let labelText = queued.count == 1
                ? String(format: "ai.thread.queuedSingle".localized, firstPreview)
                : String(format: "ai.thread.queuedPlural".localized, queued.count, firstPreview)

            HStack(spacing: 5) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(roleColor)

                Text(labelText)
                    .font(tokens.bodyFont(size: 8.5, weight: .medium))
                    .foregroundColor(ink.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.removeQueuedPrompt(id: first.id)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(ink.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("ai.thread.clearQueuedHelp".localized)
                .accessibilityLabel("ai.thread.clearQueuedHelp".localized)
            }
            .padding(.horizontal, 6.5)
            .frame(height: 20)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(tokens.controlFill)
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                }
            )
        }
    }

    @ViewBuilder
    private var ambientContextBar: some View {
        let context = state.liveScreenContext
        let isAttached = state.isScreenContextAttached
        let hasWindow = context != nil
        let isVisualAttached = context?.level == .visualL2 && context?.capturedImagePath != nil
        let capabilities = state.currentProviderCapabilities
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let rawWindowLabel = context?.compactDisplayLabel.isEmpty == false
            ? (context?.compactDisplayLabel ?? "")
            : "ai.perception.noActiveWindow".localized
        let windowLabel = rawWindowLabel.count > 22
            ? String(rawWindowLabel.prefix(22)) + "…"
            : rawWindowLabel
        let suggestedSkills = recommendedContextSkills
        let showsWorkspacePills = rolePolicy.attachesWorkspaceContext

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 5) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .center, spacing: 4) {
                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                state.isScreenContextAttached.toggle()
                            }
                            if state.isScreenContextAttached && state.liveScreenContext == nil {
                                state.refreshLightScreenContext(for: role)
                            }
                        } label: {
                            HStack(alignment: .center, spacing: 3.5) {
                                Image(systemName: isAttached ? (hasWindow ? "macwindow" : "macwindow.badge.plus") : "eye.slash")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(isAttached && hasWindow ? tokens.primaryAccent : ink.opacity(0.45))

                                Text(windowLabel)
                                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                                    .foregroundColor(isAttached && hasWindow ? ink.opacity(0.88) : ink.opacity(0.48))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .frame(height: 20)
                            .background(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .fill(isAttached && hasWindow ? tokens.primaryAccent.opacity(isDark ? 0.16 : 0.12) : tokens.controlFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(
                                        isAttached && hasWindow ? tokens.primaryAccent.opacity(0.35) : tokens.cardBorder,
                                        lineWidth: tokens.geometry.borderWidth
                                    )
                            )
                            .opacity(isAttached ? 1.0 : 0.60)
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .help(ambientContextTooltip(context: context, isAttached: isAttached))
                        .accessibilityLabel(ambientContextTooltip(context: context, isAttached: isAttached))

                        breadcrumbTrailPill(controlRadius: controlRadius)

                        incognitoTogglePill(controlRadius: controlRadius)

                        ForEach(suggestedSkills) { skill in
                            let isHovered = hoveredSuggestedSkillId == skill.id
                            let helpText = String(format: "ai.skills.suggested.help".localized, skill.trigger)
                            Button {
                                withAnimation(PurahMotionPolicy.menuCommit) {
                                    state.activeSkill = skill
                                }
                                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                            } label: {
                                HStack(alignment: .center, spacing: 2.5) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 7.5, weight: .bold))
                                        .foregroundColor(tokens.successAccent)
                                    Text("/\(skill.trigger)")
                                        .font(tokens.monoFont(size: 8, weight: .semibold))
                                        .foregroundColor(ink)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 5.5)
                                .frame(height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .fill(isHovered ? tokens.successAccent.opacity(isDark ? 0.22 : 0.16) : tokens.controlFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                        .stroke(
                                            isHovered ? tokens.successAccent.opacity(0.55) : tokens.cardBorder,
                                            lineWidth: tokens.geometry.borderWidth
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                            .onHover { hovering in
                                withAnimation(PurahMotionPolicy.hoverSoft) {
                                    hoveredSuggestedSkillId = hovering ? skill.id : nil
                                }
                            }
                            .help(helpText)
                            .accessibilityLabel(helpText)
                        }

                        if !suggestedSkills.isEmpty && showsWorkspacePills {
                            Rectangle()
                                .fill(tokens.cardBorder)
                                .frame(width: 1, height: 10)
                                .padding(.horizontal, 1)
                        }

                        if showsWorkspacePills {
                            liveWorkspaceContextPills(controlRadius: controlRadius)
                        }
                    }
                    .padding(.trailing, 10)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .focusable(false)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(
                            colors: [.black, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 14)
                    }
                )

                if isVisualAttached, let imagePath = context?.capturedImagePath {
                    HStack(spacing: 4) {
                        if let nsImage = AIThreadThumbnailCache.image(forPath: imagePath) {
                            Image(nsImage: nsImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 18, height: 13)
                                .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                        }

                        let isVision = capabilities.visualTransport == .inlineImage
                        Text((isVision ? "ai.perception.badge.vision" : "ai.perception.badge.ocr").localized)
                            .font(tokens.monoFont(size: 8, weight: .bold))
                            .foregroundColor(isVision ? tokens.successAccent : tokens.primaryAccent)
                            .lineLimit(1)

                        Button {
                            withAnimation(PurahMotionPolicy.microLight) {
                                state.clearVisualCapture()
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundColor(ink.opacity(0.65))
                                .frame(width: 14, height: 14)
                                .background(Circle().fill(ink.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                        .help("ai.perception.detachVisual".localized)
                        .accessibilityLabel("ai.perception.detachVisual".localized)
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.successAccent.opacity(isDark ? 0.16 : 0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(tokens.successAccent.opacity(0.38), lineWidth: tokens.geometry.borderWidth)
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                } else if rolePolicy.allowsVisualCapture {
                    Button {
                        Task {
                            await state.captureCurrentWindowVisual()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            if state.isCapturingWindowVisual {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.60)
                                    .frame(width: 10, height: 10)
                            } else {
                                Image(systemName: "camera.viewfinder")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(roleColor.adaptiveInk(for: colorScheme))
                            }
                            Text((state.isCapturingWindowVisual ? "ai.perception.capturing" : "ai.perception.captureWindow").localized)
                                .font(tokens.displayFont(size: 8.5, weight: .semibold))
                                .tracking(tokens.titleTracking)
                                .lineLimit(1)
                        }
                        .foregroundColor(roleColor.adaptiveInk(for: colorScheme))
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(roleColor.opacity(isDark ? 0.16 : 0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(roleColor.opacity(0.35), lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .disabled(state.isCapturingWindowVisual)
                    .help("ai.perception.captureWindowHelp".localized)
                    .accessibilityLabel("ai.perception.captureWindow".localized)
                }

                composerCollapseButton(size: 20, iconSize: 9)
            }
            .frame(height: 20)

            if state.selectedProvider == .appleIntelligence && !state.stagedAttachments.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 8))
                        .foregroundColor(tokens.warningAccent)
                    Text("ai.welcome.appleLeanAttachmentHint".localized)
                        .font(tokens.bodyFont(size: 8, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }
                .padding(.horizontal, 5)
            }

            if let errorMessage = state.screenCaptureErrorMessage, !errorMessage.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8.5))
                        .foregroundColor(tokens.warningAccent)
                    Text(errorMessage)
                        .font(tokens.bodyFont(size: 8.5, weight: .medium))
                        .foregroundColor(ink.opacity(0.82))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.screenCaptureErrorMessage = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundColor(ink.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                    .help("ai.perception.dismissError".localized)
                    .accessibilityLabel("ai.perception.dismissError".localized)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.warningAccent.opacity(isDark ? 0.16 : 0.12))
                )
            }
        }
    }

    private var recommendedContextSkills: [AILocalSkill] {
        guard rolePolicy.allowsToolsAndActionDrafts,
              state.activeSkill == nil,
              state.skillConfig.enableLocalSkills else {
            return []
        }
        let effectiveScreen = state.isScreenContextAttached ? state.liveScreenContext : nil
        return state.memoizedRecommendedSkills(
            for: state.currentInputText,
            screenContext: effectiveScreen,
            activeSkill: state.activeSkill,
            limit: 2
        )
    }

    private func ambientContextTooltip(context: AmbientScreenContext?, isAttached: Bool) -> String {
        let toggleHint = (isAttached ? "ai.perception.attachHelp" : "ai.perception.mutedHelp").localized
        guard let context else { return toggleHint }
        var details = [context.compactDisplayLabel]
        if let url = context.browserURL, !url.isEmpty {
            details.append(url)
        }
        return "\(details.joined(separator: " · "))\n\(toggleHint)"
    }

    private var contextualSuggestedRoles: [AIRolePreset] {
        guard state.activeSkill == nil,
              role.id == AIQuickActionType.ask.id,
              !state.isSlashMenuVisible,
              state.stagedAttachments.isEmpty || !state.hasOnlyAutoAttachmentPlaceholdersInInput else {
            return []
        }
        return state.memoizedSuggestedRoles(
            for: state.currentInputText,
            limit: 3
        )
    }

    private func contextualRoleSuggestionRow(roles: [AIRolePreset], radius: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(roles) { suggested in
                    let isHovered = hoveredSuggestedRoleId == suggested.id
                    let pillColor = Color(hex: suggested.colorHex)
                    let helpText = String(format: "ai.thread.suggestedRolesHelp".localized, suggested.title)

                    Button {
                        onFollowTail()
                        withAnimation(PurahMotionPolicy.tabSwitch) {
                            state.applySuggestedRole(suggested)
                        }
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: suggested.systemIcon)
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(pillColor)
                            Text(suggested.title)
                                .font(tokens.displayFont(size: 9, weight: .semibold))
                                .tracking(tokens.titleTracking)
                                .foregroundColor(isHovered ? pillColor : ink.opacity(0.88))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(isHovered ? pillColor.opacity(isDark ? 0.22 : 0.15) : tokens.controlFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .stroke(
                                    isHovered ? pillColor.opacity(0.55) : tokens.cardBorder,
                                    lineWidth: tokens.geometry.borderWidth
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(PurahMotionPolicy.hoverSoft) {
                            hoveredSuggestedRoleId = hovering ? suggested.id : (hoveredSuggestedRoleId == suggested.id ? nil : hoveredSuggestedRoleId)
                        }
                    }
                    .help(helpText)
                    .accessibilityLabel(helpText)
                }
            }
        }
        .frame(height: 20)
        .transition(.opacity)
    }

    private func activeRoleCapsule(role: AIRolePreset) -> some View {
        let pillColor = Color(hex: role.colorHex)
        return HStack(spacing: 4) {
            Image(systemName: role.systemIcon)
                .font(.system(size: 8, weight: .bold))
                .foregroundColor(pillColor)
            Text(role.title)
                .font(tokens.displayFont(size: 8.5, weight: .semibold))
                .tracking(tokens.titleTracking)
                .foregroundColor(ink)
            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.selectedRoleId = AIQuickActionType.ask.id
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundColor(ink.opacity(0.60))
                    .padding(2)
                    .background(Circle().fill(ink.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("ai.action.clear".localized)
            .accessibilityLabel("ai.action.clear".localized)
        }
        .padding(.horizontal, 6.5)
        .frame(height: 20)
        .background(Capsule().fill(pillColor.opacity(0.16)))
        .overlay(Capsule().stroke(pillColor.opacity(0.42), lineWidth: 0.8))
    }

    private func activeSkillCapsule(skill: AILocalSkill) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundColor(tokens.successAccent)
            Text("/\(skill.trigger)")
                .font(tokens.monoFont(size: 8.5, weight: .semibold))
                .foregroundColor(ink)
            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.activeSkill = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundColor(ink.opacity(0.60))
                    .padding(2)
                    .background(Circle().fill(ink.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("help.removeActiveSkill".localized)
            .accessibilityLabel("help.removeActiveSkill".localized)
        }
        .padding(.horizontal, 6.5)
        .frame(height: 20)
        .background(Capsule().fill(tokens.successAccent.opacity(0.16)))
        .overlay(Capsule().stroke(tokens.successAccent.opacity(0.42), lineWidth: 0.8))
    }

    private func stagedAttachmentChip(_ attachment: AIAttachmentItem, radius: CGFloat) -> some View {
        HStack(spacing: 4) {
            Image(systemName: attachment.kind == .image ? "photo" : "doc.text")
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(tokens.primaryAccent)
            Text((attachment.name as NSString).lastPathComponent)
                .font(tokens.monoFont(size: 8.5, weight: .medium))
                .foregroundColor(ink.opacity(0.88))
                .lineLimit(1)
                .frame(maxWidth: 110)
            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    state.removeAttachment(id: attachment.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundColor(ink.opacity(0.55))
            }
            .buttonStyle(.plain)
            .help("ai.action.clear".localized)
            .accessibilityLabel("ai.action.clear".localized)
        }
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    @ViewBuilder
    private func zeroPromptTriageStrip(suggestions: [AIDropTriageSuggestion], radius: CGFloat) -> some View {
        let adaptedRoleInk = roleColor.adaptiveInk(for: colorScheme)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(adaptedRoleInk)
                    .accessibilityHidden(true)

                ForEach(suggestions) { suggestion in
                    Button {
                        suppressTimelineCollapseUntil = ProcessInfo.processInfo.systemUptime + 0.15
                        let isSend: Bool
                        if case .sendPrompt = suggestion.effect {
                            isSend = true
                            onFollowTail()
                        } else {
                            isSend = false
                        }
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.executeTriageSuggestion(suggestion, store: store)
                        }
                        if isSend && state.pendingPermissionRequest == nil {
                            measuredComposerHeight = 32
                            collapseComposer()
                        }
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: suggestion.icon)
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(adaptedRoleInk)
                            Text(suggestion.label)
                                .font(tokens.bodyFont(size: 9, weight: .semibold))
                                .foregroundColor(ink.opacity(0.92))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(roleColor.opacity(isDark ? 0.15 : 0.10))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .stroke(roleColor.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(suggestion.label)
                    .accessibilityLabel(suggestion.label)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .focusable(false)
        .frame(height: 22)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    // MARK: - Voice Input Controls & Live Recording Bar
    @ViewBuilder
    private func voiceMicButton(size: CGFloat, iconSize: CGFloat, autoExpandOnStart: Bool) -> some View {
        let isRecording = state.voiceInputService.isRecording
        let isTranscribing = state.voiceInputService.isTranscribing

        Button {
            if isRecording {
                let autoSend = NSEvent.modifierFlags.contains(.shift)
                Task { @MainActor in
                    _ = await state.finishVoiceDictation(autoSend: autoSend)
                }
            } else if !isTranscribing {
                if autoExpandOnStart {
                    expandComposer(focus: false)
                }
                Task { @MainActor in
                    await state.startVoiceDictation()
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isRecording ? tokens.dangerAccent.opacity(isDark ? 0.22 : 0.14) : tokens.controlFill)
                Circle()
                    .stroke(
                        isRecording ? tokens.dangerAccent.opacity(0.75) : tokens.cardBorder,
                        lineWidth: isRecording ? 1.2 : tokens.geometry.borderWidth
                    )
                if isTranscribing {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.55)
                } else {
                    Image(systemName: isRecording ? "waveform" : "mic.fill")
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundColor(isRecording ? tokens.dangerAccent : tokens.hudSecondaryInk)
                        .symbolEffect(.pulse, isActive: isRecording && !reduceMotion)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(TactileButtonStyle())
        .fixedSize()
        .disabled(isTranscribing)
        .help(isRecording ? "ai.voice.stopAndKeepHelp".localized : "ai.voice.micHelp".localized)
        .accessibilityLabel(isRecording ? "ai.voice.stopAndKeepHelp".localized : "ai.voice.micHelp".localized)
    }

    @ViewBuilder
    private func voiceRecordingBanner(controlRadius: CGFloat) -> some View {
        switch state.voiceInputService.state {
        case .idle:
            EmptyView()

        case .recording(let startedAt, _, let audioLevel):
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(0..<4, id: \.self) { idx in
                        let weights: [CGFloat] = [0.45, 0.95, 0.72, 0.55]
                        let levelBoost = CGFloat(max(audioLevel, 0.22))
                        let h = max(4, min(12, 12 * weights[idx] * levelBoost))
                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(tokens.dangerAccent)
                            .frame(width: 2.2, height: h)
                    }
                }
                .frame(height: 12)
                .animation(reduceMotion ? nil : PurahMotionPolicy.microLight, value: audioLevel)

                Text("ai.voice.recordingLabel".localized)
                    .font(tokens.displayFont(size: 9, weight: .bold))
                    .foregroundColor(tokens.dangerAccent)
                    .lineLimit(1)

                TimelineView(.periodic(from: .now, by: 1.0)) { timeline in
                    let elapsed = max(0, Int(timeline.date.timeIntervalSince(startedAt)))
                    let minutes = elapsed / 60
                    let seconds = elapsed % 60
                    Text(String(format: "%d:%02d", minutes, seconds))
                        .font(tokens.monoFont(size: 8.5, weight: .bold))
                        .foregroundColor(ink.opacity(0.85))
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 4)

                Button {
                    let autoSend = NSEvent.modifierFlags.contains(.shift)
                    Task { @MainActor in
                        _ = await state.finishVoiceDictation(autoSend: autoSend)
                    }
                } label: {
                    Text("ai.voice.stopAndKeep".localized)
                        .font(tokens.bodyFont(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.dangerAccent.contrastingSolidInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.dangerAccent)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help("ai.voice.stopAndKeepHelp".localized)
                .accessibilityLabel("ai.voice.stopAndKeepHelp".localized)

                Button {
                    Task { @MainActor in
                        await state.cancelVoiceDictation()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(tokens.controlFill))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("ai.voice.cancelHelp".localized)
                .accessibilityLabel("ai.voice.cancelHelp".localized)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.dangerAccent.opacity(isDark ? 0.16 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(tokens.dangerAccent.opacity(0.38), lineWidth: tokens.geometry.borderWidth)
            )

        case .transcribing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.60)
                    .frame(width: 10, height: 10)
                Text("ai.voice.transcribing".localized)
                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.controlFill)
            )

        case .failed(let message):
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 8.5))
                    .foregroundColor(tokens.warningAccent)
                Text(message)
                    .font(tokens.bodyFont(size: 8.5, weight: .medium))
                    .foregroundColor(ink.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Button {
                    withAnimation(PurahMotionPolicy.microLight) {
                        state.voiceInputService.dismissError()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundColor(ink.opacity(0.55))
                }
                .buttonStyle(.plain)
                .help("ai.voice.dismissErrorHelp".localized)
                .accessibilityLabel("ai.voice.dismissErrorHelp".localized)
            }
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.warningAccent.opacity(isDark ? 0.16 : 0.12))
            )
        }
    }

    private func submitComposerTurn() {
        if state.voiceInputService.isRecording {
            onFollowTail()
            Task { @MainActor in
                _ = await state.finishVoiceDictation(autoSend: true)
            }
            measuredComposerHeight = 32
            collapseComposer()
            return
        }
        let text = state.currentInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasVisual = state.isScreenContextAttached && state.liveScreenContext?.level == .visualL2
        guard !text.isEmpty || state.activeSkill != nil || !state.stagedAttachments.isEmpty || hasVisual else {
            return
        }
        let chosenRole = role
        let chosenPolicy = rolePolicy
        onFollowTail()
        if state.selectedRoleId != AIQuickActionType.ask.id,
           state.rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
            state.selectedRoleId = AIQuickActionType.ask.id
        }
        state.sendPrompt(text, role: chosenRole, includeHistory: chosenPolicy.tier == .assistant)
        // Only clear and collapse the composer when the send wasn't intercepted by a permission banner.
        if state.pendingPermissionRequest == nil {
            state.currentInputText = ""
            state.stagedDropText = nil
            measuredComposerHeight = 32
            collapseComposer()
        }
    }

    @ViewBuilder
    private func breadcrumbTrailPill(controlRadius: CGFloat) -> some View {
        let trailCount = state.perceptionService.breadcrumbStore.recentEntries().count
        let isOn = state.includeBreadcrumbTrailInPrompt
        let title = trailCount > 0
            ? "\("ai.perception.trail.pill".localized) \(trailCount)"
            : "ai.perception.trail.pill".localized
        let helpText = isOn
            ? String(format: "ai.perception.trail.attachedHelp".localized, trailCount)
            : "ai.perception.trail.attachHelp".localized

        Button {
            withAnimation(PurahMotionPolicy.microLight) {
                state.includeBreadcrumbTrailInPrompt.toggle()
            }
        } label: {
            HStack(alignment: .center, spacing: 2.5) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 7.5, weight: .semibold))
                Text(title)
                    .font(tokens.bodyFont(size: 8, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundColor(isOn ? roleColor : tokens.hudSecondaryInk.opacity(0.80))
            .padding(.horizontal, 5.5)
            .frame(height: 20)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(isOn ? roleColor.opacity(isDark ? 0.16 : 0.12) : tokens.controlFill.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(isOn ? roleColor.opacity(0.42) : tokens.cardBorder.opacity(0.7), lineWidth: tokens.geometry.borderWidth)
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    @ViewBuilder
    private func incognitoTogglePill(controlRadius: CGFloat) -> some View {
        let isOn = state.isCurrentSessionIncognito
        let accent = palette.secondaryAccent
        let helpText = (isOn ? "ai.incognito.disableHelp" : "ai.incognito.enableHelp").localized

        Button {
            withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                state.toggleCurrentSessionIncognito()
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        } label: {
            HStack(alignment: .center, spacing: 2.5) {
                Image(systemName: isOn ? "eye.slash.fill" : "eye.slash")
                    .font(.system(size: 7.5, weight: .semibold))
                Text("ai.incognito.pill".localized)
                    .font(tokens.bodyFont(size: 8, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundColor(isOn ? accent.adaptiveInk(for: colorScheme) : tokens.hudSecondaryInk.opacity(0.80))
            .padding(.horizontal, 5.5)
            .frame(height: 20)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(isOn ? accent.opacity(isDark ? 0.20 : 0.14) : tokens.controlFill.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .stroke(isOn ? accent.opacity(0.45) : tokens.cardBorder.opacity(0.7), lineWidth: tokens.geometry.borderWidth)
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    @ViewBuilder
    private func liveWorkspaceContextPills(controlRadius: CGFloat) -> some View {
        let sources: [AIContextSnapshot.Source] = [
            .calendar, .reminders, .notes, .clipboard,
            .shelf, .scripts, .terminal, .music, .vitals
        ]
        ForEach(sources) { source in
            let isOn = state.contextPreferences.isEnabled(source)
            let label = source.displayName
            Button {
                withAnimation(PurahMotionPolicy.microLight) {
                    var prefs = state.contextPreferences
                    prefs.setEnabled(!isOn, for: source)
                    state.contextPreferences = prefs
                }
            } label: {
                HStack(alignment: .center, spacing: 2.5) {
                    Image(systemName: source.systemIcon)
                        .font(.system(size: 7.5, weight: .semibold))
                    Text(label)
                        .font(tokens.bodyFont(size: 8, weight: isOn ? .semibold : .medium))
                        .lineLimit(1)
                }
                .foregroundColor(isOn ? roleColor : tokens.hudSecondaryInk.opacity(0.75))
                .padding(.horizontal, 5.5)
                .frame(height: 20)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(isOn ? roleColor.opacity(isDark ? 0.16 : 0.12) : tokens.controlFill.opacity(0.65))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(isOn ? roleColor.opacity(0.42) : tokens.cardBorder.opacity(0.7), lineWidth: tokens.geometry.borderWidth)
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help(label)
            .accessibilityLabel(label)
        }
    }
}

private struct StreamingCursorPulseView: View {
    let accentColor: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PurahStreamingCursorPulseRepresentable(
            accentColor: accentColor,
            isDark: colorScheme == .dark,
            isAnimated: !reduceMotion
        )
        .frame(width: 6, height: 11)
        .allowsHitTesting(false)
    }
}

private struct PurahStreamingCursorPulseRepresentable: NSViewRepresentable {
    let accentColor: Color
    let isDark: Bool
    let isAnimated: Bool

    func makeNSView(context: Context) -> StreamingCursorPulseLayerView {
        let view = StreamingCursorPulseLayerView()
        view.apply(accentColor: accentColor, isDark: isDark, isAnimated: isAnimated)
        return view
    }

    func updateNSView(_ view: StreamingCursorPulseLayerView, context: Context) {
        view.apply(accentColor: accentColor, isDark: isDark, isAnimated: isAnimated)
    }
}

/// Pure Core Animation streaming cursor pulse. Transparent, click-through, and
/// driven on the render server via `CABasicAnimation` without SwiftUI `.repeatForever`.
private final class StreamingCursorPulseLayerView: NSView {
    private let cursorLayer = CALayer()
    private var isAnimated: Bool = true
    private static let animationKey = "streamingCursorOpacityPulse"

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        cursorLayer.cornerRadius = 1.5
        cursorLayer.cornerCurve = .continuous
        layer?.addSublayer(cursorLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(accentColor: Color, isDark: Bool, isAnimated: Bool) {
        let resolvedCGColor = Self.resolveColor(accentColor, isDark: isDark)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = NSColor.clear.cgColor
        cursorLayer.backgroundColor = resolvedCGColor
        CATransaction.commit()

        self.isAnimated = isAnimated
        syncAnimation()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.frame = bounds
        CATransaction.commit()
        syncAnimation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cursorLayer.removeAnimation(forKey: Self.animationKey)
        } else {
            syncAnimation()
        }
    }

    private func syncAnimation() {
        guard window != nil else {
            cursorLayer.removeAnimation(forKey: Self.animationKey)
            return
        }

        guard isAnimated else {
            cursorLayer.removeAnimation(forKey: Self.animationKey)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorLayer.opacity = 0.85
            CATransaction.commit()
            return
        }

        guard cursorLayer.animation(forKey: Self.animationKey) == nil else {
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.opacity = 1.0
        CATransaction.commit()

        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.35
        anim.duration = 0.6
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        anim.isRemovedOnCompletion = false
        cursorLayer.add(anim, forKey: Self.animationKey)
    }

    private static func resolveColor(_ color: Color, isDark: Bool) -> CGColor {
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        var resolved = NSColor.clear.cgColor
        let extract: () -> Void = {
            let nsColor = NSColor(color)
            resolved = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
        }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(extract)
        } else {
            extract()
        }
        return resolved
    }
}

public struct AIRitualBriefBannerView: View {
    public let brief: AIRitualBrief
    public let accentColor: Color
    public let isCollapsed: Bool
    public let canCollapse: Bool
    public let onToggleCollapse: () -> Void
    public let onSynthesize: () -> Void
    public let onSaveToNotes: () -> Void
    public let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        brief: AIRitualBrief,
        accentColor: Color,
        isCollapsed: Bool = false,
        canCollapse: Bool = true,
        onToggleCollapse: @escaping () -> Void = {},
        onSynthesize: @escaping () -> Void = {},
        onSaveToNotes: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.brief = brief
        self.accentColor = accentColor
        self.isCollapsed = isCollapsed
        self.canCollapse = canCollapse
        self.onToggleCollapse = onToggleCollapse
        self.onSynthesize = onSynthesize
        self.onSaveToNotes = onSaveToNotes
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let isDark = tokens.isDark
        let ink = tokens.hudPrimaryInk

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: brief.kind.systemIcon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(accentColor)
                    .frame(width: 14)

                Text(brief.title)
                    .font(tokens.displayFont(size: 10, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(ink.opacity(0.94))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(brief.subtitle)
                    .font(tokens.monoFont(size: 8.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)

                Spacer(minLength: 4)

                if canCollapse {
                    Button(action: onToggleCollapse) {
                        Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(tokens.controlFill))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("ai.ritual.action.collapseHelp".localized)
                    .accessibilityLabel("ai.ritual.action.collapseHelp".localized)
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(tokens.controlFill))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("ai.ritual.action.dismissHelp".localized)
                .accessibilityLabel("ai.ritual.action.dismissHelp".localized)
            }

            if !isCollapsed {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(brief.highlights.prefix(3).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .center, spacing: 4) {
                            Circle()
                                .fill(accentColor.opacity(0.75))
                                .frame(width: 3.5, height: 3.5)
                            Text(line)
                                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                                .foregroundColor(ink.opacity(0.86))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }

                HStack(spacing: 5) {
                    Button(action: onSynthesize) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("ai.ritual.action.synthesize".localized)
                                .font(tokens.bodyFont(size: 9, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundColor(accentColor.contrastingSolidInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(accentColor)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ai.ritual.action.synthesizeHelp".localized)
                    .accessibilityLabel("ai.ritual.action.synthesizeHelp".localized)

                    Button(action: onSaveToNotes) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "note.text.badge.plus")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("ai.ritual.action.saveToNotes".localized)
                                .font(tokens.bodyFont(size: 9, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(ink.opacity(0.88))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ai.ritual.action.saveToNotesHelp".localized)
                    .accessibilityLabel("ai.ritual.action.saveToNotesHelp".localized)

                    Spacer(minLength: 0)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(tokens.controlFill)
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(accentColor.opacity(isDark ? 0.12 : 0.08))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(accentColor.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
        )
    }
}

private struct AIThreadReasoningScrollView: View {
    let reasoning: String
    let isStreamingThisTurn: Bool
    let accentColor: Color
    let controlRadius: CGFloat

    @State private var reasoningScrollController = TailFollowScrollController()

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    var body: some View {
        ScrollViewReader { reasoningProxy in
            ZStack(alignment: .bottomTrailing) {
                PurahScrollableBody(indicators: .automatic) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(reasoning)
                            .font(tokens.monoFont(size: 9.5, weight: .regular))
                            .foregroundColor(tokens.hudPrimaryInk.opacity(0.72))
                            .lineSpacing(2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                        Color.clear
                            .frame(height: 1)
                            .id("reasoningTail")
                    }
                }
                .purahTailFollow(controller: reasoningScrollController)
                .onChange(of: reasoning) { _, _ in
                    if isStreamingThisTurn && reasoningScrollController.shouldAutoScrollOnContentUpdate {
                        reasoningScrollController.performProgrammaticScrollToBottom(animated: false) {
                            reasoningProxy.scrollTo("reasoningTail", anchor: .bottom)
                        }
                    }
                }
                .onAppear {
                    if isStreamingThisTurn && reasoningScrollController.shouldAutoScrollOnContentUpdate {
                        reasoningScrollController.performProgrammaticScrollToBottom(animated: false) {
                            reasoningProxy.scrollTo("reasoningTail", anchor: .bottom)
                        }
                    }
                }

                if reasoningScrollController.showsJumpToBottom {
                    FloatingScrollToBottomButton(accentColor: accentColor, compact: true) {
                        reasoningScrollController.jumpToBottom {
                            reasoningProxy.scrollTo("reasoningTail", anchor: .bottom)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 96)
        .background(tokens.recessedWellFill)
        .cornerRadius(controlRadius)
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }
}
