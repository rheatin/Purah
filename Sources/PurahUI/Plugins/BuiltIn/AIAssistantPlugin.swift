// Sources/PurahUI/Plugins/BuiltIn/AIAssistantPlugin.swift
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PurahCore

// MARK: - AI Assistant Plugin
public struct AIAssistantPlugin: PurahPodPlugin {
    public nonisolated var manifest: PurahPluginManifest {
        if let catalog = PurahPluginManifest.builtInCatalog.first(where: { $0.id == "ai" }) {
            return catalog
        }
        return PurahPluginManifest(
            id: "ai",
            displayName: "AI",
            systemIcon: "sparkles",
            author: "Project Purah",
            version: "0.1.0",
            description: "Intelligent bezel AI sidecar for quick actions, chat, and text transformations",
            defaultEdge: .right,
            preferredZone: .goldenAction,
            ergonomicWeight: 38.0,
            minLengthRatio: 0.18,
            defaultColorHex: "#A855F7",
            defaultDrawerWidth: 420.0,
            category: .systemService,
            permissions: [.pasteboard, .fileSystem, .accessibility, .screenRecording, .microphone],
            tags: ["ai", "assistant", "chat", "translate", "rewrite"],
            pollingInterval: 60.0,
            supportsAlerts: true,
            alertStyle: .subtleGlow
        )
    }

    public let state: AIAssistantPluginState

    public init(state: AIAssistantPluginState = AIAssistantPluginState()) {
        self.state = state
    }

    /// A streaming answer or active background subagent is the pod's work; the host renders the sweep.
    public func activity(store: PurahWorkspaceStore) -> PurahPodActivity {
        (state.isStreaming || state.subagentManager.hasActiveJobs) ? .working : .idle
    }
    public var usesActivitySweepForRunningChips: Bool { true }

    // MARK: - Views
    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        .solid(color: Color(hex: state.selectedRole.colorHex), hasContent: true)
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(AIAssistantDrawerView(state: state, store: context.store))
    }

    public func makeSteppedDrawerView(subItemId: String, context: PurahPluginContext) -> AnyView? {
        if subItemId.hasPrefix("ai-playbook-") {
            let playbookId = String(subItemId.dropFirst("ai-playbook-".count))
            guard let playbook = state.playbooks.first(where: { $0.id == playbookId }) else {
                return nil
            }
            return AnyView(AIPlaybookSteppedDrawerView(
                playbook: playbook,
                state: state,
                context: context,
                minChipHeight: decomposedPolicy(store: context.store).minChipHeight
            ))
        }
        let roleId = subItemId.replacingOccurrences(of: "ai-", with: "")
        guard let role = state.rolePresets.first(where: { $0.id == roleId }) ??
            AIQuickActionType(rawValue: roleId).map({ AIRolePreset.from(action: $0) }) else {
            return nil
        }
        return AnyView(AIAssistantSteppedDrawerView(
            role: role,
            state: state,
            context: context,
            minChipHeight: decomposedPolicy(store: context.store).minChipHeight
        ))
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(AIAssistantPluginSettingsView(state: state, store: store))
    }

    // MARK: - Header Accessory & Trailing
    /// The pill names the provider that will answer the next message, which is
    /// also the thing the menu behind it changes.
    ///
    /// It used to name the model recorded on the answer on screen instead. That
    /// made the pill describe something other than its own control: switching
    /// provider left the label on the old answer, so the click looked like it
    /// had done nothing while the terminal footer — which reads the settings —
    /// already said OpenAI. The answer's own attribution is still shown, as a
    /// non-clickable line in the menu, where it cannot be read as the current
    /// setting.
    public func makeHeaderAccessoryView(context: PurahPluginContext) -> AnyView? {
        let attribution = headerAttribution()
        let answerAuthor = viewedAnswerAttribution(differingFrom: attribution.fullName)
        return AnyView(
            AIAssistantHeaderProviderPill(
                state: state,
                attribution: attribution,
                answerAuthor: answerAuthor,
                accentColor: context.accentColor,
                baseEntries: providerEntries(
                    attribution: attribution,
                    answerAuthor: answerAuthor
                )
            )
        )
    }

    private func providerEntries(
        attribution: (icon: String, label: String, fullName: String),
        answerAuthor: String?
    ) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "current-provider",
                title: attribution.fullName,
                isDisabled: true,
                showsCheckmark: false
            ))
        ]
        if let answerAuthor {
            entries.append(.item(PurahDropdownItem(
                id: "answer-author",
                title: String(format: "ai.header.answerBy".localized, answerAuthor),
                isDisabled: true,
                showsCheckmark: false
            )))
        }
        entries.append(.separator("provider-http-profiles"))
        for profile in state.httpProviderProfiles where profile.protocolKind == .openAICompatible {
            let targetProvider = profile.protocolKind.providerKind
            let isSelected = state.selectedProvider == targetProvider && state.activeOpenAIProfileId == profile.id
            let isLoopback = AIProviderCapabilities.isLoopbackURL(profile.baseURL)
            let icon = isLoopback ? "desktopcomputer" : targetProvider.systemIcon
            entries.append(.item(PurahDropdownItem(
                id: "http-profile-\(profile.id)",
                title: "\(profile.name) · \(profile.model)",
                systemImage: icon,
                isSelected: isSelected,
                action: {
                    state.selectHTTPProfile(profile.id, for: profile.protocolKind)
                    state.selectedProvider = targetProvider
                }
            )))
        }
        entries.append(.separator("provider-local-engines"))
        entries.append(.item(PurahDropdownItem(
            id: AIProviderKind.localCLI.rawValue,
            title: AIProviderKind.localCLI.displayName,
            systemImage: AIProviderKind.localCLI.systemIcon,
            isSelected: state.selectedProvider == .localCLI,
            action: { state.selectedProvider = .localCLI }
        )))
        entries.append(.item(PurahDropdownItem(
            id: AIProviderKind.appleIntelligence.rawValue,
            title: AIProviderKind.appleIntelligence.displayName,
            systemImage: AIProviderKind.appleIntelligence.systemIcon,
            isSelected: state.selectedProvider == .appleIntelligence,
            action: { state.selectedProvider = .appleIntelligence }
        )))
        return entries
    }

    /// What the header pill says, and the full text behind it: the provider the
    /// next message will use.
    func headerAttribution() -> (icon: String, label: String, fullName: String) {
        let configured = state.selectedProvider
        let providerLabel: String = {
            switch configured {
            case .httpOpenAI:
                let profile = state.activeHTTPProfile(for: .openAICompatible)
                return profile.isDefault ? configured.displayName : profile.name
            case .httpAnthropic:
                let profile = state.activeHTTPProfile(for: .anthropic)
                return profile.isDefault ? configured.displayName : profile.name
            default:
                return configured.displayName
            }
        }()
        if let model = configuredModelName(for: configured)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            return (configured.systemIcon, model, "\(providerLabel) · \(model)")
        }
        return (configured.systemIcon, providerShortLabel(configured), providerLabel)
    }

    /// The provider and model recorded on the answer currently on screen, when
    /// that differs from what the next message will use — the provider routed
    /// elsewhere or the setting changed after the answer arrived.
    ///
    /// Nil when nothing has answered, when the answer predates attribution, or
    /// when it agrees with the pill.
    func viewedAnswerAttribution(differingFrom configured: String) -> String? {
        guard let viewed = state.currentViewedAssistantMessage else { return nil }
        let model = viewed.resolvedModel?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // An old message with neither a model nor a provider says nothing.
        guard let provider = viewed.providerKind ?? (model.isEmpty ? nil : state.selectedProvider) else {
            return nil
        }
        let fullName = model.isEmpty ? provider.displayName : "\(provider.displayName) · \(model)"
        return fullName == configured ? nil : fullName
    }

    private func configuredModelName(for kind: AIProviderKind) -> String? {
        switch kind {
        case .httpOpenAI:
            return state.activeHTTPProfile(for: .openAICompatible).model
        case .httpAnthropic:
            return state.activeHTTPProfile(for: .anthropic).model
        case .httpOllama:
            return state.ollamaModel
        case .localCLI:
            let trimmed = state.cliModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .appleIntelligence:
            return nil
        }
    }

    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        let isWorkflow = AIRoleCapabilityPolicy.resolve(for: state.selectedRole).tier == .transform
        return AnyView(
            PurahHeaderGroup {
                PurahHeaderButton(
                    systemImage: "plus.bubble",
                    help: isWorkflow ? "ai.header.resetWorkflow".localized : "ai.header.newTopic".localized,
                    tint: context.accentColor,
                    isEmphasized: true
                ) {
                    if isWorkflow {
                        withAnimation(PurahMotionPolicy.surfaceSoft) {
                            state.resetWorkflowBuffer()
                        }
                    } else {
                        withAnimation(PurahMotionPolicy.surfaceSoft) {
                            _ = state.startNewTopic()
                        }
                    }
                }

                PurahHeaderButton(
                    systemImage: "brain.head.profile",
                    help: "ai.header.memoryBook".localized,
                    tint: context.accentColor,
                    isActive: state.isShowingMemoryBook
                ) {
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        let willShow = !state.isShowingMemoryBook
                        state.isShowingMemoryBook = willShow
                        if willShow {
                            state.isShowingHistoryPanel = false
                            state.historySearchFocusNonce = 0
                        }
                    }
                }

                PurahHeaderButton(
                    systemImage: "text.magnifyingglass",
                    help: "ai.header.searchAndSaved".localized,
                    tint: context.accentColor,
                    isActive: state.isShowingHistoryPanel
                ) {
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        let willShow = !state.isShowingHistoryPanel
                        state.isShowingHistoryPanel = willShow
                        if willShow {
                            state.isShowingMemoryBook = false
                            state.historySearchFocusNonce &+= 1
                        } else {
                            state.historySearchFocusNonce = 0
                        }
                    }
                }
            }
        )
    }

    private func providerShortLabel(_ kind: AIProviderKind) -> String {
        switch kind {
        case .appleIntelligence: return "Apple Intelligence"
        case .localCLI: return "CLI: \(state.selectedCLI.rawValue)"
        case .httpOpenAI: return "OpenAI"
        case .httpAnthropic: return "Claude"
        case .httpOllama: return "Ollama"
        }
    }

    // MARK: - Lifecycle
    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
    }

    public var preferredPollingInterval: TimeInterval? { 60.0 }

    public func onPollingTick(store: PurahWorkspaceStore) async {
        state.evaluateRituals(store: store, triggerRailGlowIfClosed: true)
    }

    // MARK: - Capability Provider & Layout
    public var supportedDrawerModes: Set<PurahDrawerMode> { [.composite, .stepped] }
    public var supportedDropTypes: [UTType] { AISingleZoneDropDelegate.acceptedTypes }

    public func onDrop(providers: [NSItemProvider], context: PurahPluginContext) -> Bool {
        let activateForDrop: () -> Void = {
            let firstChipId: String? = (self.isDecomposed(store: context.store) && self.subItemCount(store: context.store) > 0)
                ? self.steppedItems(context: context).first?.id
                : nil
            context.store.activateDrawerForHandoff(podId: self.manifest.id, itemId: firstChipId)
        }
        let dropTarget: AIDropZoneTarget = AIRoleCapabilityPolicy.resolve(for: state.selectedRole).tier == .transform
            ? .workbenchSource
            : .timelineComposer
        if state.ingestDropFromDrag(target: dropTarget) {
            activateForDrop()
            return true
        }
        return state.handleDroppedProviders(providers, target: dropTarget) {
            activateForDrop()
        }
    }

    public var handoffTargets: [PurahHandoffTarget] {
        [
            PurahHandoffTarget(
                id: "ask",
                title: "handoff.target.ask_ai".localized,
                systemImage: "sparkles",
                acceptedKinds: [.text, .url, .file, .image, .color],
                autoExpandDrawer: true
            )
        ]
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        guard targetId == "ask" else { return false }
        let accepted: Bool
        switch payload.kind {
        case .text, .url, .color:
            accepted = state.stageHandoff(text: payload.displayText)
        case .file, .image:
            guard let paths = payload.filePaths, !paths.isEmpty else { return false }
            accepted = state.stageHandoff(text: payload.text, filePaths: paths)
        }
        if accepted {
            context.showToast("handoff.target.ask_ai".localized, "sparkles")
        }
        return accepted
    }

    private enum RailSubItem {
        case role(AIRolePreset)
        case playbook(AIPersonalPlaybook)

        var id: String {
            switch self {
            case .role(let r): return "ai-\(r.id)"
            case .playbook(let p): return "ai-playbook-\(p.id)"
            }
        }

        @MainActor
        var title: String {
            switch self {
            case .role(let r): return r.title
            case .playbook(let p): return p.resolvedTitle
            }
        }
    }

    private var visibleRailSubItems: [RailSubItem] {
        let maxRoles = max(state.maxRailRoles, 1)
        let roles = Array(state.enabledRoles.prefix(maxRoles)).map { RailSubItem.role($0) }
        let pinnedPlaybooks = state.railPinnedPlaybooks.map { RailSubItem.playbook($0) }
        return roles + pinnedPlaybooks
    }

    public var decomposedPolicy: PurahDecomposedPolicy {
        return PurahDecomposedPolicy(
            maxRailItems: max(max(state.maxRailRoles, 1) + state.railPinnedPlaybooks.count, 1),
            minChipHeight: 52.0,
            maxChipHeight: 210.0,
            spacing: 2.5,
            overflowStrategy: .truncate
        )
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        return PurahDecomposedPolicy(
            maxRailItems: max(max(state.maxRailRoles, 1) + state.railPinnedPlaybooks.count, 1),
            minChipHeight: 52.0,
            maxChipHeight: 210.0,
            spacing: 2.5,
            overflowStrategy: .truncate
        )
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) {
            return 260.0
        }
        let activeCount = visibleRailSubItems.count
        return decomposedPolicy(store: store).calculateMinimumHeight(activeCount: activeCount)
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        320.0
    }

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        isDecomposed(store: store) ? 390.0 : 420.0
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 340.0, maximum: 560.0)
    }

    public var isDecomposed: Bool {
        state.isDecomposed
    }

    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return state.isDecomposed && store._isAIDecomposed
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        state.isDecomposed = decomposed
        state.save()
        store._isAIDecomposed = decomposed
        // Five roles need five chips. Switching the mode on resizes the pod
        // once so the chips are actually on the rail; after that the sculpted
        // length is the truth again.
        if decomposed { store.ensurePodFitsDecomposedChips(podId: manifest.id) }
    }

    public var subItemCount: Int {
        state.isDecomposed ? visibleRailSubItems.count : 0
    }

    public var subItemTitles: [String] {
        state.isDecomposed ? visibleRailSubItems.map(\.title) : []
    }

    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return visibleRailSubItems.count
    }

    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        let isDecomp = state.isDecomposed && store._isAIDecomposed
        let items = visibleRailSubItems
        guard isDecomp, index >= 0, index < items.count else { return nil }
        return items[index].id
    }

    public func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        let isDecomp = state.isDecomposed && store._isAIDecomposed
        let items = visibleRailSubItems
        guard isDecomp, index >= 0, index < items.count else { return nil }
        return items[index].title
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        visibleRailSubItems.map { item in
            switch item {
            case .role(let role):
                let isRunning = state.isStreaming && (state.activeRole?.id == role.id || state.activeQuickAction?.id == role.id || state.selectedRoleId == role.id)
                return PurahPluginSubItem(
                    id: "ai-\(role.id)",
                    title: role.title,
                    subtitle: role.isTransform ? "Transform" : "Prompt",
                    systemIcon: role.systemIcon,
                    badge: role.isTransform ? "TRANSFORM" : "PROMPT",
                    state: isRunning ? .running : .normal,
                    gaugeRatio: nil,
                    gaugeStyle: .none,
                    tintColorHex: role.colorHex,
                    isPinned: context.isItemPinned("ai-\(role.id)")
                )
            case .playbook(let playbook):
                let steppedKey = "playbook-\(playbook.id)"
                let isRunning = state.steppedRunningRoleIds.contains(steppedKey)
                return PurahPluginSubItem(
                    id: "ai-playbook-\(playbook.id)",
                    title: playbook.resolvedTitle,
                    subtitle: playbook.resolvedSubtitle,
                    systemIcon: playbook.systemIcon,
                    badge: "PLAYBOOK",
                    state: isRunning ? .running : .normal,
                    gaugeRatio: nil,
                    gaugeStyle: .none,
                    tintColorHex: "#A855F7",
                    isPinned: context.isItemPinned("ai-playbook-\(playbook.id)")
                )
            }
        }
    }

    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        if state.enabledRoles.contains(where: { store.isItemPinned(id: "ai-\($0.id)") }) {
            return true
        }
        return state.railPinnedPlaybooks.contains { store.isItemPinned(id: "ai-playbook-\($0.id)") }
    }

    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        itemId.hasPrefix("ai-")
    }

    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        if let subItemId, subItemId.hasPrefix("ai-playbook-") {
            let playbookId = String(subItemId.dropFirst("ai-playbook-".count))
            if let playbook = state.playbooks.first(where: { $0.id == playbookId }) {
                context.performHaptic(.levelChange)
                state.runPlaybook(playbook, store: context.store, fromSteppedChip: true)
                context.requestExpand()
                return
            }
        }
        if let subId = subItemId?.replacingOccurrences(of: "ai-", with: ""),
           let role = state.rolePresets.first(where: { $0.id == subId }) ?? AIQuickActionType(rawValue: subId).map({ AIRolePreset.from(action: $0) }) {
            context.performHaptic(.levelChange)
            if let captured = AIAssistantService.shared.captureFrontmostSelection(),
               !captured.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state.sendPrompt(captured.text, role: role, originalSelection: captured.text)
            } else if let pbText = NSPasteboard.general.string(forType: .string),
                      !pbText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Never auto-transmit unconfirmed clipboard contents (may hold secrets/passwords);
                // prefill the composer and focus it so the user confirms with one Enter.
                state.selectedRoleId = role.id
                state.currentInputText = pbText
                state.focusRequestCounter &+= 1
                context.requestExpand()
            } else {
                context.requestExpand()
            }
        } else {
            context.requestExpand()
        }
    }
}

private struct AIAssistantHeaderProviderPill: View {
    let state: AIAssistantPluginState
    let attribution: (icon: String, label: String, fullName: String)
    let answerAuthor: String?
    let accentColor: Color
    let baseEntries: [PurahDropdownEntry]

    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var isModelUnavailable: Bool {
        state.isConfiguredModelUnavailable
    }

    private var dropdownEntries: [PurahDropdownEntry] {
        guard isModelUnavailable else { return baseEntries }
        let provider = state.selectedProvider
        let availableModels = state.fetchedModels[provider] ?? []
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "model-unavailable-warning",
                title: "ai.model.unavailableHint".localized,
                systemImage: "exclamationmark.triangle.fill",
                iconTint: tokens.warningAccent,
                isDisabled: true,
                showsCheckmark: false
            ))
        ]
        for modelId in availableModels {
            entries.append(.item(PurahDropdownItem(
                id: "switch-model-\(modelId)",
                title: modelId,
                systemImage: provider.systemIcon,
                isSelected: false,
                action: {
                    switch provider {
                    case .httpOpenAI:
                        state.openAIModel = modelId
                    case .httpAnthropic:
                        state.anthropicModel = modelId
                    case .httpOllama:
                        state.ollamaModel = modelId
                    default:
                        break
                    }
                }
            )))
        }
        entries.append(.separator("provider-unavailable-divider"))
        entries.append(contentsOf: baseEntries)
        return entries
    }

    private var tooltipText: String {
        if isModelUnavailable {
            return String(format: "ai.model.unavailableTooltip".localized, attribution.fullName)
        }
        return answerAuthor.map {
            "\(attribution.fullName)\n" + String(format: "ai.header.answerBy".localized, $0)
        } ?? attribution.fullName
    }

    var body: some View {
        PurahDropdown(
            entries: dropdownEntries,
            presentation: .inline(),
            panelWidth: isModelUnavailable ? 240 : 220,
            panelMaxHeight: 240
        ) {
            PurahHeaderMenuLabel(
                text: attribution.label,
                icon: isModelUnavailable ? "exclamationmark.triangle.fill" : attribution.icon,
                tint: isModelUnavailable ? tokens.warningAccent : accentColor,
                maxTextWidth: 112
            )
        }
        .fixedSize(horizontal: true, vertical: false)
        .help(tooltipText)
        // A `Menu` lays out its label as three separate accessibility
        // elements — the icon, the text and the chevron — so VoiceOver
        // announced this pill three times (as "Network Nodes Connected By
        // Lines", "OpenAI", "Go Down"). Collapsing to one element with the
        // real name gives a single, meaningful stop.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isModelUnavailable ? tooltipText : attribution.fullName)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - AI Assistant Settings View
public struct AIAssistantPluginSettingsView: View {
    @Bindable public var state: AIAssistantPluginState
    public let store: PurahWorkspaceStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var expandedRoleId: String? = nil
    @State private var isAddingRole: Bool = false
    @State private var newRoleTitle: String = ""
    @State private var newRoleIcon: String = "sparkles"
    @State private var newRolePrompt: String = ""
    @State private var newRoleIsTransform: Bool = false

    @State private var isAddingMCPServer: Bool = false
    @State private var newServerName: String = ""
    @State private var newServerCommand: String = ""
    @State private var newServerArgs: String = ""

    /// Templates read from the custom CLI's own `--help`, and why none came back.
    @State private var inferredTemplates: [CLITemplateCandidate] = []
    @State private var isInferringTemplates = false
    @State private var inferTemplateNotice: String? = nil
    /// The last template this view filled in by itself, so a hand-typed one is
    /// never overwritten by picking a different binary.
    @State private var autoInferTask: Task<Void, Never>? = nil

    @State private var isLocalSkillsExpanded: Bool = false
    @State private var localSkillSearchQuery: String = ""
    @State private var selectedSkillSourceFilter: AILocalSkillSource? = nil
    @State private var skillDisplayLimit: Int = 15
    @FocusState private var isLocalSkillSearchFocused: Bool

    @State private var expandedPlaybookId: String? = nil
    @State private var isAddingPlaybook: Bool = false
    @State private var newPlaybookTitle: String = ""
    @State private var newPlaybookIcon: String = "bolt.heart.fill"
    @State private var newPlaybookPrompt: String = ""
    @State private var newPlaybookSources: Set<AIContextSnapshot.Source> = [.calendar, .reminders]
    @State private var newPlaybookIncludeTrail: Bool = false
    @State private var newPlaybookSlot: AIExecutionSlot = .mainAssistant

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    private var isCustomCLI: Bool { state.selectedCLI == .custom }

    private var resolvedCLIPath: String? {
        AIAssistantService.shared.resolveCLIPath(
            for: state.selectedCLI,
            customPath: isCustomCLI ? state.customCLIPath : nil
        )
    }

    private var defaultCLIInvocation: String {
        state.selectedCLI.convention.fresh
    }

    private var cliPathBinding: Binding<String> {
        Binding(
            get: {
                let override = state.customCLIPath
                return override.isEmpty ? (resolvedCLIPath ?? "") : override
            },
            set: { state.customCLIPath = $0 }
        )
    }

    private var cliArgumentsBinding: Binding<String> {
        Binding(
            get: {
                let override = state.customCLIArguments
                return override.isEmpty ? defaultCLIInvocation : override
            },
            set: { state.setCustomCLIArguments($0, inferred: false) }
        )
    }

    public init(state: AIAssistantPluginState, store: PurahWorkspaceStore) {
        self.state = state
        self.store = store
    }

    @State private var showAdvancedSettings: Bool = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Core Essentials: Backend + Quick-Ask + Playbooks + Workspace Context + Memory + Retention
            providerConfigurationCard

            quickAskHotKeyCard

            personalPlaybooksCard

            workspaceContextCard

            personalMemorySettingsCard

            sessionRetentionCard

            // Advanced Settings Disclosure (Model Routing · Roles · Skills & MCP)
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        showAdvancedSettings.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(palette.primaryAccent)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("ai.settings.advancedTitle".localized)
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("ai.settings.advancedSubtitle".localized)
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        Spacer()
                        Image(systemName: showAdvancedSettings ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                            .fill(palette.surfaceBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                            .stroke(palette.borderColor.opacity(0.35), lineWidth: 1.0)
                    )
                }
                .buttonStyle(.plain)

                if showAdvancedSettings {
                    modelRoutingCard
                    rolesAndPromptsCard
                    skillsAndMCPServersCard
                }
            }
        }
        .padding(10)
    }

    // MARK: - Quick-Ask Hotkey Card
    @ViewBuilder
    private var quickAskHotKeyCard: some View {
        settingsSectionCard(
            title: "ai.settings.quickAskHotKey.cardTitle".localized,
            subtitle: "ai.settings.quickAskHotKey.cardSubtitle".localized,
            icon: "keyboard.badge.ellipsis",
            iconColor: palette.primaryAccent
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("ai.settings.quickAskHotKey.enableTitle".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("ai.settings.quickAskHotKey.enableSubtitle".localized)
                            .font(tokens.bodyFont(size: 9, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    PurahThemedToggle(
                        isOn: Binding(
                            get: { store.isAIQuickAskHotKeyEnabled },
                            set: { enabled in
                                store.isAIQuickAskHotKeyEnabled = enabled
                                store.savePersistentState()
                                if enabled {
                                    GlobalHotKeyManager.shared.registerQuickAsk(shortcut: store.aiQuickAskHotKeyShortcut)
                                } else {
                                    GlobalHotKeyManager.shared.unregisterQuickAsk()
                                }
                                store.onAIQuickAskHotKeySettingsChanged?()
                            }
                        ),
                        accentColor: tokens.primaryAccent,
                        accessibilityLabel: PurahA11y.rowLabel(
                            "ai.settings.quickAskHotKey.enableTitle".localized,
                            detail: "ai.settings.quickAskHotKey.enableSubtitle".localized
                        ),
                        helpText: "ai.settings.quickAskHotKey.enableSubtitle".localized
                    )
                }

                if store.isAIQuickAskHotKeyEnabled {
                    Divider().opacity(0.3)
                    KeyboardShortcutRecorderView(store: store, target: .aiQuickAsk)
                }
            }
        }
    }

    // MARK: - Personal Playbooks Card
    @ViewBuilder
    private var personalPlaybooksCard: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        settingsSectionCard(
            title: "ai.settings.playbooks.title".localized,
            subtitle: "ai.settings.playbooks.subtitle".localized,
            icon: "bolt.heart.fill",
            iconColor: palette.primaryAccent,
            trailing: Button {
                withAnimation(PurahMotionPolicy.surfaceSoft) {
                    isAddingPlaybook.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isAddingPlaybook ? "minus" : "plus")
                        .font(.system(size: 8.5, weight: .bold))
                    Text((isAddingPlaybook ? "ai.settings.playbooks.cancel" : "ai.settings.playbooks.new").localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(palette.primaryAccent.opacity(0.14))
                .foregroundColor(palette.primaryAccent)
                .cornerRadius(controlRadius)
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(palette.primaryAccent.opacity(0.30), lineWidth: 0.8)
                )
            }
            .buttonStyle(.tactile)
            .help((isAddingPlaybook ? "ai.settings.playbooks.cancel" : "ai.settings.playbooks.new").localized)
            .accessibilityLabel((isAddingPlaybook ? "ai.settings.playbooks.cancel" : "ai.settings.playbooks.new").localized)
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if isAddingPlaybook {
                    newPlaybookCard
                }

                ForEach(state.playbooks) { playbook in
                    playbookRowView(playbook: playbook)
                }
            }
        }
    }

    @ViewBuilder
    private var newPlaybookCard: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        VStack(alignment: .leading, spacing: 8) {
            Text("ai.settings.playbooks.createTitle".localized)
                .font(tokens.displayFont(size: 10.5, weight: .bold))
                .foregroundColor(tokens.hudPrimaryInk)

            HStack(spacing: 8) {
                customInputCapsule {
                    TextField("ai.settings.playbooks.titlePlaceholder".localized, text: $newPlaybookTitle)
                        .textFieldStyle(.plain)
                        .font(tokens.bodyFont(size: 10.5))
                }

                customInputCapsule {
                    TextField("ai.settings.playbooks.iconPlaceholder".localized, text: $newPlaybookIcon)
                        .textFieldStyle(.plain)
                        .font(tokens.monoFont(size: 10))
                }
                .frame(width: 112)
            }

            playbookSourcesSelector(
                selectedSources: $newPlaybookSources,
                includeTrail: $newPlaybookIncludeTrail,
                preferredSlot: $newPlaybookSlot
            )

            Text("ai.settings.playbooks.promptLabel".localized)
                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)

            TextEditor(text: $newPlaybookPrompt)
                .font(tokens.monoFont(size: 9.5))
                .frame(minHeight: 62, maxHeight: 110)
                .padding(6)
                .background(tokens.hudPrimaryInk.opacity(0.04))
                .cornerRadius(controlRadius)
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(palette.borderColor.opacity(0.25), lineWidth: 0.8)
                )

            HStack {
                Spacer()

                Button("ai.settings.playbooks.cancel".localized) {
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        isAddingPlaybook = false
                        newPlaybookTitle = ""
                        newPlaybookPrompt = ""
                        newPlaybookIcon = "bolt.heart.fill"
                        newPlaybookSources = [.calendar, .reminders]
                        newPlaybookIncludeTrail = false
                        newPlaybookSlot = .mainAssistant
                    }
                }
                .buttonStyle(.tactile)
                .font(tokens.bodyFont(size: 10, weight: .medium))

                Button("ai.settings.playbooks.save".localized) {
                    let cleanTitle = newPlaybookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanPrompt = newPlaybookPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanTitle.isEmpty, !cleanPrompt.isEmpty else { return }
                    let slugBase = cleanTitle.lowercased()
                        .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                    let id = (slugBase.isEmpty ? "playbook" : slugBase) + "-\(UUID().uuidString.prefix(4).lowercased())"
                    let created = AIPersonalPlaybook(
                        id: id,
                        title: cleanTitle,
                        subtitle: "",
                        systemIcon: newPlaybookIcon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "bolt.heart.fill" : newPlaybookIcon,
                        promptTemplate: cleanPrompt,
                        contextSources: newPlaybookSources,
                        includeActivityTrail: newPlaybookIncludeTrail,
                        preferredSlot: newPlaybookSlot,
                        pinToRail: false,
                        isBuiltIn: false
                    )
                    state.addPlaybook(created)
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        isAddingPlaybook = false
                        newPlaybookTitle = ""
                        newPlaybookPrompt = ""
                        newPlaybookIcon = "bolt.heart.fill"
                        newPlaybookSources = [.calendar, .reminders]
                        newPlaybookIncludeTrail = false
                        newPlaybookSlot = .mainAssistant
                    }
                }
                .buttonStyle(.tactile)
                .font(tokens.bodyFont(size: 10, weight: .semibold))
                .disabled(
                    newPlaybookTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || newPlaybookPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(10)
        .background(palette.primaryAccent.opacity(0.06))
        .cornerRadius(cardRadius)
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(palette.primaryAccent.opacity(0.25), lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private func playbookRowView(playbook: AIPersonalPlaybook) -> some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let isExpanded = expandedPlaybookId == playbook.id

        VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 7) {
                Image(systemName: playbook.systemIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(palette.primaryAccent)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(playbook.resolvedTitle)
                            .font(tokens.displayFont(size: 10.5, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text((playbook.isBuiltIn ? "ai.settings.playbooks.builtInBadge" : "ai.settings.playbooks.customBadge").localized)
                            .font(tokens.monoFont(size: 7.5, weight: .bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(tokens.hudSecondaryInk.opacity(0.12))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .cornerRadius(3)
                    }

                    SettingsPillFlowLayout(horizontalSpacing: 4, verticalSpacing: 4) {
                        ForEach(Array(playbook.contextSources).sorted(by: { $0.rawValue < $1.rawValue })) { src in
                            Text(src.displayName)
                                .font(tokens.bodyFont(size: 8, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(tokens.controlFill)
                                .cornerRadius(3)
                        }
                        if playbook.includeActivityTrail {
                            Text("ai.settings.playbooks.trailBadge".localized)
                                .font(tokens.bodyFont(size: 8, weight: .medium))
                                .foregroundColor(palette.primaryAccent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(palette.primaryAccent.opacity(0.12))
                                .cornerRadius(3)
                        }
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    Text("ai.settings.playbooks.pinToRail".localized)
                        .font(tokens.bodyFont(size: 8.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)

                    PurahThemedToggle(
                        isOn: Binding(
                            get: { playbook.pinToRail },
                            set: { _ in
                                state.togglePlaybookPinToRail(id: playbook.id)
                            }
                        ),
                        accentColor: tokens.primaryAccent,
                        accessibilityLabel: PurahA11y.rowLabel(
                            playbook.resolvedTitle,
                            detail: "ai.settings.playbooks.pinToRailHelp".localized
                        ),
                        helpText: "ai.settings.playbooks.pinToRailHelp".localized
                    )
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

                Button {
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        expandedPlaybookId = isExpanded ? nil : playbook.id
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "pencil")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 20)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                }
                .buttonStyle(.tactile)
                .fixedSize()
                .layoutPriority(1)
                .help("ai.settings.playbooks.editHelp".localized)
                .accessibilityLabel("ai.settings.playbooks.editHelp".localized)

                if !playbook.isBuiltIn {
                    Button {
                        state.deletePlaybook(id: playbook.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(tokens.dangerAccent)
                            .frame(width: 20, height: 20)
                            .background(tokens.dangerAccent.opacity(0.08))
                            .cornerRadius(controlRadius)
                    }
                    .buttonStyle(.tactile)
                    .fixedSize()
                    .layoutPriority(1)
                    .help("ai.settings.playbooks.deleteHelp".localized)
                    .accessibilityLabel("ai.settings.playbooks.deleteHelp".localized)
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        customInputCapsule {
                            TextField("ai.settings.playbooks.titlePlaceholder".localized, text: Binding(
                                get: { playbook.title },
                                set: { var u = playbook; u.title = $0; state.updatePlaybook(u) }
                            ))
                            .textFieldStyle(.plain)
                            .font(tokens.bodyFont(size: 10))
                        }

                        customInputCapsule {
                            TextField("ai.settings.playbooks.iconPlaceholder".localized, text: Binding(
                                get: { playbook.systemIcon },
                                set: { var u = playbook; u.systemIcon = $0; state.updatePlaybook(u) }
                            ))
                            .textFieldStyle(.plain)
                            .font(tokens.monoFont(size: 10))
                        }
                        .frame(width: 100)
                    }

                    playbookSourcesSelector(
                        selectedSources: Binding(
                            get: { playbook.contextSources },
                            set: { var u = playbook; u.contextSources = $0; state.updatePlaybook(u) }
                        ),
                        includeTrail: Binding(
                            get: { playbook.includeActivityTrail },
                            set: { var u = playbook; u.includeActivityTrail = $0; state.updatePlaybook(u) }
                        ),
                        preferredSlot: Binding(
                            get: { playbook.preferredSlot },
                            set: { var u = playbook; u.preferredSlot = $0; state.updatePlaybook(u) }
                        )
                    )

                    TextEditor(text: Binding(
                        get: { playbook.promptTemplate },
                        set: { var u = playbook; u.promptTemplate = $0; state.updatePlaybook(u) }
                    ))
                    .font(tokens.monoFont(size: 9.5))
                    .frame(minHeight: 68, maxHeight: 120)
                    .padding(6)
                    .background(tokens.hudPrimaryInk.opacity(0.04))
                    .cornerRadius(controlRadius)
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(palette.borderColor.opacity(0.25), lineWidth: 0.8)
                    )
                }
                .padding(8)
                .background(tokens.hudPrimaryInk.opacity(0.025))
                .cornerRadius(controlRadius)
            }
        }
        .padding(8)
        .background(tokens.hudPrimaryInk.opacity(0.03))
        .cornerRadius(cardRadius)
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(palette.borderColor.opacity(0.20), lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private func playbookSourcesSelector(
        selectedSources: Binding<Set<AIContextSnapshot.Source>>,
        includeTrail: Binding<Bool>,
        preferredSlot: Binding<AIExecutionSlot>
    ) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        VStack(alignment: .leading, spacing: 5) {
            Text("ai.settings.playbooks.sourcesLabel".localized)
                .font(tokens.bodyFont(size: 9, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(AIContextSnapshot.Source.allCases) { source in
                        let isSelected = selectedSources.wrappedValue.contains(source)
                        Button {
                            var copy = selectedSources.wrappedValue
                            if isSelected {
                                copy.remove(source)
                            } else {
                                copy.insert(source)
                            }
                            selectedSources.wrappedValue = copy
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: source.systemIcon)
                                    .font(.system(size: 8, weight: .semibold))
                                Text(source.displayName)
                                    .font(tokens.bodyFont(size: 8.5, weight: isSelected ? .bold : .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(isSelected ? palette.primaryAccent.opacity(0.16) : tokens.controlFill)
                            .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                            .cornerRadius(controlRadius)
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(isSelected ? palette.primaryAccent.opacity(0.45) : tokens.cardBorder, lineWidth: 0.7)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(source.displayName)
                        .accessibilityLabel(source.displayName)
                    }
                }
            }

            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text("ai.settings.playbooks.includeTrail".localized)
                        .font(tokens.bodyFont(size: 9, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                    PurahThemedToggle(
                        isOn: includeTrail,
                        accentColor: tokens.primaryAccent,
                        accessibilityLabel: "ai.settings.playbooks.includeTrail".localized,
                        helpText: "ai.settings.playbooks.includeTrail".localized
                    )
                }

                Spacer()

                HStack(spacing: 4) {
                    Text("ai.settings.playbooks.slotLabel".localized)
                        .font(tokens.bodyFont(size: 9, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                    ForEach([AIExecutionSlot.mainAssistant, .fastWorkflow]) { slot in
                        let isSelected = preferredSlot.wrappedValue == slot
                        let label = slot == .mainAssistant
                            ? "ai.settings.routing.slot.main".localized
                            : "ai.settings.routing.slot.fast".localized
                        Button {
                            preferredSlot.wrappedValue = slot
                        } label: {
                            Text(label)
                                .font(tokens.bodyFont(size: 8.5, weight: isSelected ? .bold : .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(isSelected ? palette.secondaryAccent.opacity(0.16) : tokens.controlFill)
                                .foregroundColor(isSelected ? palette.secondaryAccent : tokens.hudSecondaryInk)
                                .cornerRadius(controlRadius)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Section Card Container Helper
    @ViewBuilder
    private func settingsSectionCard<Content: View>(
        title: String,
        subtitle: String? = nil,
        icon: String,
        iconColor: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        settingsSectionCard(
            title: title,
            subtitle: subtitle,
            icon: icon,
            iconColor: iconColor,
            trailing: EmptyView(),
            content: content
        )
    }

    @ViewBuilder
    private func settingsSectionCard<Trailing: View, Content: View>(
        title: String,
        subtitle: String? = nil,
        icon: String,
        iconColor: Color? = nil,
        trailing: Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let accent = iconColor ?? palette.primaryAccent
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(accent)
                    .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)

                    if let subtitle = subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                }

                Spacer()

                trailing
            }

            content()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .fill(palette.surfaceBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .stroke(palette.borderColor.opacity(0.35), lineWidth: 1.0)
        )
    }

    // MARK: - Custom Input Capsule
    @ViewBuilder
    private func customInputCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(tokens.hudPrimaryInk.opacity(0.05))
            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                    .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
            )
    }

    // MARK: - Card 1: AI Provider & Engine Configuration
    private var isHTTPModeSelected: Bool {
        switch state.selectedProvider {
        case .httpOpenAI, .httpAnthropic, .httpOllama:
            return true
        case .localCLI, .appleIntelligence:
            return false
        }
    }

    @ViewBuilder
    private var providerConfigurationCard: some View {
        settingsSectionCard(
            title: "ai.settings.providerConfigTitle".localized,
            subtitle: "ai.settings.providerConfigSubtitle".localized,
            icon: "cpu.fill",
            iconColor: palette.primaryAccent
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    primaryProviderModeButton(
                        title: "ai.settings.mode.httpAPI".localized,
                        icon: "network",
                        isSelected: isHTTPModeSelected
                    ) {
                        withAnimation(PurahMotionPolicy.tabSwitch) {
                            if !isHTTPModeSelected {
                                state.selectedProvider = .httpOpenAI
                            }
                        }
                    }

                    primaryProviderModeButton(
                        title: "ai.settings.mode.localCLI".localized,
                        icon: "terminal.fill",
                        isSelected: state.selectedProvider == .localCLI
                    ) {
                        withAnimation(PurahMotionPolicy.tabSwitch) {
                            state.selectedProvider = .localCLI
                        }
                    }

                    Button {
                        withAnimation(PurahMotionPolicy.tabSwitch) {
                            state.selectedProvider = .appleIntelligence
                        }
                    } label: {
                        let isSelected = state.selectedProvider == .appleIntelligence
                        HStack(spacing: 5) {
                            Image(systemName: "apple.intelligence")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(isSelected ? palette.secondaryAccent : tokens.hudSecondaryInk)
                            Text("ai.settings.mode.appleIntelligence".localized)
                                .font(tokens.bodyFont(size: 10, weight: .semibold))
                                .foregroundColor(isSelected ? palette.secondaryAccent : tokens.hudPrimaryInk)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .fill(isSelected ? palette.secondaryAccent.opacity(0.14) : tokens.hudPrimaryInk.opacity(0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .stroke(isSelected ? palette.secondaryAccent : palette.borderColor.opacity(0.2), lineWidth: isSelected ? 1.5 : 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Provider Detail Sub-Panel
                switch state.selectedProvider {
                case .appleIntelligence:
                    appleIntelligencePanel

                case .localCLI:
                    localCLIPanel

                case .httpOpenAI, .httpAnthropic, .httpOllama:
                    unifiedHTTPProfilesPanel
                }
            }
        }
    }

    @ViewBuilder
    private func primaryProviderModeButton(
        title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)

                Text(title)
                    .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                    .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudPrimaryInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                    .fill(isSelected ? palette.primaryAccent.opacity(0.14) : tokens.hudPrimaryInk.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                    .stroke(isSelected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: isSelected ? 1.5 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var modelRoutingCard: some View {
        settingsSectionCard(
            title: "ai.settings.routing.title".localized,
            subtitle: "ai.settings.routing.subtitle".localized,
            icon: "arrow.triangle.branch",
            iconColor: palette.secondaryAccent
        ) {
            VStack(alignment: .leading, spacing: 8) {
                routingSlotRow(
                    slot: .mainAssistant,
                    title: "ai.settings.routing.slot.main".localized,
                    subtitle: "ai.settings.routing.slot.mainDesc".localized
                )

                routingSlotRow(
                    slot: .fastWorkflow,
                    title: "ai.settings.routing.slot.fast".localized,
                    subtitle: "ai.settings.routing.slot.fastDesc".localized
                )

                routingSlotRow(
                    slot: .backgroundMemory,
                    title: "ai.settings.routing.slot.memory".localized,
                    subtitle: "ai.settings.routing.slot.memoryDesc".localized
                )
            }
        }
    }

    @ViewBuilder
    private func routingSlotRow(
        slot: AIExecutionSlot,
        title: String,
        subtitle: String
    ) -> some View {
        let selection = state.routeSelection(for: slot)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: slot.systemIcon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(palette.secondaryAccent)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(subtitle)
                        .font(tokens.bodyFont(size: 9))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 6)

                if slot == .mainAssistant {
                    Text(mainSlotSummaryLabel)
                        .font(tokens.monoFont(size: 9, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 180, alignment: .trailing)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(palette.primaryAccent.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(palette.primaryAccent.opacity(0.3), lineWidth: 0.7)
                        )
                } else {
                    PurahDropdown(
                        entries: slotDropdownEntries(for: slot, current: selection),
                        presentation: .popover(),
                        panelWidth: 250
                    ) {
                        HStack(spacing: 4) {
                            Text(slotSelectionLabel(selection, for: slot))
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 160, alignment: .leading)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7, weight: .semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(tokens.hudPrimaryInk.opacity(0.06))
                        .cornerRadius(controlRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                        )
                        .foregroundColor(tokens.hudPrimaryInk)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ai.settings.routing.selectHelp".localized)
                    .accessibilityLabel(title)
                }
            }

            if slot != .mainAssistant,
               case .httpProfile(let profileId, let modelOverride) = selection {
                HStack(spacing: 6) {
                    Spacer().frame(width: 24)
                    customInputCapsule {
                        TextField(
                            "ai.settings.routing.modelOverridePlaceholder".localized,
                            text: Binding(
                                get: { modelOverride ?? "" },
                                set: { raw in
                                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                                    state.setRouteSelection(
                                        .httpProfile(profileId: profileId, modelOverride: trimmed.isEmpty ? nil : trimmed),
                                        for: slot
                                    )
                                }
                            )
                        )
                        .textFieldStyle(.plain)
                        .font(tokens.monoFont(size: 10))
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.hudPrimaryInk.opacity(0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: 0.7)
        )
    }

    private var mainSlotSummaryLabel: String {
        let snap = state.currentSettingsSnapshot
        if let profileName = snap.profileName, !profileName.isEmpty {
            if let model = snap.model, !model.isEmpty {
                return "\(profileName) · \(model)"
            }
            return profileName
        }
        if snap.provider == .localCLI {
            return "CLI · \(snap.cli.rawValue)"
        }
        return snap.provider.shortTitle
    }

    private func slotSelectionLabel(_ selection: AISlotRouteSelection, for slot: AIExecutionSlot) -> String {
        switch selection {
        case .followMain:
            return "ai.settings.routing.followMain".localized
        case .disabled:
            return slot == .backgroundMemory
                ? "ai.settings.routing.disabled".localized
                : "ai.settings.routing.followMain".localized
        case .httpProfile(let profileId, let override):
            let name = state.httpProviderProfiles.first(where: { $0.id == profileId })?.name ?? profileId
            if let override, !override.isEmpty {
                return "\(name) · \(override)"
            }
            return name
        case .localCLI:
            return "ai.settings.mode.localCLI".localized
        case .appleIntelligence:
            return "ai.settings.mode.appleIntelligence".localized
        }
    }

    private func slotDropdownEntries(
        for slot: AIExecutionSlot,
        current: AISlotRouteSelection
    ) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "follow-main",
                title: "ai.settings.routing.followMain".localized,
                systemImage: "arrow.turn.down.right",
                isSelected: current == .followMain,
                action: { state.setRouteSelection(.followMain, for: slot) }
            )),
            .separator("slot-http-profiles")
        ]

        for profile in state.httpProviderProfiles {
            let isSelected: Bool = {
                if case .httpProfile(let id, _) = current { return id == profile.id }
                return false
            }()
            let existingOverride: String? = {
                if case .httpProfile(let id, let ov) = current, id == profile.id { return ov }
                return nil
            }()
            let isLoopback = AIProviderCapabilities.isLoopbackURL(profile.baseURL)
            entries.append(.item(PurahDropdownItem(
                id: "slot-profile-\(profile.id)",
                title: "\(profile.name) · \(profile.model)",
                systemImage: isLoopback ? "desktopcomputer" : profile.protocolKind.providerKind.systemIcon,
                isSelected: isSelected,
                action: {
                    state.setRouteSelection(
                        .httpProfile(profileId: profile.id, modelOverride: existingOverride),
                        for: slot
                    )
                }
            )))
        }

        entries.append(.separator("slot-other"))
        if slot == .fastWorkflow {
            entries.append(.item(PurahDropdownItem(
                id: "slot-local-cli",
                title: "ai.settings.mode.localCLI".localized,
                systemImage: "terminal.fill",
                isSelected: current == .localCLI,
                action: { state.setRouteSelection(.localCLI, for: slot) }
            )))
        }
        entries.append(.item(PurahDropdownItem(
            id: "slot-apple-intelligence",
            title: "ai.settings.mode.appleIntelligence".localized,
            systemImage: "apple.intelligence",
            isSelected: current == .appleIntelligence,
            action: { state.setRouteSelection(.appleIntelligence, for: slot) }
        )))
        if slot == .backgroundMemory {
            entries.append(.item(PurahDropdownItem(
                id: "slot-disabled",
                title: "ai.settings.routing.disabled".localized,
                systemImage: "nosign",
                isSelected: current == .disabled,
                action: { state.setRouteSelection(.disabled, for: slot) }
            )))
        }
        return entries
    }

    // MARK: - Apple Intelligence Panel
    @ViewBuilder
    private var appleIntelligencePanel: some View {
        let status = AIAssistantService.shared.checkAppleIntelligenceStatus()
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "apple.intelligence")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(status.isAvailable ? palette.secondaryAccent : tokens.warningAccent)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("ai.settings.appleOnDevice".localized)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if status.isAvailable {
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(tokens.successAccent)
                                    .frame(width: 5, height: 5)
                                Text("ai.settings.available".localized)
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(tokens.successAccent)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(tokens.successAccent.opacity(0.12))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius)).stroke(tokens.successAccent.opacity(0.3), lineWidth: 0.6))
                        } else {
                            HStack(spacing: 3) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 8))
                                    .foregroundColor(tokens.warningAccent)
                                Text("ai.settings.unavailableOnThisMac".localized)
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(tokens.warningAccent)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(tokens.warningAccent.opacity(0.12))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius)).stroke(tokens.warningAccent.opacity(0.3), lineWidth: 0.6))
                        }
                    }
                    Text("ai.settings.appleBlurb".localized)
                        .font(.system(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk)
                    Text("ai.welcome.appleLeanHint".localized)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(palette.secondaryAccent.opacity(0.9))
                }
                Spacer()
            }

            if case .unavailable = status {
                let kind = state.aiService.appleIntelligenceUnavailabilityKind() ?? .other
                let localizedReason: String = {
                    switch kind {
                    case .notEnabled: return "ai.apple.unavailable.notEnabled".localized
                    case .modelNotReady: return "ai.apple.unavailable.modelNotReady".localized
                    case .notEligible: return "ai.apple.unavailable.notEligible".localized
                    case .requiresNewerOS: return "ai.apple.unavailable.requiresNewerOS".localized
                    case .other: return "ai.apple.unavailable.other".localized
                    }
                }()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.warningAccent)
                            .padding(.top, 1)
                        Text(localizedReason)
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                    if kind == .notEnabled || kind == .requiresNewerOS {
                        Button {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "gearshape")
                                    .font(.system(size: 9))
                                Text("ai.settings.openSystemSettings".localized)
                                    .font(.system(size: 9.5, weight: .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(tokens.warningAccent.opacity(0.15))
                            .foregroundColor(tokens.warningAccent)
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius)).stroke(tokens.warningAccent.opacity(0.3), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.warningAccent.opacity(0.06))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
            }

            HStack(spacing: 5) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 9))
                    .foregroundColor(palette.secondaryAccent)
                Text("ai.settings.customPromptNote".localized)
                    .font(.system(size: 9))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
        }
        .padding(10)
        .background(palette.secondaryAccent.opacity(0.08))
        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius)).stroke(palette.secondaryAccent.opacity(0.2), lineWidth: 0.8))
    }

    // MARK: - Execution Permission Policy Picker
    @ViewBuilder
    private var executionPermissionModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("ai.settings.permissionMode".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 110, alignment: .leading)

                HStack(spacing: 5) {
                    ForEach(AIExecutionPermissionMode.allCases) { mode in
                        let isSelected = state.executionPermissionMode == mode
                        Button {
                            withAnimation(PurahMotionPolicy.tabSwitch) {
                                state.executionPermissionMode = mode
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode.systemIcon)
                                    .font(.system(size: 9, weight: .semibold))
                                Text(permissionModeTitle(mode))
                                    .font(.system(size: 9.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .background(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .fill(isSelected ? palette.primaryAccent.opacity(0.15) : tokens.hudPrimaryInk.opacity(0.03))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .stroke(isSelected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: isSelected ? 1.2 : 0.8)
                            )
                            .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text(permissionModeSummary(state.executionPermissionMode))
                .font(.system(size: 9))
                .foregroundColor(tokens.hudSecondaryInk)
                .padding(.leading, 118)
        }
    }

    private func permissionModeTitle(_ mode: AIExecutionPermissionMode) -> String {
        switch mode {
        case .smartAuto: return "ai.settings.permissionMode.smartAuto".localized
        case .confirmAll: return "ai.settings.permissionMode.confirmAll".localized
        case .fullAuto: return "ai.settings.permissionMode.fullAuto".localized
        }
    }

    private func permissionModeSummary(_ mode: AIExecutionPermissionMode) -> String {
        switch mode {
        case .smartAuto: return "ai.settings.permissionMode.smartAutoDesc".localized
        case .confirmAll: return "ai.settings.permissionMode.confirmAllDesc".localized
        case .fullAuto: return "ai.settings.permissionMode.fullAutoDesc".localized
        }
    }

    // MARK: - Local CLI Panel
    @ViewBuilder
    private var localCLIPanel: some View {
        let orderedCLIs: [AICLIExecutable] = [.pi, .claude, .codex, .custom]
        VStack(alignment: .leading, spacing: 10) {
            // Horizontal 4-Pill CLI Selector (Pi first as primary personal agent)
            HStack(spacing: 6) {
                ForEach(orderedCLIs) { cli in
                    let isSelected = state.selectedCLI == cli
                    Button {
                        withAnimation(PurahMotionPolicy.tabSwitch) {
                            state.selectedCLI = cli
                        }
                        if cli == .custom {
                            // Arriving at the custom pill with a path already
                            // set is the same request as typing one.
                            scheduleTemplateInference()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: cli == .custom ? "gearshape.fill" : "terminal.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text(cli.displayName)
                                .font(.system(size: 10, weight: isSelected ? .bold : .medium, design: .rounded))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(isSelected ? palette.primaryAccent.opacity(0.15) : tokens.hudPrimaryInk.opacity(0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .stroke(isSelected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: isSelected ? 1.2 : 0.8)
                        )
                        .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }

            executionPermissionModeSection

            // Honesty about the gate: Pi (via `-e` guard) and Claude (via HTTP hook)
            // route approval prompts to Purah's banner; Codex uses sandbox flags and
            // Custom templates run without an interactive approval channel.
            if (state.selectedCLI != .pi && state.selectedCLI != .claude)
                || state.hasCustomCLIHarnessOverride {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.shield")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(tokens.warningAccent)
                    Text("ai.cli.noPermissionGate".localized)
                        .font(.system(size: 9))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.warningAccent.opacity(0.08))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
            }
            HStack(spacing: 8) {
                Text("ai.settings.executablePath".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 110, alignment: .leading)

                customInputCapsule {
                    TextField("Path override or custom binary", text: cliPathBinding)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        // The path is the strongest hint available: the binary's
                        // name, then its own --help, decide how it is called.
                        .onChange(of: state.customCLIPath) { _, _ in
                            if isCustomCLI {
                                scheduleTemplateInference()
                            }
                        }
                }

                Button {
                    browseForExecutable()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 9))
                        Text("ai.settings.browse".localized)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(tokens.hudPrimaryInk.opacity(0.06))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.tactile)
                .help("help.browseExecutable".localized)
                .accessibilityLabel("help.browseExecutable".localized)
            }

            // Invocation Row
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("ai.settings.argumentsTemplate".localized)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 110, alignment: .leading)

                    customInputCapsule {
                        TextField("e.g. {prompt} or run {prompt}", text: cliArgumentsBinding)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                    }

                    Button {
                        inferTemplatesFromHelp()
                    } label: {
                        HStack(spacing: 4) {
                            if isInferringTemplates {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.7)
                                    .frame(width: 9, height: 9)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            Text((isInferringTemplates ? "ai.cli.probingHelp" : "ai.cli.probeHelp").localized)
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.primaryAccent.opacity(0.10))
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                .stroke(palette.primaryAccent.opacity(0.45), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.tactile)
                    .disabled(isInferringTemplates)
                    .help("ai.cli.probeHelpTooltip".localized)
                    .accessibilityLabel("ai.cli.probeHelp".localized)

                    if !isCustomCLI && state.hasCustomCLIHarnessOverride {
                        Button {
                            state.resetCurrentCLIHarness()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 9))
                                Text("ai.settings.resetHarness".localized)
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(tokens.hudPrimaryInk.opacity(0.06))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                    .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.tactile)
                        .help("help.resetCLIHarness".localized)
                        .accessibilityLabel("ai.settings.resetHarness".localized)
                    }
                }

                if let notice = inferTemplateNotice {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 9))
                        Text(notice)
                            .font(.system(size: 9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.leading, 118)
                }

                if isCustomCLI, inferredTemplates.count > 1 {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("ai.inferTemplate.fromHelp".localized)
                            .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                            .foregroundColor(tokens.hudSecondaryInk)
                        LazyVGrid(
                            columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                            spacing: 5
                        ) {
                            ForEach(inferredTemplates) { candidate in
                                inferredTemplatePill(candidate)
                            }
                        }
                    }
                    .padding(.leading, 118)
                }

                if let contract = state.discoveredCLIContract, !contract.summaryBadges.isEmpty {
                    cliDiscoveredContractRow(contract)
                        .padding(.leading, 118)
                }
            }

            // Optional CLI Model Override Row (passed via `--model`)
            HStack(spacing: 8) {
                Text("ai.settings.cliModel".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 110, alignment: .leading)

                customInputCapsule {
                    TextField("default (e.g. sonnet, o3-mini)", text: $state.cliModel)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                }
            }

            // Status Pill Footer
            let resolvedPath = resolvedCLIPath
            let isFound = resolvedPath != nil
            HStack(spacing: 6) {
                Image(systemName: isFound ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(isFound ? tokens.successAccent : tokens.warningAccent)

                Text(resolvedPath ?? "Executable binary not found in search paths")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(isFound ? tokens.hudPrimaryInk : tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Text(isFound ? "RESOLVED" : "NOT FOUND")
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background((isFound ? tokens.successAccent : tokens.warningAccent).opacity(0.18))
                    .foregroundColor(isFound ? tokens.successAccent : tokens.warningAccent)
                    .cornerRadius(3)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((isFound ? tokens.successAccent : tokens.warningAccent).opacity(0.10))
            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
            .overlay(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                    .stroke((isFound ? tokens.successAccent : tokens.warningAccent).opacity(0.25), lineWidth: 0.8)
            )
        }
    }

    @ViewBuilder
    private func cliDiscoveredContractRow(_ contract: CLIDiscoveredContract) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        VStack(alignment: .leading, spacing: 4) {
            Text("ai.cli.discoveredTitle".localized)
                .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(contract.summaryBadges, id: \.self) { badgeId in
                        let meta = cliCapabilityBadgeMeta(for: badgeId)
                        HStack(spacing: 3) {
                            Image(systemName: meta.icon)
                                .font(.system(size: 8, weight: .semibold))
                            Text(meta.label)
                                .font(tokens.monoFont(size: 8.5, weight: .bold))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(meta.accent.opacity(0.14))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(meta.accent.opacity(0.35), lineWidth: 0.7)
                        )
                        .foregroundColor(meta.accent)
                    }
                }
            }
        }
    }

    private func cliCapabilityBadgeMeta(for id: String) -> (icon: String, label: String, accent: Color) {
        switch id {
        case "json-stream":
            return ("curlybraces", "ai.cli.cap.jsonStream".localized, palette.primaryAccent)
        case "session":
            return ("arrow.trianglehead.clockwise", "ai.cli.cap.sessionResume".localized, palette.secondaryAccent)
        case "file":
            return ("paperclip", "ai.cli.cap.fileAttach".localized, palette.primaryAccent)
        case "model":
            return ("cpu", "ai.cli.cap.modelFlag".localized, palette.secondaryAccent)
        case "mcp":
            return ("puzzlepiece.extension.fill", "ai.cli.cap.mcp".localized, palette.primaryAccent)
        case "acp":
            return ("bolt.horizontal.circle", "ai.cli.cap.acp".localized, tokens.successAccent)
        default:
            return ("checkmark.circle", id, palette.primaryAccent)
        }
    }

    @ViewBuilder
    private var unifiedHTTPProfilesPanel: some View {
        let activeProtocol: AIHTTPProviderProtocol = state.selectedProvider == .httpAnthropic
            ? .anthropic
            : .openAICompatible
        let activeProfile = state.activeHTTPProfile(for: activeProtocol)
        let isLoopback = AIProviderCapabilities.isLoopbackURL(activeProfile.baseURL)
        let urlPlaceholder = activeProtocol == .anthropic
            ? "https://api.anthropic.com/v1"
            : "https://api.openai.com/v1"
        let keyPlaceholder = activeProtocol == .anthropic
            ? "sk-ant-..."
            : (isLoopback ? "ai.settings.apiKeyOptionalLoopback".localized : "sk-...")
        let canDeleteActive = state.profiles(for: activeProtocol).count > 1 && !activeProfile.isDefault

        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("ai.settings.profiles".localized)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 90, alignment: .leading)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(state.httpProviderProfiles) { profile in
                                let targetProvider = profile.protocolKind.providerKind
                                let isSelected = state.selectedProvider == targetProvider && profile.id == activeProfile.id
                                let profileLoopback = AIProviderCapabilities.isLoopbackURL(profile.baseURL)
                                Button {
                                    withAnimation(PurahMotionPolicy.tabSwitch) {
                                        state.selectHTTPProfile(profile.id, for: profile.protocolKind)
                                        state.selectedProvider = targetProvider
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: profileLoopback ? "desktopcomputer" : targetProvider.systemIcon)
                                            .font(.system(size: 8, weight: .semibold))
                                        Text(profile.name)
                                            .font(.system(size: 9.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .fill(isSelected ? palette.primaryAccent.opacity(0.16) : tokens.hudPrimaryInk.opacity(0.04))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .stroke(isSelected ? palette.primaryAccent : palette.borderColor.opacity(0.25), lineWidth: isSelected ? 1.1 : 0.7)
                                    )
                                    .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudPrimaryInk)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if canDeleteActive {
                        Button {
                            state.deleteHTTPProfile(id: activeProfile.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 9))
                                .foregroundColor(tokens.dangerAccent)
                                .frame(width: 22, height: 22)
                                .background(tokens.dangerAccent.opacity(0.10))
                                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        }
                        .buttonStyle(.plain)
                        .help("ai.settings.deleteProfile".localized)
                        .accessibilityLabel("ai.settings.deleteProfile".localized)
                    }
                }

                SettingsPillFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                    httpPresetAddButton(title: "ai.settings.preset.localOllama".localized) {
                        state.addHTTPProfile(.localOllamaPreset())
                        state.selectedProvider = .httpOpenAI
                    }
                    httpPresetAddButton(title: "+ OpenRouter") {
                        state.addHTTPProfile(.openRouterPreset())
                        state.selectedProvider = .httpOpenAI
                    }
                    httpPresetAddButton(title: "+ DeepSeek") {
                        state.addHTTPProfile(.deepSeekPreset())
                        state.selectedProvider = .httpOpenAI
                    }
                    httpPresetAddButton(title: "+ " + "ai.settings.addProfile".localized) {
                        state.addHTTPProfile(AIHTTPProviderProfile(
                            name: "Custom OpenAI",
                            protocolKind: .openAICompatible,
                            baseURL: "https://api.openai.com/v1",
                            model: "gpt-4o-mini"
                        ))
                        state.selectedProvider = .httpOpenAI
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 98)
            }

            HStack(spacing: 8) {
                Text("ai.settings.profileName".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 90, alignment: .leading)

                customInputCapsule {
                    TextField("Profile Name", text: Binding(
                        get: { activeProfile.name },
                        set: { newName in
                            var updated = activeProfile
                            updated.name = newName
                            state.updateHTTPProfile(updated)
                        }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                }
            }

            HStack(spacing: 8) {
                Text("ai.settings.baseURL".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 90, alignment: .leading)

                customInputCapsule {
                    TextField(urlPlaceholder, text: Binding(
                        get: { activeProfile.baseURL },
                        set: { newURL in
                            var updated = activeProfile
                            updated.baseURL = newURL
                            state.updateHTTPProfile(updated)
                        }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                }
            }

            HStack(spacing: 8) {
                Text("ai.settings.apiKey".localized)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 90, alignment: .leading)

                customInputCapsule {
                    SecureField(keyPlaceholder, text: Binding(
                        get: { state.apiKey(for: activeProfile) },
                        set: { state.setAPIKey($0, for: activeProfile) }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                }
            }

            secretSourcesHint(forKey: activeProfile.secretKey)

            modelSelectorRow(
                title: "Model ID",
                text: Binding(
                    get: { activeProfile.model },
                    set: { newModel in
                        var updated = activeProfile
                        updated.model = newModel
                        state.updateHTTPProfile(updated)
                    }
                ),
                provider: activeProtocol.providerKind
            )

            executionPermissionModeSection
        }
    }

    @ViewBuilder
    private func httpPresetAddButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(palette.primaryAccent.opacity(0.10))
                .foregroundColor(palette.primaryAccent)
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                        .stroke(palette.primaryAccent.opacity(0.28), lineWidth: 0.7)
                )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Tells the user where a key can live besides this field. Keys saved here
    /// go to `~/Library/Application Support/Purah/secrets.json` (owner-only,
    /// never exported with a config backup); the environment wins if set, so a
    /// shell profile or a secrets manager can supply the value with no copy on
    /// disk at all.
    @ViewBuilder
    private func secretSourcesHint(forKey key: String) -> some View {
        let environmentName = FileSecretStore.environmentName(forKey: key)
        let isOverridden = ProcessInfo.processInfo.environment[environmentName]?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let path = FileSecretStore.defaultFileURL().path
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")

        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: "ai.settings.secretStoredIn".localized, path))
            // "Overridden by" is only true when the variable exists. Printed
            // unconditionally it read as "the key in this field is ignored",
            // which is the opposite of what the field does.
            Text(String(
                format: (isOverridden ? "ai.settings.secretOverridden" : "ai.settings.secretOverrideAvailable").localized,
                environmentName
            ))
            .textSelection(.enabled)
        }
        .font(.system(size: 9.5))
        .foregroundColor(tokens.hudSecondaryInk)
        .padding(.leading, 98)
    }

    // MARK: - Inferred Template Probe

    /// A template that came out of `<custom CLI> --help`. The help line it came
    /// from is the tooltip, so the suggestion can be checked before it is used.
    @ViewBuilder
    private func inferredTemplatePill(_ candidate: CLITemplateCandidate) -> some View {
        let isSelected = state.customCLIArguments == candidate.template
        Button {
            state.setCustomCLIArguments(candidate.template, inferred: false)
            inferTemplateNotice = nil
        } label: {
            Text(candidate.template)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                        .fill(isSelected ? palette.primaryAccent.opacity(0.12) : tokens.hudPrimaryInk.opacity(0.035))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                        .stroke(isSelected ? palette.primaryAccent.opacity(0.6) : palette.borderColor.opacity(0.2), lineWidth: 0.8)
                )
                .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudPrimaryInk)
        }
        .buttonStyle(.plain)
        .help(candidate.reason)
        .accessibilityLabel(candidate.template)
    }

    private func inferTemplatesFromHelp() {
        guard !isInferringTemplates else { return }
        inferredTemplates = []
        inferTemplateNotice = nil

        guard let path = AIAssistantService.shared.resolveCLIPath(
            for: state.selectedCLI,
            customPath: state.customCLIPath
        ) else {
            inferTemplateNotice = "ai.inferTemplate.notFound".localized
            return
        }

        isInferringTemplates = true
        Task {
            let result = await CLITemplateProbe.probeCapabilities(executablePath: path)
            isInferringTemplates = false
            inferredTemplates = result.inference.candidates
            state.discoveredCLIContract = result.contract
            if isCustomCLI {
                let current = state.customCLIArguments.trimmingCharacters(in: .whitespacesAndNewlines)
                if (current.isEmpty || current == "{prompt}" || state.customCLIArgumentsAreInferred),
                   let best = result.inference.candidates.first {
                    state.setCustomCLIArguments(best.template, inferred: true, contract: result.contract)
                }
            }
            if result.inference.didTimeOut {
                inferTemplateNotice = "ai.inferTemplate.timeout".localized
            } else if result.inference.candidates.count <= 1 && result.contract.summaryBadges.isEmpty {
                inferTemplateNotice = "ai.inferTemplate.none".localized
            }
        }
    }

    private func scheduleTemplateInference() {
        autoInferTask?.cancel()
        let typed = state.customCLIPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }

        autoInferTask = Task {
            // Typing a path letter by letter would otherwise launch a process
            // per keystroke; the pause is what makes this a single probe.
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }

            let path = (typed as NSString).expandingTildeInPath
            guard FileManager.default.isExecutableFile(atPath: path) else { return }

            let result = await CLITemplateProbe.probeCapabilities(executablePath: path)
            guard !Task.isCancelled, let best = result.inference.candidates.first else { return }

            inferredTemplates = result.inference.candidates
            inferTemplateNotice = nil
            state.discoveredCLIContract = result.contract
            let current = state.customCLIArguments.trimmingCharacters(in: .whitespacesAndNewlines)
            if current.isEmpty || current == "{prompt}" || state.customCLIArgumentsAreInferred {
                state.setCustomCLIArguments(best.template, inferred: true, contract: result.contract)
                inferTemplateNotice = String(format: "ai.inferTemplate.detected".localized, best.template)
            }
        }
    }

    // MARK: - Model Selector Row
    @ViewBuilder
    private func modelSelectorRow(title: String, text: Binding<String>, provider: AIProviderKind) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 90, alignment: .leading)

                customInputCapsule {
                    TextField("Model identifier", text: text)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                }

                PurahDropdown(
                    entries: state.availableModels(for: provider).map { modelId in
                        .item(PurahDropdownItem(
                            id: modelId,
                            title: modelId,
                            isSelected: text.wrappedValue == modelId,
                            showsCheckmark: false,
                            action: { text.wrappedValue = modelId }
                        ))
                    },
                    presentation: .popover(),
                    panelWidth: 240
                ) {
                    HStack(spacing: 3) {
                        Text("ai.settings.models".localized)
                            .font(.system(size: 10, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(tokens.hudPrimaryInk.opacity(0.06))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                    )
                    .foregroundColor(tokens.hudPrimaryInk)
                }
                .fixedSize(horizontal: true, vertical: false)
                .help("help.selectModel".localized)
                .accessibilityLabel("help.selectModel".localized)

                Button {
                    Task {
                        await state.fetchModelsForCurrentProvider()
                    }
                } label: {
                    HStack(spacing: 3) {
                        if state.isFetchingModels {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 9))
                        }
                        Text("ai.settings.fetch".localized)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(palette.primaryAccent.opacity(0.12))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(palette.primaryAccent.opacity(0.3), lineWidth: 0.8)
                    )
                    .foregroundColor(palette.primaryAccent)
                }
                .buttonStyle(.tactile)
                .help("help.fetchModels".localized)
                .accessibilityLabel("help.fetchModels".localized)
                .disabled(state.isFetchingModels)
            }

            if let statusMsg = state.fetchModelsStatusMessage {
                HStack(spacing: 4) {
                    Image(systemName: statusMsg.hasPrefix("Failed") ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 8.5))
                        .foregroundColor(statusMsg.hasPrefix("Failed") ? tokens.warningAccent : tokens.successAccent)
                    Text(statusMsg)
                        .font(.system(size: 9))
                        .foregroundColor(statusMsg.hasPrefix("Failed") ? tokens.warningAccent : tokens.hudSecondaryInk)
                }
                .padding(.leading, 98)
            }
        }
    }

    // MARK: - Card 2: Rail Mode & Role Prompts Manager
    @ViewBuilder
    private var rolesAndPromptsCard: some View {
        settingsSectionCard(
            title: "Rail Mode & Role Prompts",
            subtitle: "Configure in-rail quick actions and customizable system roles",
            icon: "wand.and.stars",
            iconColor: palette.primaryAccent
        ) {
            VStack(alignment: .leading, spacing: 12) {
                let isStacked = store.isInSharedMajorPod(podId: "ai")

                if !isStacked && state.isDecomposed {
                    VStack(alignment: .leading, spacing: 6) {
                        PurahThemedSliderRow(
                            title: "ai.settings.maxVisibleRoles".localized,
                            subtitle: "ai.settings.maxVisibleRolesHint".localized,
                            value: Binding(
                                get: { Double(state.maxRailRoles) },
                                set: {
                                    state.maxRailRoles = Int($0)
                                    state.save()
                                    store.aiMaxRailRoles = Int($0)
                                    store.savePersistentState()
                                    store.invalidateLayoutCache()
                                    store.onWindowsRebuildNeeded?()
                                    store.ensurePodFitsDecomposedChips(podId: "ai")
                                }
                            ),
                            range: 2.0...6.0,
                            step: 1.0,
                            valueBadgeText: String(format: "ai.settings.rolesCount".localized, state.maxRailRoles)
                        )

                        let hiddenRoles = max(state.enabledRoles.count - state.maxRailRoles, 0)
                        if hiddenRoles > 0 {
                            HStack(spacing: 5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9))
                                Text(String(format: "ai.settings.hiddenRoles".localized, hiddenRoles))
                                    .font(tokens.bodyFont(size: 9.5, weight: .medium))
                            }
                            .foregroundColor(tokens.warningAccent)
                        }
                    }
                    .padding(10)
                    .purahRecessedWell(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                }

                // Header for AI Roles & System Prompts
                HStack {
                    HStack(spacing: 6) {
                        Text("ai.settings.aiRoles".localized)
                            .font(.system(size: 11, weight: .bold, design: .rounded))

                        Text(String(format: "ai.settings.activeCount".localized, state.enabledRoles.count))
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(palette.primaryAccent.opacity(0.14))
                            .foregroundColor(palette.primaryAccent)
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    }

                    Spacer()

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isAddingRole.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: isAddingRole ? "minus" : "plus")
                                .font(.system(size: 8.5, weight: .bold))
                            Text(isAddingRole ? "Cancel" : "Add Custom Role")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(palette.primaryAccent.opacity(0.14))
                        .foregroundColor(palette.primaryAccent)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                .stroke(palette.primaryAccent.opacity(0.3), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.tactile)
                }

                // New Role Form
                if isAddingRole {
                    newRoleCard
                }

                // Role List
                VStack(spacing: 6) {
                    ForEach(state.rolePresets) { role in
                        roleRowView(role: role)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func roleRowView(role: AIRolePreset) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Toggle("", isOn: Binding(
                    get: { role.isEnabled },
                    set: { isChecked in
                        // Rail slot admission: enabling beyond the on-rail
                        // capacity is rejected (the toggle springs back).
                        if isChecked && !store.canEnableSubItem(for: "ai") { return }
                        var updated = role
                        updated.isEnabled = isChecked
                        state.updateRole(updated)
                        // Each enabled role is a chip on the rail; the pod has
                        // to be tall enough for the new one.
                        if isChecked { store.ensurePodFitsDecomposedChips(podId: "ai") }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.checkbox)
                // The row's heading is a plain Text, not the Toggle's own label,
                // so the checkbox needs the name of the role it enables.
                .accessibilityLabel(role.title)

                Image(systemName: role.systemIcon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(palette.primaryAccent)
                    .frame(width: 16)

                Text(role.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(role.isBuiltIn ? "BUILT-IN" : "CUSTOM")
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(tokens.hudSecondaryInk.opacity(0.12))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .cornerRadius(3)

                if role.isTransform {
                    Text("ai.settings.transform".localized)
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(palette.secondaryAccent.opacity(0.18))
                        .foregroundColor(palette.secondaryAccent)
                        .cornerRadius(3)
                }

                Spacer(minLength: 4)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if expandedRoleId == role.id {
                            expandedRoleId = nil
                        } else {
                            expandedRoleId = role.id
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(expandedRoleId == role.id ? "Hide ▴" : "Prompt ▾")
                            .font(.system(size: 9.5, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(tokens.hudPrimaryInk.opacity(0.05))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(palette.borderColor.opacity(0.25), lineWidth: 0.6)
                    )
                    .foregroundColor(tokens.hudSecondaryInk)
                }
                .buttonStyle(.plain)

                if role.isBuiltIn {
                    Button {
                        state.resetBuiltInRolePrompt(id: role.id)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.tactile)
                    .help("help.resetPrompt".localized)
                    .accessibilityLabel("help.resetPrompt".localized)
                } else {
                    Button {
                        state.deleteRole(id: role.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 9))
                            .foregroundColor(tokens.dangerAccent)
                    }
                    .buttonStyle(.tactile)
                    .help("help.deleteCustomRole".localized)
                    .accessibilityLabel("help.deleteCustomRole".localized)
                }
            }

            // Expanded Editor
            if expandedRoleId == role.id {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Text("ai.settings.titleField".localized)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                            customInputCapsule {
                                TextField("Title", text: Binding(
                                    get: { role.title },
                                    set: { var u = role; u.title = $0; state.updateRole(u) }
                                ))
                                .textFieldStyle(.plain)
                                .font(.system(size: 10))
                            }
                        }

                        HStack(spacing: 4) {
                            Text("ai.settings.iconField".localized)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                            customInputCapsule {
                                TextField("SF Symbol", text: Binding(
                                    get: { role.systemIcon },
                                    set: { var u = role; u.systemIcon = $0; state.updateRole(u) }
                                ))
                                .textFieldStyle(.plain)
                                .font(.system(size: 10))
                            }
                            .frame(width: 90)
                        }

                        HStack(spacing: 5) {
                            Text("ai.settings.transformLabel".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                            PurahThemedToggle(
                                isOn: Binding(
                                    get: { role.isTransform },
                                    set: { var u = role; u.isTransform = $0; state.updateRole(u) }
                                ),
                                accentColor: tokens.primaryAccent,
                                accessibilityLabel: "ai.settings.transformLabel".localized,
                                helpText: "ai.settings.transformHelp".localized
                            )
                        }
                    }

                    Text("ai.settings.systemPromptLabel".localized)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)

                    TextEditor(text: Binding(
                        get: { role.systemPrompt },
                        set: { var u = role; u.systemPrompt = $0; state.updateRole(u) }
                    ))
                    .font(.system(size: 9.5, design: .monospaced))
                    .frame(minHeight: 80, maxHeight: 150)
                    .padding(6)
                    .background(tokens.hudPrimaryInk.opacity(0.04))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(palette.borderColor.opacity(0.25), lineWidth: 0.8)
                    )
                }
                .padding(8)
                .background(tokens.hudPrimaryInk.opacity(0.025))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
            }
        }
        .padding(8)
        .background(tokens.hudPrimaryInk.opacity(0.03))
        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                .stroke(palette.borderColor.opacity(0.2), lineWidth: 0.8)
        )
    }

    // MARK: - New Role Card
    @ViewBuilder
    private var newRoleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ai.settings.createCustomRole".localized)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))

            HStack(spacing: 8) {
                customInputCapsule {
                    TextField("Role Title (e.g. Code Review)", text: $newRoleTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5))
                }

                customInputCapsule {
                    TextField("Icon (e.g. hammer.fill)", text: $newRoleIcon)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5))
                }
                .frame(width: 120)

                HStack(spacing: 5) {
                    Text("ai.settings.transformLabel".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                    PurahThemedToggle(
                        isOn: $newRoleIsTransform,
                        accentColor: tokens.primaryAccent,
                        accessibilityLabel: "ai.settings.transformLabel".localized,
                        helpText: "ai.settings.transformHelp".localized
                    )
                }
            }

            Text("ai.settings.systemPromptLabel".localized)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)

            TextEditor(text: $newRolePrompt)
                .font(.system(size: 9.5, design: .monospaced))
                .frame(minHeight: 70, maxHeight: 120)
                .padding(6)
                .background(tokens.hudPrimaryInk.opacity(0.04))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                        .stroke(palette.borderColor.opacity(0.25), lineWidth: 0.8)
                )

            HStack {
                Spacer()

                Button("Cancel") {
                    isAddingRole = false
                    newRoleTitle = ""
                    newRolePrompt = ""
                }
                .buttonStyle(.tactile)
                .font(.system(size: 10))

                Button("Add Role") {
                    guard !newRoleTitle.isEmpty && !newRolePrompt.isEmpty else { return }
                    state.addCustomRole(
                        title: newRoleTitle,
                        systemIcon: newRoleIcon.isEmpty ? "sparkles" : newRoleIcon,
                        systemPrompt: newRolePrompt,
                        isTransform: newRoleIsTransform
                    )
                    newRoleTitle = ""
                    newRolePrompt = ""
                    newRoleIcon = "sparkles"
                    newRoleIsTransform = false
                    isAddingRole = false
                }
                .buttonStyle(.tactile)
                .font(.system(size: 10))
                .disabled(newRoleTitle.isEmpty || newRolePrompt.isEmpty)
            }
        }
        .padding(10)
        .background(palette.primaryAccent.opacity(0.06))
        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                .stroke(palette.primaryAccent.opacity(0.25), lineWidth: 0.8)
        )
    }

    // MARK: - Card 3: Skills & Model Context Protocol
    @ViewBuilder
    private var skillsAndMCPServersCard: some View {
        PurahPluginSettingsCard(
            title: "ai.skills.card.title".localized,
            subtitle: "ai.skills.card.subtitle".localized,
            icon: "puzzlepiece.extension.fill",
            iconColor: palette.primaryAccent
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // 1. Built-in Local Skills Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("ai.skills.builtin.title".localized)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("ai.skills.builtin.fileRead.title".localized)
                                    .font(.system(size: 10.5, weight: .medium))
                                Text("ai.skills.builtin.fileRead.desc".localized)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                            PurahThemedToggle(
                                isOn: $state.skillConfig.enableFileReadSkill,
                                accentColor: tokens.primaryAccent,
                                accessibilityLabel: PurahA11y.rowLabel(
                                    "ai.skills.builtin.fileRead.title".localized,
                                    detail: "ai.skills.builtin.fileRead.desc".localized
                                ),
                                helpText: "ai.skills.builtin.fileRead.desc".localized
                            )
                        }
                        .frame(maxWidth: .infinity)

                        Divider().opacity(0.3)

                        HStack {
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("ai.skills.builtin.dirList.title".localized)
                                    .font(.system(size: 10.5, weight: .medium))
                                Text("ai.skills.builtin.dirList.desc".localized)
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                            PurahThemedToggle(
                                isOn: $state.skillConfig.enableDirectoryListSkill,
                                accentColor: tokens.primaryAccent,
                                accessibilityLabel: PurahA11y.rowLabel(
                                    "ai.skills.builtin.dirList.title".localized,
                                    detail: "ai.skills.builtin.dirList.desc".localized
                                ),
                                helpText: "ai.skills.builtin.dirList.desc".localized
                            )
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(10)
                    .background(tokens.hudPrimaryInk.opacity(0.03))
                    .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                }

                Divider().opacity(0.4)

                // 2. Local Skills Section
                localSkillsSection

                Divider().opacity(0.4)

                // 3. MCP Servers Section
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ai.settings.mcpServers".localized)
                                .font(tokens.displayFont(size: 11, weight: .bold))
                                .tracking(tokens.titleTracking)
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text("ai.settings.mcpBlurb".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer()

                        Button {
                            let count = state.importMCPServersFromLocalConfig()
                            if count > 0 {
                                store.onCapacityWarningToast?("Imported \(count) MCP server(s)")
                            } else {
                                store.onCapacityWarningToast?("No new MCP servers found in local configs")
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 8.5))
                                Text("ai.settings.importLocalConfig".localized)
                                    .font(.system(size: 9.5, weight: .medium))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(tokens.hudPrimaryInk.opacity(0.06))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(PurahMotionPolicy.surfaceSoft) {
                                isAddingMCPServer.toggle()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: isAddingMCPServer ? "minus" : "plus")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text(isAddingMCPServer ? "Close" : "Add Server")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(palette.primaryAccent.opacity(0.18))
                            .foregroundColor(palette.primaryAccent)
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        }
                        .buttonStyle(.plain)
                    }

                    if isAddingMCPServer {
                        addMCPServerForm
                    }

                    if state.mcpServers.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "tray")
                                .font(.system(size: 11))
                                .foregroundColor(tokens.hudSecondaryInk)
                            Text("ai.settings.noMCPServers".localized)
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tokens.hudPrimaryInk.opacity(0.025))
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    } else {
                        VStack(spacing: 6) {
                            ForEach(state.mcpServers) { server in
                                mcpServerRow(server: server)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func mcpServerRow(server: AIMCPServerConfig) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let isDiscovering = state.discoveringMCPServerIds.contains(server.id)
        let discoveredCount = state.mcpDiscoveryCounts[server.id]
        let discoveryError = state.mcpDiscoveryErrors[server.id]
        let isHTTP = PurahMCPClient.isStreamableHTTPCommand(server.command)

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                PurahThemedToggle(
                    isOn: Binding(
                        get: { server.isEnabled },
                        set: { newValue in
                            var updated = server
                            updated.isEnabled = newValue
                            state.updateMCPServer(updated)
                        }
                    ),
                    accentColor: tokens.primaryAccent,
                    accessibilityLabel: server.name,
                    helpText: server.name
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(server.name)
                            .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(isHTTP ? "HTTP" : "STDIO")
                            .font(tokens.monoFont(size: 7.5, weight: .bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(tokens.primaryAccent.opacity(0.14))
                            .foregroundColor(tokens.primaryAccent)
                            .cornerRadius(controlRadius)

                        Text(server.isEnabled ? "ACTIVE" : "DISABLED")
                            .font(tokens.monoFont(size: 7.5, weight: .bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background((server.isEnabled ? tokens.successAccent : tokens.hudSecondaryInk).opacity(0.15))
                            .foregroundColor(server.isEnabled ? tokens.successAccent : tokens.hudSecondaryInk)
                            .cornerRadius(controlRadius)

                        if let discoveredCount {
                            Text(String(format: "ai.settings.mcpToolsCount".localized, discoveredCount))
                                .font(tokens.monoFont(size: 7.5, weight: .bold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(tokens.successAccent.opacity(0.15))
                                .foregroundColor(tokens.successAccent)
                                .cornerRadius(controlRadius)
                        }
                    }

                    let commandLine = "\(server.command) \(server.arguments)".trimmingCharacters(in: .whitespaces)
                    Text(commandLine)
                        .font(tokens.monoFont(size: 9, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                Button {
                    Task {
                        await state.discoverMCPTools(for: server)
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        if isDiscovering {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.62)
                                .frame(width: 10, height: 10)
                        } else {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        Text((isDiscovering ? "ai.settings.mcpDiscovering" : "ai.settings.mcpDiscover").localized)
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(tokens.primaryAccent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.primaryAccent.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(tokens.primaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isDiscovering)
                .help("ai.settings.mcpDiscoverHelp".localized)
                .accessibilityLabel("ai.settings.mcpDiscoverHelp".localized)

                Button {
                    state.deleteMCPServer(id: server.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.dangerAccent.opacity(0.75))
                        .frame(width: 20, height: 20)
                        .background(tokens.dangerAccent.opacity(0.08))
                        .cornerRadius(controlRadius)
                }
                .buttonStyle(.plain)
                .help("help.deleteMCPServer".localized)
                .accessibilityLabel("help.deleteMCPServer".localized)
            }

            if let discoveryError, !discoveryError.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 8.5))
                        .foregroundColor(tokens.warningAccent)
                    Text(discoveryError)
                        .font(tokens.bodyFont(size: 8.5, weight: .regular))
                        .foregroundColor(tokens.warningAccent)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
    }

    @ViewBuilder
    private var addMCPServerForm: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("ai.settings.addNewMCPServer".localized)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundColor(palette.primaryAccent)

            HStack(spacing: 8) {
                Text("ai.settings.name".localized)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 60, alignment: .leading)

                customInputCapsule {
                    TextField("Server Name (e.g. filesystem)", text: $newServerName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10))
                }
            }

            HStack(spacing: 8) {
                Text("ai.settings.command".localized)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 60, alignment: .leading)

                customInputCapsule {
                    TextField("Executable / Command (e.g. npx)", text: $newServerCommand)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10, design: .monospaced))
                }
            }

            HStack(spacing: 8) {
                Text("ai.settings.arguments".localized)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 60, alignment: .leading)

                customInputCapsule {
                    TextField("Arguments (e.g. -y @modelcontextprotocol/server-filesystem)", text: $newServerArgs)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10, design: .monospaced))
                }
            }

            HStack {
                Spacer()

                Button("Cancel") {
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        isAddingMCPServer = false
                        newServerName = ""
                        newServerCommand = ""
                        newServerArgs = ""
                    }
                }
                .buttonStyle(.tactile)
                .font(.system(size: 9.5))

                Button("Add Server") {
                    guard !newServerName.trimmingCharacters(in: .whitespaces).isEmpty,
                          !newServerCommand.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    state.addMCPServer(
                        name: newServerName.trimmingCharacters(in: .whitespaces),
                        command: newServerCommand.trimmingCharacters(in: .whitespaces),
                        arguments: newServerArgs.trimmingCharacters(in: .whitespaces)
                    )
                    withAnimation(PurahMotionPolicy.surfaceSoft) {
                        isAddingMCPServer = false
                        newServerName = ""
                        newServerCommand = ""
                        newServerArgs = ""
                    }
                }
                .buttonStyle(.tactile)
                .font(.system(size: 9.5))
                .disabled(newServerName.trimmingCharacters(in: .whitespaces).isEmpty || newServerCommand.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
        .background(palette.primaryAccent.opacity(0.06))
        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                .stroke(palette.primaryAccent.opacity(0.25), lineWidth: 0.8)
        )
    }

    // MARK: - Local Skills Sub-Section
    private var filteredLocalSkills: [AILocalSkill] {
        let rawQuery = localSkillSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedQuery = rawQuery.hasPrefix("/") ? String(rawQuery.dropFirst()) : rawQuery
        return state.localSkills.filter { skill in
            if let sourceFilter = selectedSkillSourceFilter, skill.source != sourceFilter {
                return false
            }
            guard !normalizedQuery.isEmpty else { return true }
            return skill.name.localizedCaseInsensitiveContains(normalizedQuery)
                || skill.trigger.localizedCaseInsensitiveContains(normalizedQuery)
                || skill.description.localizedCaseInsensitiveContains(normalizedQuery)
        }
    }

    private var presentLocalSkillSources: [(source: AILocalSkillSource, count: Int)] {
        var counts: [AILocalSkillSource: Int] = [:]
        for skill in state.localSkills {
            counts[skill.source, default: 0] += 1
        }
        return AILocalSkillSource.allCases.compactMap { source in
            let count = counts[source, default: 0]
            guard count > 0 || selectedSkillSourceFilter == source else { return nil }
            return (source: source, count: count)
        }
    }

    @ViewBuilder
    private var localSkillsSection: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let totalCount = state.localSkills.count
        let enabledCount = state.localSkills.filter(\.isEnabled).count
        let toggleExpandHelp = (isLocalSkillsExpanded ? "ai.skills.local.collapseHelp" : "ai.skills.local.expandHelp").localized

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        isLocalSkillsExpanded.toggle()
                    }
                } label: {
                    HStack(alignment: .center, spacing: 7) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(palette.primaryAccent)
                            .frame(width: 16)

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 6) {
                                Text("ai.skills.local.title".localized)
                                    .font(tokens.displayFont(size: 11, weight: .bold))
                                    .tracking(tokens.titleTracking)
                                    .foregroundColor(tokens.hudPrimaryInk)

                                Text(String(format: "ai.skills.local.summaryBadge".localized, enabledCount, totalCount))
                                    .font(tokens.monoFont(size: 8.5, weight: .bold))
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(palette.primaryAccent.opacity(0.14))
                                    .foregroundColor(palette.primaryAccent)
                                    .cornerRadius(controlRadius)
                            }

                            Text("ai.skills.local.subtitle".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(toggleExpandHelp)
                .accessibilityLabel(toggleExpandHelp)

                Spacer(minLength: 6)

                PurahThemedToggle(
                    isOn: $state.skillConfig.enableLocalSkills,
                    accentColor: tokens.primaryAccent,
                    accessibilityLabel: PurahA11y.rowLabel(
                        "ai.skills.local.title".localized,
                        detail: "ai.skills.local.subtitle".localized
                    ),
                    helpText: "ai.skills.local.subtitle".localized
                )

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        isLocalSkillsExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isLocalSkillsExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 22, height: 22)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                }
                .buttonStyle(.tactile)
                .help(toggleExpandHelp)
                .accessibilityLabel(toggleExpandHelp)
            }

            if isLocalSkillsExpanded {
                if state.skillConfig.enableLocalSkills {
                    // Top toolbar: Search field + Rescan + Add Directory
                    HStack(spacing: 6) {
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)

                            TextField("ai.skills.local.searchPlaceholder".localized, text: $localSkillSearchQuery)
                                .textFieldStyle(.plain)
                                .font(tokens.bodyFont(size: 10, weight: .regular))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .focused($isLocalSkillSearchFocused)
                                .onChange(of: localSkillSearchQuery) { _, _ in
                                    skillDisplayLimit = 15
                                }

                            if !localSkillSearchQuery.isEmpty {
                                Button {
                                    localSkillSearchQuery = ""
                                    skillDisplayLimit = 15
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                        .frame(width: 14, height: 14)
                                        .background(Circle().fill(tokens.controlFill))
                                }
                                .buttonStyle(.plain)
                                .help("help.clearSearch".localized)
                                .accessibilityLabel("help.clearSearch".localized)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .purahRecessedWell(cornerRadius: controlRadius, isFocused: isLocalSkillSearchFocused)

                        Button {
                            state.rescanLocalSkills()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 8.5, weight: .semibold))
                                Text("ai.skills.local.rescan".localized)
                                    .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(tokens.controlFill)
                            .foregroundColor(tokens.hudPrimaryInk)
                            .cornerRadius(controlRadius)
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                            )
                        }
                        .buttonStyle(.tactile)
                        .help("ai.skills.local.rescan".localized)
                        .accessibilityLabel("ai.skills.local.rescan".localized)

                        Button {
                            browseForSkillDirectory()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 8.5, weight: .semibold))
                                Text("ai.skills.local.addDirectory".localized)
                                    .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(palette.primaryAccent.opacity(0.15))
                            .foregroundColor(palette.primaryAccent)
                            .cornerRadius(controlRadius)
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(palette.primaryAccent.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
                            )
                        }
                        .buttonStyle(.tactile)
                        .help("ai.skills.local.addDirectory".localized)
                        .accessibilityLabel("ai.skills.local.addDirectory".localized)
                    }

                    // Source Filter Pills
                    if !state.localSkills.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                localSkillSourceFilterPill(
                                    title: String(format: "ai.skills.local.sourceAll".localized, totalCount),
                                    isSelected: selectedSkillSourceFilter == nil
                                ) {
                                    withAnimation(PurahMotionPolicy.tabSwitch) {
                                        selectedSkillSourceFilter = nil
                                        skillDisplayLimit = 15
                                    }
                                }

                                ForEach(presentLocalSkillSources, id: \.source) { item in
                                    localSkillSourceFilterPill(
                                        title: "\(item.source.displayName) (\(item.count))",
                                        isSelected: selectedSkillSourceFilter == item.source
                                    ) {
                                        withAnimation(PurahMotionPolicy.tabSwitch) {
                                            selectedSkillSourceFilter = item.source
                                            skillDisplayLimit = 15
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Custom Directories if any
                    if !state.skillConfig.customSkillDirectories.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("ai.skills.local.customDirectories".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)

                            ForEach(state.skillConfig.customSkillDirectories, id: \.self) { dir in
                                customSkillDirectoryRow(path: dir)
                            }
                        }
                        .padding(8)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                    }

                    // Bounded Scroll List
                    let filtered = filteredLocalSkills
                    if state.localSkills.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.slash")
                                .font(.system(size: 11))
                                .foregroundColor(tokens.hudSecondaryInk)
                            Text("ai.skills.local.noSkills".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                    } else if filtered.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10.5))
                                .foregroundColor(tokens.hudSecondaryInk)
                            Text("ai.skills.local.noMatchingSkills".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tokens.controlFill)
                        .cornerRadius(controlRadius)
                    } else {
                        let visibleSkills = Array(filtered.prefix(skillDisplayLimit))
                        let remainingCount = max(filtered.count - visibleSkills.count, 0)

                        PurahScrollableBody(indicators: .automatic) {
                            VStack(spacing: 6) {
                                ForEach(visibleSkills) { skill in
                                    localSkillRowView(skill: skill)
                                }

                                if remainingCount > 0 {
                                    Button {
                                        withAnimation(PurahMotionPolicy.surfaceSoft) {
                                            skillDisplayLimit += 25
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 8.5, weight: .bold))
                                            Text(String(format: "ai.skills.local.showMore".localized, remainingCount))
                                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(tokens.controlFill)
                                        .foregroundColor(palette.primaryAccent)
                                        .cornerRadius(controlRadius)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                                        )
                                    }
                                    .buttonStyle(.tactile)
                                    .help(String(format: "ai.skills.local.showMore".localized, remainingCount))
                                    .accessibilityLabel(String(format: "ai.skills.local.showMore".localized, remainingCount))
                                }
                            }
                            .padding(6)
                        }
                        .frame(maxHeight: 220)
                        .background(tokens.recessedWellFill)
                        .cornerRadius(controlRadius)
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                        Text("ai.skills.local.disabledNotice".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tokens.controlFill)
                    .cornerRadius(controlRadius)
                }
            }
        }
    }

    @ViewBuilder
    private func localSkillSourceFilterPill(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        Button(action: action) {
            Text(title)
                .font(tokens.monoFont(size: 8.5, weight: isSelected ? .bold : .medium))
                .padding(.horizontal, 7.5)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(isSelected ? palette.primaryAccent.opacity(0.16) : tokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(
                            isSelected ? palette.primaryAccent.opacity(0.45) : tokens.cardBorder,
                            lineWidth: tokens.geometry.borderWidth
                        )
                )
                .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private func localSkillRowView(skill: AILocalSkill) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { skill.isEnabled },
                set: { _ in state.toggleSkillEnabled(id: skill.id) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .padding(.top, 2)
            .accessibilityLabel(skill.name)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(skill.name)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text("/\(skill.trigger)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(tokens.hudPrimaryInk.opacity(0.07))
                        .foregroundColor(palette.primaryAccent)
                        .cornerRadius(3.5)

                    skillSourceTagBadge(source: skill.source)

                    Spacer(minLength: 4)

                    Text(skill.isEnabled ? "ai.skills.local.activeBadge".localized : "ai.skills.local.disabledBadge".localized)
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background((skill.isEnabled ? tokens.successAccent : tokens.hudSecondaryInk).opacity(0.15))
                        .foregroundColor(skill.isEnabled ? tokens.successAccent : tokens.hudSecondaryInk)
                        .cornerRadius(3)
                }

                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(2)
                }
            }
        }
        .padding(8)
        .background(tokens.hudPrimaryInk.opacity(0.025))
        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                .stroke(tokens.hudPrimaryInk.opacity(0.06), lineWidth: 0.8)
        )
        .help(skill.directoryPath)
        .accessibilityLabel(skill.directoryPath)
    }

    @ViewBuilder
    private func skillSourceTagBadge(source: AILocalSkillSource) -> some View {
        let (color, bg): (Color, Color) = {
            switch source {
            case .optimus:
                return (palette.secondaryAccent, palette.secondaryAccent.opacity(0.15))
            case .claude:
                return (tokens.warningAccent, tokens.warningAccent.opacity(0.15))
            case .purah:
                return (palette.primaryAccent, palette.primaryAccent.opacity(0.15))
            case .custom:
                return (tokens.primaryAccent, tokens.primaryAccent.opacity(0.15))
            }
        }()
        Text(source.displayName)
            .font(.system(size: 7.5, weight: .bold, design: .rounded))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.2)
            .background(bg)
            .foregroundColor(color)
            .cornerRadius(3.5)
    }

    @ViewBuilder
    private func customSkillDirectoryRow(path: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 9.5))
                .foregroundColor(palette.primaryAccent)

            Text(path)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            Button {
                state.removeCustomSkillDirectory(path)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundColor(tokens.hudSecondaryInk)
            }
            .buttonStyle(.plain)
            .help("help.removeDirectory".localized)
            .accessibilityLabel("help.removeDirectory".localized)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tokens.hudPrimaryInk.opacity(0.03))
        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
    }

    private func browseForSkillDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.prompt = "ai.skills.local.selectFolder".localized
        if panel.runModal() == .OK, let url = panel.url {
            state.addCustomSkillDirectory(url.path)
        }
    }

    // MARK: - Card 4: Session History & Retention
    @ViewBuilder
    private var workspaceContextCard: some View {
        settingsSectionCard(
            title: "ai.settings.context.title".localized,
            subtitle: "ai.settings.context.subtitle".localized,
            icon: "square.stack.3d.up.fill",
            iconColor: palette.primaryAccent
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.primaryAccent)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("ai.settings.perception.autoSense.title".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("ai.settings.perception.autoSense.subtitle".localized)
                            .font(tokens.bodyFont(size: 9, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    PurahThemedToggle(
                        isOn: $state.isAutoScreenPerceptionEnabled,
                        accentColor: tokens.primaryAccent,
                        accessibilityLabel: PurahA11y.rowLabel(
                            "ai.settings.perception.autoSense.title".localized,
                            detail: "ai.settings.perception.autoSense.subtitle".localized
                        ),
                        helpText: "ai.settings.perception.autoSense.subtitle".localized
                    )
                }

                Divider().opacity(0.3)

                let trailCount = state.perceptionService.breadcrumbStore.recentEntries().count
                let controlRadius = CGFloat(tokens.geometry.controlRadius)
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.primaryAccent)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("ai.settings.perception.trail.title".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("ai.settings.perception.trail.subtitle".localized)
                            .font(tokens.bodyFont(size: 9, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            state.perceptionService.breadcrumbStore.clear()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "trash")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(trailCount > 0 ? "\("ai.settings.perception.trail.clear".localized) (\(trailCount))" : "ai.settings.perception.trail.clear".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        }
                        .foregroundColor(trailCount > 0 ? tokens.hudPrimaryInk : tokens.hudSecondaryInk.opacity(0.6))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill.opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(trailCount == 0)
                    .help("ai.settings.perception.trail.clearHelp".localized)
                    .accessibilityLabel("ai.settings.perception.trail.clearHelp".localized)

                    PurahThemedToggle(
                        isOn: $state.isBreadcrumbCaptureEnabled,
                        accentColor: tokens.primaryAccent,
                        accessibilityLabel: PurahA11y.rowLabel(
                            "ai.settings.perception.trail.title".localized,
                            detail: "ai.settings.perception.trail.subtitle".localized
                        ),
                        helpText: "ai.settings.perception.trail.subtitle".localized
                    )
                }

                Divider().opacity(0.3)

                HStack(spacing: 8) {
                    Image(systemName: "sun.horizon.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(tokens.primaryAccent)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("ai.settings.rituals.title".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("ai.settings.rituals.subtitle".localized)
                            .font(tokens.bodyFont(size: 9, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    PurahThemedToggle(
                        isOn: $state.isCalmRitualsEnabled,
                        accentColor: tokens.primaryAccent,
                        accessibilityLabel: PurahA11y.rowLabel(
                            "ai.settings.rituals.title".localized,
                            detail: "ai.settings.rituals.subtitle".localized
                        ),
                        helpText: "ai.settings.rituals.subtitle".localized
                    )
                }

                Divider().opacity(0.3)

                ForEach(AIContextSnapshot.Source.allCases) { source in
                    HStack(spacing: 8) {
                        Image(systemName: source.systemIcon)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(palette.primaryAccent)
                            .frame(width: 16)

                        Text(source.displayName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)

                        Spacer()

                        PurahThemedToggle(
                            isOn: Binding(
                                get: { state.contextPreferences.isEnabled(source) },
                                set: { enabled in
                                    var prefs = state.contextPreferences
                                    prefs.setEnabled(enabled, for: source)
                                    state.contextPreferences = prefs
                                }
                            ),
                            accentColor: tokens.primaryAccent,
                            accessibilityLabel: source.displayName,
                            helpText: source.displayName
                        )
                    }
                }

                let builtInContextPodIds = Set(AIContextSnapshot.Source.allCases.map(\.podId))
                let dynamicPods = state.pluginAIBridge.dynamicContextPods(excluding: builtInContextPodIds)
                if !dynamicPods.isEmpty {
                    Divider().opacity(0.3)

                    Text("ai.settings.context.externalPlugins".localized)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundColor(tokens.hudSecondaryInk)

                    ForEach(dynamicPods, id: \.podId) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.systemIcon)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(palette.primaryAccent)
                                .frame(width: 16)

                            Text(entry.displayName)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(tokens.hudPrimaryInk)

                            Spacer()

                            PurahThemedToggle(
                                isOn: Binding(
                                    get: { state.contextPreferences.isPluginEnabled(entry.podId) },
                                    set: { enabled in
                                        var prefs = state.contextPreferences
                                        prefs.setPluginEnabled(enabled, for: entry.podId)
                                        state.contextPreferences = prefs
                                    }
                                ),
                                accentColor: tokens.primaryAccent,
                                accessibilityLabel: entry.displayName,
                                helpText: entry.displayName
                            )
                        }
                    }
                }

                Text("ai.settings.context.externalPluginsNote".localized)
                    .font(.system(size: 9.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                Text("ai.settings.context.privacyNote".localized)
                    .font(.system(size: 9.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                Text("ai.settings.context.scopeNote".localized)
                    .font(.system(size: 9.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Card 3.5: Personal Memory
    @ViewBuilder
    private var personalMemorySettingsCard: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        settingsSectionCard(
            title: "ai.settings.memory.title".localized,
            subtitle: "ai.settings.memory.subtitle".localized,
            icon: "brain.head.profile",
            iconColor: palette.primaryAccent
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("ai.settings.memory.enableTitle".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("ai.settings.memory.enableSubtitle".localized)
                            .font(tokens.bodyFont(size: 9, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    PurahThemedToggle(
                        isOn: $state.isLongTermMemoryEnabled,
                        accentColor: palette.primaryAccent,
                        accessibilityLabel: PurahA11y.rowLabel(
                            "ai.settings.memory.enableTitle".localized,
                            detail: "ai.settings.memory.enableSubtitle".localized
                        ),
                        helpText: "ai.settings.memory.enableSubtitle".localized
                    )
                }

                Divider().opacity(0.3)

                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Text(String(
                            format: "ai.settings.memory.countSummary".localized,
                            state.personalMemories.count,
                            state.episodicDigests.count
                        ))
                        .font(tokens.bodyFont(size: 10, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)

                        if !state.archivedPersonalMemories.isEmpty {
                            Text("·")
                                .font(tokens.bodyFont(size: 10, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk.opacity(0.6))
                            Text(String(
                                format: "ai.settings.memory.archivedSummary".localized,
                                state.archivedPersonalMemories.count
                            ))
                            .font(tokens.bodyFont(size: 10, weight: .medium))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(tokens.hudPrimaryInk.opacity(0.04))
                    .cornerRadius(controlRadius)

                    Spacer(minLength: 4)

                    Button {
                        state.isShowingMemoryBook = true
                        store.activateDrawer(podId: "ai")
                        Task {
                            await state.previewMemorySleep()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "moon.stars")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("ai.settings.memory.sleepReview".localized)
                                .font(tokens.bodyFont(size: 10, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(palette.secondaryAccent)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(palette.secondaryAccent.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(palette.secondaryAccent.opacity(0.30), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ai.settings.memory.sleepReviewHelp".localized)
                    .accessibilityLabel("ai.settings.memory.sleepReviewHelp".localized)

                    Button {
                        state.isShowingMemoryBook = true
                        store.activateDrawer(podId: "ai")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "book.pages")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("ai.settings.memory.openBook".localized)
                                .font(tokens.bodyFont(size: 10, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(palette.primaryAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(palette.primaryAccent.opacity(0.14))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(palette.primaryAccent.opacity(0.32), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("ai.settings.memory.openBook".localized)
                    .accessibilityLabel("ai.settings.memory.openBook".localized)
                }
            }
        }
    }

    @ViewBuilder
    private var sessionRetentionCard: some View {
        settingsSectionCard(
            title: "ai.settings.timeline.cardTitle".localized,
            subtitle: "ai.settings.timeline.cardSubtitle".localized,
            icon: "clock.arrow.circlepath",
            iconColor: palette.primaryAccent
        ) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("ai.settings.retentionPeriod".localized)
                        .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)

                    let periods: [(PurahRetentionPeriod, String)] = [
                        (.oneHour, "1h"),
                        (.oneDay, "24h"),
                        (.sevenDays, "7d"),
                        (.thirtyDays, "30d"),
                        (.never, "ai.settings.retentionForever".localized)
                    ]

                    HStack(spacing: 6) {
                        ForEach(periods, id: \.0) { item in
                            let isSelected = state.retentionPeriod == item.0
                            Button {
                                withAnimation(PurahMotionPolicy.tabSwitch) {
                                    state.retentionPeriod = item.0
                                }
                            } label: {
                                Text(item.1)
                                    .font(tokens.bodyFont(size: 10, weight: isSelected ? .bold : .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .fill(isSelected ? palette.primaryAccent.opacity(0.15) : tokens.hudPrimaryInk.opacity(0.035))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .stroke(isSelected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: isSelected ? 1.2 : 0.8)
                                    )
                                    .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack {
                    let turnCount = state.timelineTurnCount
                    let starredCount = state.starredTimelineTurnCount
                    HStack(spacing: 5) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.system(size: 9))
                            .foregroundColor(palette.primaryAccent)
                        Text(String(format: "ai.settings.timelineTurnsSummary".localized, turnCount, starredCount))
                            .font(tokens.bodyFont(size: 10, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(tokens.hudPrimaryInk.opacity(0.04))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                    Spacer()

                    PurahClearButton(
                        title: "ai.settings.clearUnstarredTurns".localized,
                        icon: "trash.fill",
                        isCompact: false,
                        helpText: "ai.settings.clearUnstarredTurnsHelp".localized
                    ) {
                        state.clearUnstarredTimelineTurns()
                    }
                }

                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "star.fill")
                        .foregroundColor(tokens.warningAccent)
                        .font(.system(size: 10))
                    Text("ai.settings.starredTurnsImmune".localized)
                        .font(tokens.bodyFont(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.warningAccent.opacity(0.08))
                .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                        .stroke(tokens.warningAccent.opacity(0.25), lineWidth: 0.8)
                )
            }
        }
    }

    private func browseForExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        if panel.runModal() == .OK, let url = panel.url {
            state.customCLIPath = url.path
        }
    }
}

private struct SettingsPillFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let clampedWidth = min(size.width, maxWidth)
            if rowWidth > 0 && rowWidth + horizontalSpacing + clampedWidth > maxWidth {
                totalHeight += rowHeight + verticalSpacing
                widestRow = max(widestRow, rowWidth)
                rowWidth = clampedWidth
                rowHeight = size.height
            } else {
                rowWidth = rowWidth == 0 ? clampedWidth : rowWidth + horizontalSpacing + clampedWidth
                rowHeight = max(rowHeight, size.height)
            }
        }

        totalHeight += rowHeight
        widestRow = max(widestRow, rowWidth)
        let resolvedWidth = maxWidth.isFinite ? min(widestRow, maxWidth) : widestRow
        return CGSize(width: resolvedWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let clampedWidth = min(size.width, bounds.width)
            if x > bounds.minX && x + clampedWidth > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: clampedWidth, height: size.height)
            )
            x += clampedWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
