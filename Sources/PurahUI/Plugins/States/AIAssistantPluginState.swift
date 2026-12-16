// Sources/PurahUI/Plugins/States/AIAssistantPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import PurahCore
import UniformTypeIdentifiers

// MARK: - Drop Zone Target
public enum AIDropZoneTarget: Sendable {
    case newSession
    case followUp
}

/// Carries the CLI's session id from the process's reader thread back to the
/// main actor that owns the session list.
final class CLIStreamSessionIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ id: String) {
        lock.lock()
        value = id
        lock.unlock()
    }

    var current: String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class ToolInvocationStepsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AIToolInvocationStep] = []

    func upsert(_ step: AIToolInvocationStep) {
        lock.lock()
        if let idx = items.firstIndex(where: { $0.id == step.id }) {
            items[idx] = step
        } else {
            items.append(step)
        }
        lock.unlock()
    }

    var snapshot: [AIToolInvocationStep] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

// MARK: - Pending File Permission Request
public struct PendingFilePermissionRequest: Equatable, Sendable {
    public let paths: [String]
    public let prompt: String
    public let role: AIRolePreset?
    public let originalSelection: String?
    public let includeHistory: Bool
    /// The skill that was selected when the prompt was first submitted.
    ///
    /// `sendPrompt` clears `activeSkill` the moment it enriches a prompt, so
    /// without carrying it here the re-send after approval would silently drop
    /// the skill the user had picked.
    public let activeSkill: AILocalSkill?

    public init(
        paths: [String],
        prompt: String,
        role: AIRolePreset? = nil,
        originalSelection: String? = nil,
        includeHistory: Bool = false,
        activeSkill: AILocalSkill? = nil
    ) {
        self.paths = paths
        self.prompt = prompt
        self.role = role
        self.originalSelection = originalSelection
        self.includeHistory = includeHistory
        self.activeSkill = activeSkill
    }
}

/// The field the slash menu was opened from.
public enum SlashInputTarget: Sendable {
    case composer
    case followUp
}

@Observable
@MainActor
public final class AIAssistantPluginState: Sendable {
    // MARK: - Storage & Persistence
    public let repository: PurahDiskRepository<AIChatSession>
    public let storage: any PurahPluginStorage
    /// Credentials are kept out of `UserDefaults` and out of config backups.
    public let secretStore: any SecretStore
    public let aiService: AIAssistantService
    public let pluginAIBridge: PurahPluginAIBridge
    public let perceptionService: AmbientPerceptionService
    public let mcpClient: PurahMCPClient
    public let memoryStore: PersonalMemoryStore
    public let transcriptStore: AISessionTranscriptStore
    public let memoryConsolidator: MemoryConsolidator
    @ObservationIgnored public weak var boundStore: PurahWorkspaceStore?
    @ObservationIgnored private var isSyncingProfileFields: Bool = false
    @ObservationIgnored private var lastMemoryConsolidationTask: Task<Void, Never>?

    // MARK: - File Permission Control
    public var allowedFilePaths: Set<String> = []
    public var pendingPermissionRequest: PendingFilePermissionRequest? = nil

    // MARK: - Tool Permission Control
    /// A gate the agent CLI raised mid-run. Unlike `pendingPermissionRequest`
    /// — which is Purah deciding whether to *send* a prompt that references a
    /// path — this is the agent deciding, while running, that it needs the
    /// user's consent before touching something.
    public var pendingToolPermission: PendingToolPermissionRequest? = nil

    // MARK: - Local Skills & Slash Commands
    public var localSkills: [AILocalSkill] = []
    public var activeSkill: AILocalSkill? = nil
    public var isSlashMenuVisible: Bool = false
    public var slashQuery: String = ""
    public var selectedSlashIndex: Int = 0
    public var slashTokenRange: NSRange? = nil
    private var previousSlashQuery: String = ""

    // MARK: - Provider Settings
    public var selectedProvider: AIProviderKind {
        didSet {
            storage.set(selectedProvider.rawValue, forKey: "selectedProvider")
        }
    }

    public var selectedCLI: AICLIExecutable {
        didSet {
            storage.set(selectedCLI.rawValue, forKey: "selectedCLI")
        }
    }

    public var activeCLIExecutable: AICLIExecutable {
        selectedCLI
    }

    /// Per-pill harnesses. A path or template typed under Custom must not run
    /// when the person switches to Claude, Pi, or Codex.
    public var cliHarnesses: [String: CLIHarnessSettings] {
        didSet {
            CLIHarnessStore.save(cliHarnesses, to: storage)
        }
    }

    public var customCLIPath: String {
        get { harness(for: selectedCLI).path }
        set { updateHarness(for: selectedCLI) { $0.path = newValue } }
    }

    public var customCLIArguments: String {
        get { harness(for: selectedCLI).arguments }
        set { updateHarness(for: selectedCLI) { $0.arguments = newValue } }
    }

    /// Whether the current template came from CLI inference rather than the
    /// person. The text alone cannot answer that: an inferred Codex template
    /// and a hand-typed one can be identical.
    public var customCLIArgumentsAreInferred: Bool {
        get { harness(for: selectedCLI).argumentsAreInferred }
        set { updateHarness(for: selectedCLI) { $0.argumentsAreInferred = newValue } }
    }

    public func setCustomCLIArguments(_ value: String, inferred: Bool) {
        updateHarness(for: selectedCLI) {
            $0.arguments = value
            $0.argumentsAreInferred = inferred
        }
    }

    public var hasCustomCLIHarnessOverride: Bool {
        !harness(for: selectedCLI).isEmpty
    }

    public func resetCurrentCLIHarness() {
        updateHarness(for: selectedCLI) {
            $0 = .empty
        }
    }

    private func harness(for cli: AICLIExecutable) -> CLIHarnessSettings {
        cliHarnesses[cli.rawValue] ?? .empty
    }

    private func updateHarness(
        for cli: AICLIExecutable,
        _ update: (inout CLIHarnessSettings) -> Void
    ) {
        var all = cliHarnesses
        var current = all[cli.rawValue] ?? .empty
        update(&current)
        if current.isEmpty {
            all.removeValue(forKey: cli.rawValue)
        } else {
            all[cli.rawValue] = current
        }
        cliHarnesses = all

        // Keep the legacy Custom keys in sync for readers and backups written
        // before per-CLI storage existed.
        if cli == .custom {
            storage.set(current.path, forKey: "customCLIPath")
            storage.set(current.arguments, forKey: "customCLIArguments")
            storage.set(
                current.argumentsAreInferred ? "inferred" : "user",
                forKey: "customCLIArgumentsSource"
            )
        }
    }

    public var retentionPeriod: PurahRetentionPeriod {
        didSet {
            storage.set(retentionPeriod.rawValue, forKey: "retentionPeriod")
            repository.retentionPeriod = retentionPeriod
            pruneExpiredSessions()
        }
    }

    public var openAIBaseURL: String {
        didSet {
            storage.set(openAIBaseURL, forKey: "openAIBaseURL")
            syncLegacyFieldToActiveProfile(protocolKind: .openAICompatible) { $0.baseURL = openAIBaseURL }
        }
    }

    public var openAIAPIKey: String {
        didSet {
            guard openAIAPIKey != oldValue else { return }
            secretStore.setSecret(openAIAPIKey, forKey: activeHTTPProfile(for: .openAICompatible).secretKey)
            if activeHTTPProfile(for: .openAICompatible).secretKey != "ai.openAIAPIKey" {
                // Keep legacy key untouched when editing a secondary profile.
            } else {
                secretStore.setSecret(openAIAPIKey, forKey: "ai.openAIAPIKey")
            }
        }
    }

    public var openAIModel: String {
        didSet {
            storage.set(openAIModel, forKey: "openAIModel")
            syncLegacyFieldToActiveProfile(protocolKind: .openAICompatible) { $0.model = openAIModel }
        }
    }

    public var anthropicBaseURL: String {
        didSet {
            storage.set(anthropicBaseURL, forKey: "anthropicBaseURL")
            syncLegacyFieldToActiveProfile(protocolKind: .anthropic) { $0.baseURL = anthropicBaseURL }
        }
    }

    public var anthropicAPIKey: String {
        didSet {
            guard anthropicAPIKey != oldValue else { return }
            secretStore.setSecret(anthropicAPIKey, forKey: activeHTTPProfile(for: .anthropic).secretKey)
            if activeHTTPProfile(for: .anthropic).secretKey == "ai.anthropicAPIKey" {
                secretStore.setSecret(anthropicAPIKey, forKey: "ai.anthropicAPIKey")
            }
        }
    }

    public var anthropicModel: String {
        didSet {
            storage.set(anthropicModel, forKey: "anthropicModel")
            syncLegacyFieldToActiveProfile(protocolKind: .anthropic) { $0.model = anthropicModel }
        }
    }

    public var ollamaBaseURL: String {
        didSet {
            storage.set(ollamaBaseURL, forKey: "ollamaBaseURL")
        }
    }

    public var ollamaModel: String {
        didSet {
            storage.set(ollamaModel, forKey: "ollamaModel")
        }
    }

    public var cliModel: String {
        didSet {
            storage.set(cliModel, forKey: "cliModel")
        }
    }

    /// Named HTTP provider profiles (e.g. OpenAI, OpenRouter, DeepSeek, Custom Anthropic).
    public var httpProviderProfiles: [AIHTTPProviderProfile] {
        didSet {
            AIHTTPProviderProfileStore.saveProfiles(httpProviderProfiles, to: storage)
        }
    }

    public var activeOpenAIProfileId: String {
        didSet {
            AIHTTPProviderProfileStore.setActiveProfileId(activeOpenAIProfileId, for: .openAICompatible, in: storage)
            mirrorActiveProfileToLegacyFields(for: .openAICompatible)
        }
    }

    public var activeAnthropicProfileId: String {
        didSet {
            AIHTTPProviderProfileStore.setActiveProfileId(activeAnthropicProfileId, for: .anthropic, in: storage)
            mirrorActiveProfileToLegacyFields(for: .anthropic)
        }
    }

    public func profiles(for protocolKind: AIHTTPProviderProtocol) -> [AIHTTPProviderProfile] {
        httpProviderProfiles.filter { $0.protocolKind == protocolKind }
    }

    public func activeHTTPProfile(for protocolKind: AIHTTPProviderProtocol) -> AIHTTPProviderProfile {
        let selectedId = protocolKind == .openAICompatible ? activeOpenAIProfileId : activeAnthropicProfileId
        if let chosen = AIHTTPProviderProfileStore.activeProfile(
            for: protocolKind,
            in: httpProviderProfiles,
            selectedId: selectedId
        ) {
            return chosen
        }
        return protocolKind == .openAICompatible
            ? AIHTTPProviderProfile.defaultOpenAI(baseURL: openAIBaseURL, model: openAIModel)
            : AIHTTPProviderProfile.defaultAnthropic(baseURL: anthropicBaseURL, model: anthropicModel)
    }

    public func selectHTTPProfile(_ profileId: String, for protocolKind: AIHTTPProviderProtocol) {
        guard httpProviderProfiles.contains(where: { $0.id == profileId && $0.protocolKind == protocolKind }) else {
            return
        }
        switch protocolKind {
        case .openAICompatible:
            activeOpenAIProfileId = profileId
        case .anthropic:
            activeAnthropicProfileId = profileId
        }
    }

    @discardableResult
    public func addHTTPProfile(_ profile: AIHTTPProviderProfile, apiKey: String = "") -> AIHTTPProviderProfile {
        var resolved = profile
        if httpProviderProfiles.contains(where: { $0.id == resolved.id }) {
            resolved.id = "\(resolved.id)-\(UUID().uuidString.prefix(4).lowercased())"
            resolved.secretKey = AIHTTPProviderProfile.defaultSecretKey(
                forProfileId: resolved.id,
                protocolKind: resolved.protocolKind
            )
        }
        httpProviderProfiles.append(resolved)
        if !apiKey.isEmpty {
            secretStore.setSecret(apiKey, forKey: resolved.secretKey)
        }
        selectHTTPProfile(resolved.id, for: resolved.protocolKind)
        return resolved
    }

    public func updateHTTPProfile(_ profile: AIHTTPProviderProfile) {
        guard let idx = httpProviderProfiles.firstIndex(where: { $0.id == profile.id }) else { return }
        var normalized = profile
        normalized.maxTokens = max(256, normalized.maxTokens)
        httpProviderProfiles[idx] = normalized
        if normalized.protocolKind == .openAICompatible, activeOpenAIProfileId == normalized.id {
            mirrorActiveProfileToLegacyFields(for: .openAICompatible)
        } else if normalized.protocolKind == .anthropic, activeAnthropicProfileId == normalized.id {
            mirrorActiveProfileToLegacyFields(for: .anthropic)
        }
    }

    public func deleteHTTPProfile(id: String) {
        guard let idx = httpProviderProfiles.firstIndex(where: { $0.id == id }) else { return }
        let removed = httpProviderProfiles[idx]
        let siblings = profiles(for: removed.protocolKind)
        guard siblings.count > 1 else { return }
        httpProviderProfiles.remove(at: idx)
        if removed.secretKey != "ai.openAIAPIKey" && removed.secretKey != "ai.anthropicAPIKey" {
            secretStore.setSecret(nil, forKey: removed.secretKey)
        }
        if let fallback = profiles(for: removed.protocolKind).first {
            if removed.protocolKind == .openAICompatible && activeOpenAIProfileId == id {
                activeOpenAIProfileId = fallback.id
            } else if removed.protocolKind == .anthropic && activeAnthropicProfileId == id {
                activeAnthropicProfileId = fallback.id
            }
        }
    }

    public func apiKey(for profile: AIHTTPProviderProfile) -> String {
        secretStore.secret(forKey: profile.secretKey) ?? ""
    }

    public func setAPIKey(_ key: String, for profile: AIHTTPProviderProfile) {
        secretStore.setSecret(key, forKey: profile.secretKey)
        if profile.protocolKind == .openAICompatible, activeOpenAIProfileId == profile.id {
            isSyncingProfileFields = true
            openAIAPIKey = key
            isSyncingProfileFields = false
        } else if profile.protocolKind == .anthropic, activeAnthropicProfileId == profile.id {
            isSyncingProfileFields = true
            anthropicAPIKey = key
            isSyncingProfileFields = false
        }
    }

    private func syncLegacyFieldToActiveProfile(
        protocolKind: AIHTTPProviderProtocol,
        _ mutate: (inout AIHTTPProviderProfile) -> Void
    ) {
        guard !isSyncingProfileFields else { return }
        let activeId = protocolKind == .openAICompatible ? activeOpenAIProfileId : activeAnthropicProfileId
        guard let idx = httpProviderProfiles.firstIndex(where: { $0.id == activeId && $0.protocolKind == protocolKind }) else {
            return
        }
        isSyncingProfileFields = true
        var updated = httpProviderProfiles[idx]
        mutate(&updated)
        httpProviderProfiles[idx] = updated
        isSyncingProfileFields = false
    }

    private func mirrorActiveProfileToLegacyFields(for protocolKind: AIHTTPProviderProtocol) {
        guard !isSyncingProfileFields else { return }
        let active = activeHTTPProfile(for: protocolKind)
        isSyncingProfileFields = true
        defer { isSyncingProfileFields = false }
        switch protocolKind {
        case .openAICompatible:
            openAIBaseURL = active.baseURL
            openAIModel = active.model
            openAIAPIKey = secretStore.secret(forKey: active.secretKey) ?? ""
        case .anthropic:
            anthropicBaseURL = active.baseURL
            anthropicModel = active.model
            anthropicAPIKey = secretStore.secret(forKey: active.secretKey) ?? ""
        }
    }

    public var isDecomposed: Bool {
        didSet {
            storage.set(isDecomposed, forKey: "isDecomposed")
            boundStore?._isAIDecomposed = isDecomposed
        }
    }

    public var maxRailRoles: Int {
        didSet {
            storage.set(maxRailRoles, forKey: "maxRailRoles")
            boundStore?.aiMaxRailRoles = maxRailRoles
        }
    }

    public var rolePresets: [AIRolePreset] {
        didSet {
            storage.setCodable(rolePresets, forKey: "rolePresets")
            boundStore?._aiRolePresets = rolePresets
            let filtered = rolePresets.filter(\.isEnabled).compactMap { AIQuickActionType(rawValue: $0.id) }
            if enabledActions != filtered {
                enabledActions = filtered
            }
        }
    }

    public var enabledRoles: [AIRolePreset] {
        rolePresets.filter(\.isEnabled)
    }

    /// Single resolved view of the active AI provider, credentials, endpoint,
    /// model, and maxTokens — derived through `AISettingsSnapshot.resolve`.
    public var currentSettingsSnapshot: AISettingsSnapshot {
        let openAIProfile = activeHTTPProfile(for: .openAICompatible)
        let anthropicProfile = activeHTTPProfile(for: .anthropic)
        let resolvedMaxTokens: Int? = {
            switch selectedProvider {
            case .httpOpenAI: return openAIProfile.maxTokens
            case .httpAnthropic: return anthropicProfile.maxTokens
            default: return nil
            }
        }()
        let resolvedProfileId: String? = {
            switch selectedProvider {
            case .httpOpenAI: return openAIProfile.id
            case .httpAnthropic: return anthropicProfile.id
            default: return nil
            }
        }()
        let resolvedProfileName: String? = {
            switch selectedProvider {
            case .httpOpenAI: return openAIProfile.name
            case .httpAnthropic: return anthropicProfile.name
            default: return nil
            }
        }()

        return AISettingsSnapshot.resolve(
            provider: selectedProvider,
            cli: selectedCLI,
            customCLIPath: customCLIPath,
            customCLIArguments: customCLIArguments,
            customCLIArgumentsAreInferred: customCLIArgumentsAreInferred,
            openAIAPIKey: apiKey(for: openAIProfile),
            anthropicAPIKey: apiKey(for: anthropicProfile),
            openAIBaseURL: openAIProfile.baseURL,
            anthropicBaseURL: anthropicProfile.baseURL,
            ollamaBaseURL: ollamaBaseURL,
            openAIModel: openAIProfile.model,
            anthropicModel: anthropicProfile.model,
            ollamaModel: ollamaModel,
            cliModel: cliModel,
            maxTokens: resolvedMaxTokens,
            profileId: resolvedProfileId,
            profileName: resolvedProfileName
        )
    }

    /// Resolved capability matrix for the active provider, CLI, model, and endpoint.
    public var currentProviderCapabilities: AIProviderCapabilities {
        let snapshot = currentSettingsSnapshot
        return AIProviderCapabilities.resolve(
            provider: snapshot.provider,
            cliExecutable: snapshot.cli,
            model: snapshot.model ?? "",
            baseURL: snapshot.endpoint
        )
    }

    /// Quiet HTTP fallback profile used only when `selectedProvider == .localCLI`
    /// so background memory consolidation never spawns a CLI subprocess.
    public var quietBackgroundHTTPFallbackSnapshot: AISettingsSnapshot? {
        let openAIProfile = activeHTTPProfile(for: .openAICompatible)
        let openAIKey = apiKey(for: openAIProfile).trimmingCharacters(in: .whitespacesAndNewlines)
        if !openAIKey.isEmpty {
            return AISettingsSnapshot(
                provider: .httpOpenAI,
                cli: selectedCLI,
                apiKey: openAIKey,
                endpoint: openAIProfile.baseURL,
                model: openAIProfile.model,
                maxTokens: 512,
                profileId: openAIProfile.id,
                profileName: openAIProfile.name
            )
        }

        let anthropicProfile = activeHTTPProfile(for: .anthropic)
        let anthropicKey = apiKey(for: anthropicProfile).trimmingCharacters(in: .whitespacesAndNewlines)
        if !anthropicKey.isEmpty {
            return AISettingsSnapshot(
                provider: .httpAnthropic,
                cli: selectedCLI,
                apiKey: anthropicKey,
                endpoint: anthropicProfile.baseURL,
                model: anthropicProfile.model,
                maxTokens: 512,
                profileId: anthropicProfile.id,
                profileName: anthropicProfile.name
            )
        }

        return nil
    }

    /// Executes a single-turn streaming request (e.g. stepped role chip) through
    /// this state's injected `AIAssistantService` and resolved provider snapshot.
    @discardableResult
    public func streamEphemeralTurn(
        messages: [AIChatMessage],
        systemPromptOverride: String?,
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let request = AIExecutionRequest(
            messages: messages,
            settings: currentSettingsSnapshot,
            systemPromptOverride: systemPromptOverride
        )
        return try await aiService.streamChat(request, onChunk: onChunk)
    }

    /// Reads the enabled workspace sources into one prompt block through the
    /// open `PurahPluginAIBridge`, so built-in pods, external C-ABI `.dylib`
    /// plugins, and external JS plugins all contribute through the exact same seam.
    ///
    /// Nothing is fetched from the network, and a source that is switched off is
    /// never touched, so "off" means the data does not leave its pod.
    public func workspaceContextSnapshot(
        store: PurahWorkspaceStore? = nil,
        now: Date = Date()
    ) -> AIContextSnapshot {
        let prefs = contextPreferences
        guard prefs.hasAnyEnabledSource else {
            return AIContextSnapshot(sections: [], generatedAt: now)
        }

        let resolvedStore = store ?? boundStore
        var calendarLines: [String]?
        var reminderLines: [String]?
        var clipboardLines: [String]?
        var noteLines: [String]?
        var vitalLines: [String]?
        var externalContributions: [PurahAIContextContribution] = []

        if let resolvedStore {
            let bridgeContributions = pluginAIBridge.collectContext(
                store: resolvedStore,
                enabledPodIds: prefs.allEnabledPodIds
            )
            for contribution in bridgeContributions {
                switch contribution.podId {
                case "calendar": calendarLines = contribution.items
                case "todo": reminderLines = contribution.items
                case "clipboard": clipboardLines = contribution.items
                case "notes": noteLines = contribution.items
                case "vitals": vitalLines = contribution.items
                default: externalContributions.append(contribution)
                }
            }
        } else {
            if prefs.isEnabled(.calendar),
               let plugin = PluginRegistry.shared.plugin(for: "calendar") as? CalendarPlugin {
                let (upcoming, _) = CalendarOrdering.splitByNow(plugin.state.events, now: now)
                calendarLines = upcoming.prefix(8).map { event in
                    "\(event.startTime.formatted(date: .abbreviated, time: .shortened)) \(event.title) (\(event.calendarTitle))"
                }
            }
            if prefs.isEnabled(.reminders),
               let plugin = PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin {
                reminderLines = plugin.state.incompleteTodos.prefix(10).map { todo in
                    if let due = todo.dueDate {
                        return "\(todo.title) due \(due.formatted(date: .abbreviated, time: .shortened)) [\(todo.listTitle)]"
                    }
                    return "\(todo.title) [\(todo.listTitle)]"
                }
            }
            if prefs.isEnabled(.clipboard),
               let plugin = PluginRegistry.shared.plugin(for: "clipboard") as? ClipboardPlugin {
                clipboardLines = plugin.state.items.prefix(5).map(AIContextFormatter.clipboardLine)
            }
            if prefs.isEnabled(.notes),
               let plugin = PluginRegistry.shared.plugin(for: "notes") as? QuickNotesPlugin {
                noteLines = plugin.state.documents.prefix(5).map(AIContextFormatter.noteLine)
            }
            if prefs.isEnabled(.vitals) {
                let metrics = HardwareVitalsService.shared.metrics
                vitalLines = [
                    "CPU \(Int(metrics.cpuUsage * 100))%, memory \(Int(metrics.memoryUsage * 100))% (\(String(format: "%.1f", metrics.memoryUsedGB)) of \(String(format: "%.1f", metrics.memoryTotalGB)) GB)",
                    "Disk free \(String(format: "%.1f", metrics.diskFreeGB)) GB of \(String(format: "%.1f", metrics.diskTotalGB)) GB",
                    "Battery \(metrics.batteryLevel)% \(metrics.isCharging ? "charging" : metrics.powerSource)"
                ]
            }
        }

        return AIContextBuilder.build(
            preferences: prefs,
            calendar: calendarLines,
            reminders: reminderLines,
            clipboard: clipboardLines,
            notes: noteLines,
            vitals: vitalLines,
            pluginContributions: externalContributions,
            now: now
        )
    }

    public var enabledActions: [AIQuickActionType] {
        didSet {
            storage.setCodable(enabledActions, forKey: "enabledActions")
            boundStore?._aiEnabledActions = enabledActions
        }
    }

    public var selectedRoleId: String {
        didSet {
            storage.set(selectedRoleId, forKey: "selectedRoleId")
        }
    }

    public var selectedPolishTone: AIPolishTone {
        didSet {
            storage.set(selectedPolishTone.rawValue, forKey: "selectedPolishTone")
        }
    }

    public var translateTargetLanguage: AITargetLanguage {
        didSet {
            storage.set(translateTargetLanguage.rawValue, forKey: "translateTargetLanguage")
        }
    }

    public var polishTargetLanguage: AITargetLanguage {
        didSet {
            storage.set(polishTargetLanguage.rawValue, forKey: "polishTargetLanguage")
        }
    }

    public var skillConfig: AIBuiltInSkillConfig {
        didSet {
            storage.setCodable(skillConfig, forKey: "skillConfig")
            self.localSkills = LocalSkillDiscoveryService.shared.scanSkills(config: skillConfig)
        }
    }

    public var mcpServers: [AIMCPServerConfig] {
        didSet {
            storage.setCodable(mcpServers, forKey: "mcpServers")
        }
    }

    /// Which workspace sources may be read into a prompt. Every source starts
    /// off: the clipboard holds passwords, and a default that ships them to a
    /// remote model is not one to make on the person's behalf.
    public var contextPreferences: AIContextPreferences {
        didSet {
            storage.setCodable(contextPreferences, forKey: "contextPreferences")
        }
    }

    /// When enabled, opening the AI drawer for assistant/interpreter roles reads
    /// lightweight L1 window metadata (zero screenshots, zero background polling).
    public var isAutoScreenPerceptionEnabled: Bool {
        didSet {
            storage.set(isAutoScreenPerceptionEnabled, forKey: "isAutoScreenPerceptionEnabled")
            if !isAutoScreenPerceptionEnabled {
                isScreenContextAttached = false
            } else {
                isScreenContextAttached = true
            }
        }
    }

    public var isLongTermMemoryEnabled: Bool {
        didSet {
            storage.set(isLongTermMemoryEnabled, forKey: "isLongTermMemoryEnabled")
        }
    }
    public var personalMemories: [PersonalMemoryItem] = []
    public var episodicDigests: [AISessionEpisodicDigest] = []

    public var liveScreenContext: AmbientScreenContext? = nil
    public var isScreenContextAttached: Bool = true
    public var isCapturingWindowVisual: Bool = false
    public var screenCaptureErrorMessage: String? = nil

    public var currentInputText: String = ""
    public var isRefiningOutput: Bool = false
    public var isEditingSource: Bool = false
    public var refineInputText: String = ""
    public var focusRequestCounter: Int = 0
    public var isShowingHistoryPanel: Bool = false
    public var historySearchFocusNonce: Int = 0
    public var viewingStepIndex: Int? = nil

    /// Which field opened the slash menu. The follow-up bar and the composer
    /// share one menu, and only one of them is on screen at a time, but the
    /// token has to be removed from the field it was typed in.
    public internal(set) var slashTarget: SlashInputTarget = .composer

    public var selectedRole: AIRolePreset {
        rolePresets.first(where: { $0.id == selectedRoleId }) ?? rolePresets.first ?? AIRolePreset.from(action: .translate)
    }

    // MARK: - Model Discovery State
    public var fetchedModels: [AIProviderKind: [String]] = [:]
    public var isFetchingModels: Bool = false
    public var fetchModelsStatusMessage: String? = nil

    // MARK: - Live Chat & Streaming State
    public var sessions: [AIChatSession] = []
    /// Answers whose calendar/reminder draft has already been written, keyed by
    /// message id so the card can stop offering Save.
    ///
    /// Held in memory only: the draft itself is re-read from the message text,
    /// and persisting a "saved" flag would have to survive an item the person
    /// deleted in Calendar — the card would then lie about where the item is.
    /// A relaunch offers Save again, which is the honest state of a memory that
    /// did not persist.
    public var savedActionDraftIDs: Set<UUID> = []
    /// Per-draft completion keys (`"<messageId>#<index>"`) so a single AI response
    /// proposing multiple drafts tracks each approval card independently.
    public var savedActionDraftKeys: Set<String> = []

    public static func actionDraftKey(messageId: UUID, index: Int) -> String {
        "\(messageId.uuidString)#\(index)"
    }

    public func isActionDraftSaved(messageId: UUID, index: Int, totalCount: Int) -> Bool {
        if savedActionDraftKeys.contains(Self.actionDraftKey(messageId: messageId, index: index)) {
            return true
        }
        return totalCount == 1 && savedActionDraftIDs.contains(messageId)
    }

    public func markActionDraftSaved(messageId: UUID, index: Int, totalCount: Int) {
        savedActionDraftKeys.insert(Self.actionDraftKey(messageId: messageId, index: index))
        if totalCount == 1 {
            savedActionDraftIDs.insert(messageId)
        }
    }
    public var activeSessionId: String = "" {
        didSet {
            viewingStepIndex = nil
            isEditingSource = false
        }
    }
    public var inputText: String {
        get { currentInputText }
        set { currentInputText = newValue }
    }
    public var originalSelectedText: String {
        get { capturedSelection ?? "" }
        set { capturedSelection = newValue.isEmpty ? nil : newValue }
    }
    public var isStreaming: Bool = false
    public var liveToolSteps: [AIToolInvocationStep] = []
    public var liveRunningToolTitle: String? = nil
    public var mcpDiscoveryCounts: [String: Int] = [:]
    public var mcpDiscoveryErrors: [String: String] = [:]
    public var discoveringMCPServerIds: Set<String> = []
    public var capturedSelection: String? = nil
    public var capturedSourceApp: String? = nil
    public var stagedAttachments: [AIAttachmentItem] = []
    public var activeQuickAction: AIQuickActionType? = nil
    public var activeRole: AIRolePreset? = nil

    // MARK: - Staged Drop State
    public var stagedDropText: String? = nil
    public var stagedDropTitle: String? = nil
    public var isAwaitingRoleForDroppedContent: Bool = false

    @ObservationIgnored private var currentStreamingTask: Task<Void, Never>?
    /// Which turn owns `isStreaming`, `activeQuickAction` and
    /// `accumulatedStreamRaw`. A cancelled task still runs its completion
    /// block, and without this it cleared the state of the request that
    /// replaced it, so a stopped answer broke the next one.
    @ObservationIgnored private var streamGeneration = 0
    @ObservationIgnored private var accumulatedStreamRaw: String = ""
    /// Coalesces streamed repaints. Appending a chunk is cheap; parsing the
    /// whole answer and republishing it on every token is O(n²) on the main
    /// thread. Paint at most once per `streamPaintInterval`, and once more when
    /// the turn ends.
    @ObservationIgnored private var pendingStreamPaint: Task<Void, Never>?
    @ObservationIgnored private var pendingStreamPaintTarget: (sessionId: String, assistantMsgId: UUID, generation: Int)?
    @ObservationIgnored private var lastStreamPaint = Date.distantPast
    private static let streamPaintInterval: TimeInterval = 0.05

    public var activeSession: AIChatSession? {
        if let match = sessions.first(where: { $0.id == activeSessionId }) {
            return match
        }
        return sessions.first
    }

    // MARK: - Step Version History Navigation
    public var assistantSteps: [(user: AIChatMessage?, assistant: AIChatMessage)] {
        guard let messages = activeSession?.messages else { return [] }
        var steps: [(user: AIChatMessage?, assistant: AIChatMessage)] = []
        for (index, msg) in messages.enumerated() where msg.role == .assistant {
            let precedingUser = messages[..<index].reversed().first(where: { $0.role == .user })
            steps.append((user: precedingUser, assistant: msg))
        }
        return steps
    }

    public var totalStepsCount: Int {
        assistantSteps.count
    }

    public var effectiveStepIndex: Int {
        guard totalStepsCount > 0 else { return 0 }
        if let explicit = viewingStepIndex {
            return min(max(explicit, 0), totalStepsCount - 1)
        }
        return max(totalStepsCount - 1, 0)
    }

    public var currentViewedAssistantMessage: AIChatMessage? {
        guard totalStepsCount > 0, effectiveStepIndex < assistantSteps.count else { return nil }
        return assistantSteps[effectiveStepIndex].assistant
    }

    public var currentViewedUserMessage: AIChatMessage? {
        guard totalStepsCount > 0, effectiveStepIndex < assistantSteps.count else { return nil }
        return assistantSteps[effectiveStepIndex].user
    }

    public func stepHistory(by delta: Int) {
        isEditingSource = false
        guard totalStepsCount > 0 else {
            viewingStepIndex = 0
            return
        }
        let target = effectiveStepIndex + delta
        viewingStepIndex = min(max(target, 0), max(totalStepsCount - 1, 0))
    }

    // MARK: - Role Chaining & Refinement
    public func chainOutputWithRole(_ nextRole: AIRolePreset) {
        let prevOutput = currentViewedAssistantMessage?.content ?? ""
        guard !prevOutput.isEmpty else { return }
        currentInputText = prevOutput
        selectedRoleId = nextRole.id
        sendPrompt(prevOutput, role: nextRole, originalSelection: prevOutput)
    }

    public func switchRoleInTopBar(to role: AIRolePreset, sourceText: String = "") {
        selectedRoleId = role.id
        isEditingSource = false

        // Check if assistantSteps in active session ALREADY has a step matching role.id
        if let existingIndex = assistantSteps.lastIndex(where: { step in
            step.assistant.roleId == role.id ||
            step.assistant.quickAction?.id == role.id ||
            step.user?.roleId == role.id ||
            step.user?.quickAction?.id == role.id
        }) {
            viewingStepIndex = existingIndex
            return
        }

        // If no step for role exists yet in this session:
        let trimmedSource = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveText = !trimmedSource.isEmpty ? trimmedSource : currentInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !effectiveText.isEmpty && role.isTransform {
            sendPrompt(effectiveText, role: role, originalSelection: effectiveText)
        }
    }

    private func isTranslateRefinementMetaInstruction(_ text: String) -> Bool {
        let lower = text.lowercased()
        let keywords = [
            "\u{66F4}", "\u{6539}", "\u{6362}", "\u{8BED}\u{6C14}", "\u{53E3}\u{8BED}", "\u{6B63}\u{5F0F}", "\u{76F4}\u{8BD1}", "\u{610F}\u{8BD1}", "\u{4FDD}\u{7559}", "\u{672F}\u{8BED}",
            "shorter", "longer", "formal", "casual", "literal", "idiomatic",
            "rephrase", "tone", "change", "polite", "professional", "simplify",
            "natural", "translate as", "don't translate", "keep"
        ]
        return keywords.contains { lower.contains($0) }
    }

    public func refineCurrentOutput(instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        // The skill is the instruction when there is no text left: choosing
        // one from the menu removes the `/trigger` token from the field.
        guard !trimmed.isEmpty || activeSkill != nil else { return }

        if selectedRole.id == "translate" {
            if !isTranslateRefinementMetaInstruction(trimmed) {
                // Not a meta-instruction: treat as new source text to translate
                currentInputText = trimmed
                sendPrompt(trimmed, role: selectedRole, originalSelection: trimmed, includeHistory: false)
                return
            } else {
                // Is a refinement instruction on the previous translation
                let prevOutput = currentViewedAssistantMessage?.content ?? ""
                let origSource = currentViewedUserMessage?.originalSelection ?? currentViewedUserMessage?.content ?? currentInputText
                let refinementPrompt = """
                Original source text:
                \(origSource)

                Previous translation:
                \(prevOutput)

                User refinement instruction: \(trimmed)
                """
                sendPrompt(
                    refinementPrompt,
                    role: selectedRole,
                    originalSelection: origSource.isEmpty ? prevOutput : origSource,
                    includeHistory: false,
                    customSystemPrompt: """
                    You are a translator. Apply the user's refinement instruction to the translation and output ONLY the updated translation. Never chat or answer conversationally.
                    CRITICAL RULES:
                    1. Output ONLY the updated translation without any explanation, quotes, or conversational filler.
                    2. Never answer conversationally or say 'Sure' or 'Here is the translation'.
                    """
                )
                return
            }
        }

        let prevOutput = currentViewedAssistantMessage?.content ?? ""
        let origSource = currentViewedUserMessage?.originalSelection ?? currentViewedUserMessage?.content ?? currentInputText
        // A follow-up is a turn of its own. Wrapping it as "Previous output: …
        // / User refinement instruction: …" made every question read as an edit
        // of the answer above it, and it hid a leading `/skill` from the matcher
        // that requires the prompt to start with "/". The previous answer is
        // already in the history this turn is sent with.
        sendPrompt(trimmed, role: selectedRole, originalSelection: origSource.isEmpty ? prevOutput : origSource, includeHistory: true)
    }

    // MARK: - Slash Command Autocomplete
    public var allSlashCommands: [AISlashCommandItem] {
        var items: [AISlashCommandItem] = []

        // Built-in / enabled roles
        let roles = enabledRoles.isEmpty ? rolePresets : enabledRoles
        for r in roles {
            let subtitle: String = {
                switch r.id {
                case "ask": return "General AI assistant"
                case "translate": return "Translate text between languages"
                case "polish": return "Polish prose and elevate tone"
                case "grammar": return "Fix spelling and syntax errors"
                case "explain": return "Explain code structure and logic"
                case "summarize": return "Summarize key points and takeaways"
                default: return r.title
                }
            }()
            items.append(
                AISlashCommandItem(
                    trigger: r.id,
                    title: r.title,
                    subtitle: subtitle,
                    icon: r.systemIcon,
                    colorHex: r.colorHex,
                    kind: .role(r)
                )
            )
        }

        // Local skills
        for s in localSkills where s.isEnabled {
            items.append(
                AISlashCommandItem(
                    trigger: s.trigger,
                    title: s.name,
                    subtitle: s.description,
                    icon: "bolt.fill",
                    colorHex: "#34D399",
                    kind: .skill(s)
                )
            )
        }

        return items
    }

    public var filteredSlashCommands: [AISlashCommandItem] {
        let all = allSlashCommands
        let query = slashQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            return all
        }

        return all.filter { item in
            let trigger = item.trigger.lowercased()
            let title = item.title.lowercased()
            let subtitle = item.subtitle.lowercased()

            if trigger.hasPrefix(query) || title.hasPrefix(query) {
                return true
            }
            if trigger.contains(query) || title.contains(query) || subtitle.contains(query) {
                return true
            }
            return fuzzyMatch(query: query, target: trigger) || fuzzyMatch(query: query, target: title)
        }.sorted { a, b in
            let aTrig = a.trigger.lowercased()
            let bTrig = b.trigger.lowercased()
            let aPrefix = aTrig.hasPrefix(query)
            let bPrefix = bTrig.hasPrefix(query)
            if aPrefix != bPrefix { return aPrefix }

            let aTitlePrefix = a.title.lowercased().hasPrefix(query)
            let bTitlePrefix = b.title.lowercased().hasPrefix(query)
            if aTitlePrefix != bTitlePrefix { return aTitlePrefix }

            // `sorted` requires a strict weak ordering. Returning false for
            // every tie left the order up to the algorithm's internals, so the
            // list could reshuffle between keystrokes; the trigger is unique,
            // so it makes a stable final key.
            return aTrig < bTrig
        }
    }

    private func fuzzyMatch(query: String, target: String) -> Bool {
        guard !query.isEmpty else { return true }
        var targetIdx = target.startIndex
        for qChar in query {
            guard let matchIdx = target[targetIdx...].firstIndex(where: { $0 == qChar }) else {
                return false
            }
            targetIdx = target.index(after: matchIdx)
        }
        return true
    }

    public func moveSlashSelection(delta: Int) {
        let items = filteredSlashCommands
        guard !items.isEmpty else {
            selectedSlashIndex = 0
            return
        }
        let count = items.count
        var next = (selectedSlashIndex + delta) % count
        if next < 0 {
            next += count
        }
        selectedSlashIndex = next
    }

    public func dismissSlashMenu() {
        self.isSlashMenuVisible = false
        self.slashQuery = ""
        self.slashTokenRange = nil
        self.selectedSlashIndex = 0
    }

    public func checkSlashTrigger(
        in text: String,
        cursorLocation: Int,
        editing target: SlashInputTarget = .composer
    ) {
        slashTarget = target
        let nsText = text as NSString
        let safeLocation = max(0, min(cursorLocation, nsText.length))

        var lastWhitespaceIndex = -1
        if safeLocation > 0 {
            for i in stride(from: safeLocation - 1, through: 0, by: -1) {
                let char = nsText.character(at: i)
                if let scalar = UnicodeScalar(char), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    lastWhitespaceIndex = i
                    break
                }
            }
        }

        let tokenStart = lastWhitespaceIndex + 1
        let tokenLength = safeLocation - tokenStart

        guard tokenLength > 0 else {
            dismissSlashMenu()
            return
        }

        let token = nsText.substring(with: NSRange(location: tokenStart, length: tokenLength))
        guard token.hasPrefix("/") else {
            dismissSlashMenu()
            return
        }

        let query = String(token.dropFirst())
        // Only a plausible trigger opens the menu. A typed path
        // (`/usr/local/bin`) or any token with a slash or punctuation in it is
        // a path far more often than a command, and popping a menu over it
        // would interrupt exactly the person who is mid-way through pasting one.
        let isPlausibleTrigger = query.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard isPlausibleTrigger else {
            dismissSlashMenu()
            return
        }
        self.slashQuery = query
        self.slashTokenRange = NSRange(location: tokenStart, length: tokenLength)
        self.isSlashMenuVisible = true

        // A narrower result list is a different list: keeping the old index
        // means the highlighted row silently becomes a different command under
        // the cursor, and Enter commits something the user never aimed at.
        if query != previousSlashQuery {
            self.selectedSlashIndex = 0
            previousSlashQuery = query
        } else {
            let count = filteredSlashCommands.count
            self.selectedSlashIndex = count > 0 ? min(self.selectedSlashIndex, count - 1) : 0
        }
    }

    public func selectSlashCommand(_ item: AISlashCommandItem) {
        switch item.kind {
        case .role(let role):
            self.selectedRoleId = role.id
            self.activeRole = role
            self.activeQuickAction = AIQuickActionType(rawValue: role.id)
            removeSlashTokenFromInput()
        case .skill(let skill):
            self.activeSkill = skill
            removeSlashTokenFromInput()
        }
        dismissSlashMenu()
    }

    private func removeSlashTokenFromInput() {
        switch slashTarget {
        case .composer: removeSlashToken(from: &currentInputText)
        case .followUp: removeSlashToken(from: &refineInputText)
        }
        slashTokenRange = nil
    }

    private func removeSlashToken(from text: inout String) {
        if let tokenRange = slashTokenRange,
           let textRange = Range(tokenRange, in: text) {
            text.removeSubrange(textRange)
            return
        }

        let token = "/" + slashQuery
        if let range = text.range(of: token, options: .backwards) {
            text.removeSubrange(range)
        }
    }

    // MARK: - Initializer
    public init(
        storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "ai"),
        repository: PurahDiskRepository<AIChatSession> = PurahDiskRepository(pluginId: "ai"),
        secretStore: any SecretStore = FileSecretStore(),
        aiService: AIAssistantService = .shared,
        pluginAIBridge: PurahPluginAIBridge = .shared,
        perceptionService: AmbientPerceptionService = .shared,
        mcpClient: PurahMCPClient = .shared,
        memoryStore: PersonalMemoryStore? = nil,
        transcriptStore: AISessionTranscriptStore? = nil,
        memoryConsolidator: MemoryConsolidator? = nil
    ) {
        let resolvedMemoryStore = memoryStore ?? PersonalMemoryStore(fileStorage: repository.storage)
        let resolvedTranscriptStore = transcriptStore ?? AISessionTranscriptStore(fileStorage: repository.storage)
        let resolvedConsolidator = memoryConsolidator ?? MemoryConsolidator(store: resolvedMemoryStore)

        self.storage = storage
        self.aiService = aiService
        self.pluginAIBridge = pluginAIBridge
        self.perceptionService = perceptionService
        self.mcpClient = mcpClient
        self.memoryStore = resolvedMemoryStore
        self.transcriptStore = resolvedTranscriptStore
        self.memoryConsolidator = resolvedConsolidator
        self.repository = repository
        self.secretStore = secretStore

        if let providerStr = storage.string(forKey: "selectedProvider"),
           let provider = AIProviderKind(rawValue: providerStr) {
            self.selectedProvider = provider
        } else {
            self.selectedProvider = .appleIntelligence
        }

        // Preserve the invocation produced by the removed Ollama preset only
        // when no custom CLI is already configured. A stored custom path is a
        // later, deliberate choice and must not be rewritten by this migration.
        let storedCLIPath = storage.string(forKey: "customCLIPath")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if storage.string(forKey: "selectedCLI") == "ollama", storedCLIPath.isEmpty {
            storage.set(AICLIExecutable.custom.rawValue, forKey: "selectedCLI")

            // An absolute path, because a custom CLI is launched from one and
            // a bare "ollama" would resolve to nothing at launch time.
            if let ollama = AIAssistantService.locateExecutable(named: "ollama") {
                storage.set(ollama, forKey: "customCLIPath")
            }

            let storedArguments = storage.string(forKey: "customCLIArguments") ?? ""
            if storedArguments.isEmpty || storedArguments == "{prompt}" {
                storage.set("run llama3.2 {prompt}", forKey: "customCLIArguments")
                storage.set("inferred", forKey: "customCLIArgumentsSource")
            }
        }
        let resolvedCLI = AICLIExecutable.resolved(fromStored: storage.string(forKey: "selectedCLI"))
        self.selectedCLI = resolvedCLI

        var harnesses = CLIHarnessStore.loadAll(from: storage)
        if harnesses.isEmpty, storage.string(forKey: "customCLIArguments") != nil {
            // The pre-per-pill pair was one override shared by every pill. It
            // belongs to Custom unless the binary is that selected pill's own:
            // `/opt/homebrew/bin/codex` under Codex is Codex's row, while
            // `/Users/…/agy` under Pi was always a Custom override.
            let storedArguments = storage.string(forKey: "customCLIArguments") ?? "{prompt}"
            let inferred: Bool
            if let source = storage.string(forKey: "customCLIArgumentsSource") {
                inferred = source == "inferred"
            } else {
                // Upgrade path for templates inference already wrote before this
                // provenance flag existed. Matching a known family default is the
                // only evidence available; hand edits still become explicit on the
                // first new edit.
                let familyPath = storedCLIPath.isEmpty ? resolvedCLI.executableName : storedCLIPath
                let knownTemplate = CLITemplateProbe.knownFamily(for: familyPath)?.template
                inferred = knownTemplate != nil && storedArguments == knownTemplate
                storage.set(inferred ? "inferred" : "user", forKey: "customCLIArgumentsSource")
            }
            if !storedCLIPath.isEmpty || !storedArguments.isEmpty {
                let home = CLIHarnessStore.legacyHome(forPath: storedCLIPath, selectedCLI: resolvedCLI)
                harnesses[home.rawValue] = CLIHarnessSettings(
                    path: storedCLIPath,
                    arguments: storedArguments,
                    argumentsAreInferred: inferred
                )
                CLIHarnessStore.save(harnesses, to: storage)
            }
        } else if harnesses[AICLIExecutable.custom.rawValue] == nil,
                  !storedCLIPath.isEmpty,
                  let legacyArguments = storage.string(forKey: "customCLIArguments"),
                  let misplaced = harnesses.first(where: { key, harness in
                      guard key != AICLIExecutable.custom.rawValue,
                            let pill = AICLIExecutable(rawValue: key),
                            harness.path == storedCLIPath,
                            harness.arguments == legacyArguments else { return false }
                      // A build that shipped per-pill storage filed the
                      // shared pair under whichever pill was selected. The
                      // legacy keys still hold the original values, so an
                      // exact match plus a binary that is not that pill's own
                      // identifies the misplaced row.
                      return CLIHarnessStore.legacyHome(forPath: harness.path, selectedCLI: pill) == .custom
                  }) {
            harnesses[AICLIExecutable.custom.rawValue] = misplaced.value
            harnesses.removeValue(forKey: misplaced.key)
            CLIHarnessStore.save(harnesses, to: storage)
        }
        self.cliHarnesses = harnesses

        let resolvedRetention: PurahRetentionPeriod
        if let retStr = storage.string(forKey: "retentionPeriod"),
           let ret = PurahRetentionPeriod(rawValue: retStr) {
            resolvedRetention = ret
        } else {
            resolvedRetention = .thirtyDays
        }
        self.retentionPeriod = resolvedRetention
        self.repository.retentionPeriod = resolvedRetention

        // One-time migration: plaintext keys used to live in the plugin storage
        // (and therefore in every exported config backup).
        FileSecretStore.migrateLegacyDefaultsKey(
            "purah.plugin.ai.openAIAPIKey", to: "ai.openAIAPIKey", store: secretStore
        )
        FileSecretStore.migrateLegacyDefaultsKey(
            "purah.plugin.ai.anthropicAPIKey", to: "ai.anthropicAPIKey", store: secretStore
        )
        let loadedProfiles = AIHTTPProviderProfileStore.loadProfiles(from: storage)
        let resolvedOpenAIProfile = AIHTTPProviderProfileStore.activeProfile(
            for: .openAICompatible,
            in: loadedProfiles,
            selectedId: AIHTTPProviderProfileStore.activeProfileId(for: .openAICompatible, in: storage)
        ) ?? loadedProfiles.first(where: { $0.protocolKind == .openAICompatible })
            ?? AIHTTPProviderProfile.defaultOpenAI()
        let resolvedAnthropicProfile = AIHTTPProviderProfileStore.activeProfile(
            for: .anthropic,
            in: loadedProfiles,
            selectedId: AIHTTPProviderProfileStore.activeProfileId(for: .anthropic, in: storage)
        ) ?? loadedProfiles.first(where: { $0.protocolKind == .anthropic })
            ?? AIHTTPProviderProfile.defaultAnthropic()

        self.httpProviderProfiles = loadedProfiles
        self.activeOpenAIProfileId = resolvedOpenAIProfile.id
        self.activeAnthropicProfileId = resolvedAnthropicProfile.id
        self.openAIBaseURL = resolvedOpenAIProfile.baseURL
        self.openAIAPIKey = secretStore.secret(forKey: resolvedOpenAIProfile.secretKey) ?? ""
        self.openAIModel = resolvedOpenAIProfile.model
        self.anthropicBaseURL = resolvedAnthropicProfile.baseURL
        self.anthropicAPIKey = secretStore.secret(forKey: resolvedAnthropicProfile.secretKey) ?? ""
        self.anthropicModel = resolvedAnthropicProfile.model
        self.ollamaBaseURL = storage.string(forKey: "ollamaBaseURL") ?? "http://localhost:11434"
        self.ollamaModel = storage.string(forKey: "ollamaModel") ?? "llama3.2"
        self.cliModel = storage.string(forKey: "cliModel") ?? ""

        if storage.string(forKey: "isDecomposed") != nil {
            self.isDecomposed = storage.bool(forKey: "isDecomposed")
        } else {
            self.isDecomposed = false
        }

        let savedMaxRoles = storage.int(forKey: "maxRailRoles")
        self.maxRailRoles = savedMaxRoles > 0 ? min(max(savedMaxRoles, 2), 8) : 4

        let resolvedPresets: [AIRolePreset]
        if let presets = storage.codable(forKey: "rolePresets", as: [AIRolePreset].self) {
            resolvedPresets = presets
        } else {
            resolvedPresets = AIRolePreset.defaultPresets
        }
        self.rolePresets = resolvedPresets

        if let actions = storage.codable(forKey: "enabledActions", as: [AIQuickActionType].self) {
            self.enabledActions = actions
        } else {
            self.enabledActions = resolvedPresets.filter(\.isEnabled).compactMap { AIQuickActionType(rawValue: $0.id) }
        }

        self.selectedRoleId = storage.string(forKey: "selectedRoleId") ?? (resolvedPresets.first?.id ?? "translate")
        if let toneStr = storage.string(forKey: "selectedPolishTone"),
           let tone = AIPolishTone(rawValue: toneStr) {
            self.selectedPolishTone = tone
        } else {
            self.selectedPolishTone = .concise
        }

        if let transStr = storage.string(forKey: "translateTargetLanguage"),
           let lang = AITargetLanguage(rawValue: transStr) {
            self.translateTargetLanguage = lang
        } else {
            self.translateTargetLanguage = .auto
        }

        if let polishStr = storage.string(forKey: "polishTargetLanguage"),
           let lang = AITargetLanguage(rawValue: polishStr) {
            self.polishTargetLanguage = lang
        } else {
            self.polishTargetLanguage = .auto
        }

        if let storedSkills = storage.codable(forKey: "skillConfig", as: AIBuiltInSkillConfig.self) {
            self.skillConfig = storedSkills
        } else {
            self.skillConfig = AIBuiltInSkillConfig()
        }

        if let storedMCP = storage.codable(forKey: "mcpServers", as: [AIMCPServerConfig].self) {
            self.mcpServers = storedMCP
        } else {
            self.mcpServers = []
        }

        self.contextPreferences = storage.codable(
            forKey: "contextPreferences",
            as: AIContextPreferences.self
        ) ?? AIContextPreferences()

        let autoPerceptionEnabled: Bool
        if storage.string(forKey: "isAutoScreenPerceptionEnabled") != nil {
            autoPerceptionEnabled = storage.bool(forKey: "isAutoScreenPerceptionEnabled")
        } else {
            autoPerceptionEnabled = true
        }
        self.isAutoScreenPerceptionEnabled = autoPerceptionEnabled
        self.isScreenContextAttached = autoPerceptionEnabled

        if storage.string(forKey: "isLongTermMemoryEnabled") != nil {
            self.isLongTermMemoryEnabled = storage.bool(forKey: "isLongTermMemoryEnabled")
        } else {
            self.isLongTermMemoryEnabled = true
        }
        self.personalMemories = resolvedMemoryStore.activeItems()
        self.episodicDigests = resolvedMemoryStore.episodicDigests()

        if let storedModels = storage.codable(forKey: "fetchedModels", as: [String: [String]].self) {
            var loaded: [AIProviderKind: [String]] = [:]
            for (k, v) in storedModels {
                if let provider = AIProviderKind(rawValue: k) {
                    loaded[provider] = v
                }
            }
            self.fetchedModels = loaded
        } else {
            self.fetchedModels = [:]
        }

        if let storedAllowed = storage.codable(forKey: "allowedFilePaths", as: [String].self) {
            self.allowedFilePaths = Set(storedAllowed)
        } else {
            self.allowedFilePaths = []
        }

        self.localSkills = LocalSkillDiscoveryService.shared.scanSkills(config: self.skillConfig)

        if repository.defaultRemoveAssociatedFiles == nil {
            let fileStorage = repository.storage
            repository.defaultRemoveAssociatedFiles = { item in
                resolvedTranscriptStore.deleteTranscript(sessionId: item.id)
                let root = fileStorage.rootDirectory.resolvingSymlinksInPath().standardizedFileURL.path
                for path in item.assetPaths {
                    let candidate = URL(fileURLWithPath: path)
                        .resolvingSymlinksInPath()
                        .standardizedFileURL
                        .path
                    if candidate.hasPrefix(root + "/") {
                        try? FileManager.default.removeItem(atPath: candidate)
                    }
                }
            }
        }

        for existing in repository.items where !existing.messages.isEmpty {
            resolvedTranscriptStore.saveMessages(existing.messages, sessionId: existing.id)
        }

        self.sessions = repository.items
        pruneExpiredSessions()

        if let first = self.sessions.first {
            self.activeSessionId = first.id
        } else {
            let initialSession = AIChatSession(
                id: UUID().uuidString,
                title: "New Chat",
                messages: [],
                createdAt: Date(),
                updatedAt: Date(),
                isFavorite: false,
                providerKind: self.selectedProvider
            )
            repository.insert(initialSession, at: 0)
            self.sessions = repository.items
            self.activeSessionId = initialSession.id
        }

        finalizeColdStartTranscriptSplit()
    }

    // MARK: - File Permission Helpers
    public func isPathAllowed(_ path: String) -> Bool {
        if allowedFilePaths.contains(path) { return true }
        for allowed in allowedFilePaths {
            let prefix = allowed.hasSuffix("/") ? allowed : allowed + "/"
            if path.hasPrefix(prefix) { return true }
        }
        return false
    }

    public func allowPath(_ path: String) {
        allowedFilePaths.insert(path)
        storage.setCodable(Array(allowedFilePaths), forKey: "allowedFilePaths")
    }

    public func allowFolder(for path: String) {
        let parent = (path as NSString).deletingLastPathComponent
        allowedFilePaths.insert(parent)
        storage.setCodable(Array(allowedFilePaths), forKey: "allowedFilePaths")
    }

    public func approvePendingPermission(allowFolder: Bool) {
        guard let req = pendingPermissionRequest else { return }
        for path in req.paths {
            if allowFolder {
                self.allowFolder(for: path)
            } else {
                self.allowPath(path)
            }
        }
        self.pendingPermissionRequest = nil
        if activeSkill == nil { activeSkill = req.activeSkill }
        sendPrompt(
            req.prompt,
            quickAction: nil,
            role: req.role,
            originalSelection: req.originalSelection,
            includeHistory: req.includeHistory,
            bypassFileCheck: true,
            skipFileEnrichment: false
        )
    }

    public func denyPendingPermission() {
        guard let req = pendingPermissionRequest else { return }
        self.pendingPermissionRequest = nil
        sendPrompt(
            req.prompt,
            quickAction: nil,
            role: req.role,
            originalSelection: req.originalSelection,
            includeHistory: req.includeHistory,
            bypassFileCheck: true,
            skipFileEnrichment: true
        )
    }

    // MARK: - Lifecycle Mount & Unmount
    public func mount(store: PurahWorkspaceStore) {
        self.boundStore = store
        self.isDecomposed = store._isAIDecomposed
        self.maxRailRoles = store.aiMaxRailRoles
        self.rolePresets = store._aiRolePresets
        self.enabledActions = store._aiRolePresets.filter(\.isEnabled).compactMap { AIQuickActionType(rawValue: $0.id) }
        self.localSkills = LocalSkillDiscoveryService.shared.scanSkills(config: self.skillConfig)
        refreshCapturedSelection()
        bindPermissionBridge()

        if selectedProvider == .httpOpenAI || selectedProvider == .httpOllama {
            Task { [weak self] in
                await self?.fetchModelsForCurrentProvider()
            }
        }
    }

    /// Routes the agent's own permission gates into this state.
    ///
    /// The bridge starts on mount and stops on unmount, so a disabled or
    /// unmounted plugin leaves no listener behind (AGENTS.md §3, polling and
    /// lifecycle suspension).
    private func bindPermissionBridge() {
        let bridge = AIPermissionBridge.shared
        bridge.onRequest = { [weak self] request in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingToolPermission = request
                // Bring the drawer forward: a gate the user never sees is a
                // hung agent, and the hook is blocking on this answer.
                self.boundStore?.activateDrawer(podId: "ai")
            }
        }
        bridge.start()
    }

    // MARK: - Tool Permission Decisions

    public func resolveToolPermission(_ decision: AIPermissionBridge.Decision) {
        guard let request = pendingToolPermission else { return }
        pendingToolPermission = nil
        AIPermissionBridge.shared.resolve(request.id, decision: decision)
    }

    public func unmount(store: PurahWorkspaceStore) {
        stopStreaming()
        AIPermissionBridge.shared.onRequest = nil
        AIPermissionBridge.shared.stop()
        pendingToolPermission = nil
        let client = mcpClient
        Task {
            await client.shutdown()
        }
        save()
        if boundStore === store {
            boundStore = nil
        }
    }

    public func save() {
        storage.set(selectedProvider.rawValue, forKey: "selectedProvider")
        storage.set(selectedCLI.rawValue, forKey: "selectedCLI")
        storage.set(customCLIPath, forKey: "customCLIPath")
        storage.set(customCLIArguments, forKey: "customCLIArguments")
        storage.set(
            customCLIArgumentsAreInferred ? "inferred" : "user",
            forKey: "customCLIArgumentsSource"
        )
        storage.set(retentionPeriod.rawValue, forKey: "retentionPeriod")
        storage.set(openAIBaseURL, forKey: "openAIBaseURL")
        let openAIProfile = activeHTTPProfile(for: .openAICompatible)
        secretStore.setSecret(openAIAPIKey, forKey: openAIProfile.secretKey)
        storage.set(openAIModel, forKey: "openAIModel")
        storage.set(anthropicBaseURL, forKey: "anthropicBaseURL")
        let anthropicProfile = activeHTTPProfile(for: .anthropic)
        secretStore.setSecret(anthropicAPIKey, forKey: anthropicProfile.secretKey)
        storage.set(anthropicModel, forKey: "anthropicModel")
        storage.set(ollamaBaseURL, forKey: "ollamaBaseURL")
        storage.set(ollamaModel, forKey: "ollamaModel")
        storage.set(cliModel, forKey: "cliModel")
        AIHTTPProviderProfileStore.saveProfiles(httpProviderProfiles, to: storage)
        AIHTTPProviderProfileStore.setActiveProfileId(activeOpenAIProfileId, for: .openAICompatible, in: storage)
        AIHTTPProviderProfileStore.setActiveProfileId(activeAnthropicProfileId, for: .anthropic, in: storage)
        storage.set(isDecomposed, forKey: "isDecomposed")
        storage.set(maxRailRoles, forKey: "maxRailRoles")
        storage.set(selectedRoleId, forKey: "selectedRoleId")
        storage.set(selectedPolishTone.rawValue, forKey: "selectedPolishTone")
        storage.set(translateTargetLanguage.rawValue, forKey: "translateTargetLanguage")
        storage.set(polishTargetLanguage.rawValue, forKey: "polishTargetLanguage")
        storage.setCodable(skillConfig, forKey: "skillConfig")
        storage.setCodable(mcpServers, forKey: "mcpServers")
        storage.setCodable(contextPreferences, forKey: "contextPreferences")
        storage.set(isAutoScreenPerceptionEnabled, forKey: "isAutoScreenPerceptionEnabled")
        storage.set(isLongTermMemoryEnabled, forKey: "isLongTermMemoryEnabled")
        storage.setCodable(rolePresets, forKey: "rolePresets")
        storage.setCodable(enabledActions, forKey: "enabledActions")
        var rawModels: [String: [String]] = [:]
        for (provider, models) in fetchedModels {
            rawModels[provider.rawValue] = models
        }
        storage.setCodable(rawModels, forKey: "fetchedModels")
        flushLoadedTranscriptsAndSyncIndex()
    }

    private func finalizeColdStartTranscriptSplit() {
        var didMutateIndex = false
        var startupSessions: [AIChatSession] = []

        for var item in repository.items {
            if item.id == activeSessionId {
                if item.messages.isEmpty,
                   let hydrated = transcriptStore.loadMessages(sessionId: item.id),
                   !hydrated.isEmpty {
                    item.messages = hydrated
                    item.messageCount = hydrated.count
                    item.cachedAnsweredModels = item.answeredModels
                    item.cachedAssetPaths = item.assetPaths
                    repository.update(item)
                    didMutateIndex = true
                } else if !item.messages.isEmpty {
                    item.messageCount = item.messages.count
                    item.cachedAnsweredModels = item.answeredModels
                    item.cachedAssetPaths = item.assetPaths
                    transcriptStore.saveMessages(item.messages, sessionId: item.id)
                }
                startupSessions.append(item)
            } else {
                if !item.messages.isEmpty {
                    transcriptStore.saveMessages(item.messages, sessionId: item.id)
                    let dehydrated = item.dehydratedMetadataCopy()
                    repository.update(dehydrated)
                    didMutateIndex = true
                    startupSessions.append(dehydrated)
                } else {
                    startupSessions.append(item)
                }
            }
        }

        if didMutateIndex {
            repository.saveToDisk()
        }
        self.sessions = startupSessions
    }

    private func flushLoadedTranscriptsAndSyncIndex() {
        for session in sessions {
            if !session.messages.isEmpty {
                transcriptStore.saveMessages(session.messages, sessionId: session.id)
            }
            if session.id == activeSessionId {
                var synced = session
                synced.messageCount = session.effectiveMessageCount
                synced.cachedAnsweredModels = session.answeredModels
                synced.cachedAssetPaths = session.assetPaths
                repository.update(synced)
            } else {
                repository.update(session.dehydratedMetadataCopy())
            }
        }
        repository.saveToDisk()
    }

    public func persistSession(_ session: AIChatSession) {
        var updated = session
        updated.messageCount = session.effectiveMessageCount
        updated.cachedAnsweredModels = session.answeredModels
        updated.cachedAssetPaths = session.assetPaths

        if !updated.messages.isEmpty {
            transcriptStore.saveMessages(updated.messages, sessionId: updated.id)
        }
        if let idx = sessions.firstIndex(where: { $0.id == updated.id }) {
            sessions[idx] = updated
        }
        if updated.id == activeSessionId {
            repository.update(updated)
        } else {
            repository.update(updated.dehydratedMetadataCopy())
        }
    }

    @discardableResult
    public func hydrateSessionIfNeeded(id: String) -> [AIChatMessage] {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else {
            return transcriptStore.loadMessages(sessionId: id) ?? []
        }
        if !sessions[idx].messages.isEmpty {
            return sessions[idx].messages
        }
        if let loaded = transcriptStore.loadMessages(sessionId: id), !loaded.isEmpty {
            sessions[idx].messages = loaded
            sessions[idx].messageCount = loaded.count
            sessions[idx].cachedAnsweredModels = sessions[idx].answeredModels
            sessions[idx].cachedAssetPaths = sessions[idx].assetPaths
            return loaded
        }
        return []
    }

    public func sessionMatchesSearchQuery(_ session: AIChatSession, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if session.title.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        if let summary = session.rollingSummary, summary.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        if !session.messages.isEmpty {
            return session.messages.contains { $0.content.localizedCaseInsensitiveContains(trimmed) }
        }
        return transcriptStore.transcriptContains(sessionId: session.id, query: trimmed)
    }

    private func mergeHydratedMessages(into repoItems: [AIChatSession]) -> [AIChatSession] {
        let hydratedById = Dictionary(
            uniqueKeysWithValues: sessions.filter { !$0.messages.isEmpty }.map { ($0.id, $0.messages) }
        )
        return repoItems.map { item in
            guard item.messages.isEmpty, let loaded = hydratedById[item.id] else { return item }
            var copy = item
            copy.messages = loaded
            copy.messageCount = loaded.count
            return copy
        }
    }

    private func distillSessionIfSubstantive(_ session: AIChatSession) {
        guard isLongTermMemoryEnabled else { return }
        let inMemoryMessages = sessions.first(where: { $0.id == session.id })?.messages ?? []
        let resolvedMessages: [AIChatMessage]
        if !inMemoryMessages.isEmpty {
            resolvedMessages = inMemoryMessages
        } else if !session.messages.isEmpty {
            resolvedMessages = session.messages
        } else {
            resolvedMessages = transcriptStore.loadMessages(sessionId: session.id) ?? []
        }
        guard let digest = PersonalMemoryStore.makeEpisodicDigest(
            from: session,
            messages: resolvedMessages
        ) else {
            return
        }
        memoryStore.saveEpisodicDigest(digest)
    }

    /// A session nobody has written to yet. It is a placeholder for "the next
    /// conversation", not a conversation, so at most one may exist.
    public func isUnusedPlaceholder(_ session: AIChatSession) -> Bool {
        session.effectiveMessageCount == 0
            && session.messages.isEmpty
            && !session.isFavorite
            && (session.title == Self.defaultSessionTitle || session.title.isEmpty)
    }

    public static let defaultSessionTitle = "New Chat"

    public func createNewSession() {
        for existing in sessions where !existing.messages.isEmpty {
            transcriptStore.saveMessages(existing.messages, sessionId: existing.id)
        }

        // Every tap of "+" used to insert another session, so the history
        // filled with identical "New Chat · 0 消息" rows that nothing could
        // tell apart. Replacing the untouched placeholder keeps one.
        for session in sessions where isUnusedPlaceholder(session) {
            transcriptStore.deleteTranscript(sessionId: session.id)
            repository.remove(id: session.id)
        }

        let newSession = AIChatSession(
            id: UUID().uuidString,
            title: Self.defaultSessionTitle,
            messages: [],
            createdAt: Date(),
            updatedAt: Date(),
            isFavorite: false,
            providerKind: selectedProvider
        )
        repository.insert(newSession, at: 0)
        self.sessions = mergeHydratedMessages(into: repository.items)
        self.activeSessionId = newSession.id
        self.isEditingSource = false
        self.inputText = ""
        discardStagedAttachmentFiles(self.stagedAttachments)
        self.stagedAttachments.removeAll()
    }

    public func switchSession(to id: String) {
        guard let targetIdx = sessions.firstIndex(where: { $0.id == id }) else { return }
        let previousId = activeSessionId
        if previousId != id,
           let prevIdx = sessions.firstIndex(where: { $0.id == previousId }) {
            if !sessions[prevIdx].messages.isEmpty {
                transcriptStore.saveMessages(sessions[prevIdx].messages, sessionId: previousId)
            }
            repository.update(sessions[prevIdx].dehydratedMetadataCopy())
        }

        _ = hydrateSessionIfNeeded(id: id)
        self.activeSessionId = id
        self.isEditingSource = false
        repository.update(sessions[targetIdx])
    }

    public func toggleFavoriteSession(id: String) {
        repository.toggleFavorite(id: id)
        self.sessions = mergeHydratedMessages(into: repository.items)
    }

    public func renameSession(id: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = sessions.firstIndex(where: { $0.id == id }) {
            sessions[idx].title = trimmed
            sessions[idx].updatedAt = Date()
            persistSession(sessions[idx])
        }
    }

    public func promoteOutputToSource(_ outputText: String) {
        currentInputText = outputText
        capturedSelection = outputText
    }

    public func deleteSession(id: String) {
        transcriptStore.deleteTranscript(sessionId: id)
        repository.remove(id: id)
        self.sessions = mergeHydratedMessages(into: repository.items)
        if activeSessionId == id {
            if let first = self.sessions.first {
                switchSession(to: first.id)
            } else {
                createNewSession()
            }
        }
    }

    public func pruneExpiredSessions(now: Date = Date()) {
        if retentionPeriod != .never {
            let candidates = repository.items.filter {
                !$0.isFavorite && retentionPeriod.isExpired(timestamp: $0.timestamp, now: now)
            }
            var didDistill = false
            for expired in candidates {
                distillSessionIfSubstantive(expired)
                transcriptStore.deleteTranscript(sessionId: expired.id)
                didDistill = true
            }
            if didDistill {
                refreshMemorySnapshot()
            }
        }

        repository.cleanExpired(retention: retentionPeriod, now: now)
        self.sessions = mergeHydratedMessages(into: repository.items)
        if !sessions.contains(where: { $0.id == activeSessionId }) {
            if let first = sessions.first {
                switchSession(to: first.id)
            } else {
                createNewSession()
            }
        }
        collapseUnusedPlaceholders()
    }

    /// Keeps one "New Chat" placeholder and removes the rest.
    public func collapseUnusedPlaceholders() {
        let placeholders = sessions.filter(isUnusedPlaceholder)
        guard placeholders.count > 1 else { return }
        let keep = placeholders.contains(where: { $0.id == activeSessionId })
            ? activeSessionId
            : placeholders[0].id
        for session in placeholders where session.id != keep {
            transcriptStore.deleteTranscript(sessionId: session.id)
            repository.remove(id: session.id)
        }
        self.sessions = mergeHydratedMessages(into: repository.items)
    }

    public func clearUnstarredSessions() {
        let unstarred = repository.items.filter { !$0.isFavorite }
        var didDistill = false
        for item in unstarred {
            distillSessionIfSubstantive(item)
            transcriptStore.deleteTranscript(sessionId: item.id)
            didDistill = true
        }
        if didDistill {
            refreshMemorySnapshot()
        }

        repository.clearAll(keepFavorites: true)
        self.sessions = mergeHydratedMessages(into: repository.items)
        if !sessions.contains(where: { $0.id == activeSessionId }) {
            if let first = sessions.first {
                switchSession(to: first.id)
            } else {
                createNewSession()
            }
        }
    }

    public func refreshMemorySnapshot() {
        self.personalMemories = memoryStore.activeItems()
        self.episodicDigests = memoryStore.episodicDigests()
    }

    public func waitForPendingMemoryConsolidation() async {
        await lastMemoryConsolidationTask?.value
    }

    public func undoMemoryReceipt(for messageId: UUID) {
        for sIdx in sessions.indices {
            if sessions[sIdx].messages.isEmpty,
               let loaded = transcriptStore.loadMessages(sessionId: sessions[sIdx].id) {
                sessions[sIdx].messages = loaded
            }
            guard let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageId }),
                  var receipt = sessions[sIdx].messages[mIdx].memoryReceipt,
                  !receipt.isReverted else {
                continue
            }
            memoryStore.revert(receipt)
            receipt.isReverted = true
            sessions[sIdx].messages[mIdx].memoryReceipt = receipt
            sessions[sIdx].updatedAt = Date()
            persistSession(sessions[sIdx])
            refreshMemorySnapshot()
            return
        }
    }

    @discardableResult
    public func addManualMemory(
        category: PersonalMemoryCategory,
        content: String,
        isPinned: Bool = false
    ) -> PersonalMemoryItem? {
        let added = memoryStore.addManual(
            category: category,
            content: content,
            isPinned: isPinned
        )
        refreshMemorySnapshot()
        return added
    }

    public func updatePersonalMemory(
        id: String,
        content: String,
        category: PersonalMemoryCategory? = nil
    ) {
        _ = memoryStore.updateContent(id: id, content: content, category: category)
        refreshMemorySnapshot()
    }

    public func togglePinPersonalMemory(id: String) {
        _ = memoryStore.togglePin(id: id)
        refreshMemorySnapshot()
    }

    public func deletePersonalMemory(id: String) {
        memoryStore.delete(id: id)
        refreshMemorySnapshot()
    }

    public func clearAllPersonalMemories() {
        memoryStore.clearAll()
        refreshMemorySnapshot()
    }

    public func exportMemoriesMarkdown() -> String {
        memoryStore.exportMarkdown()
    }

    // MARK: - Custom Role Presets Management
    public func addCustomRole(title: String, systemIcon: String = "sparkles", systemPrompt: String, isTransform: Bool = false) {
        let id = "role-\(UUID().uuidString.prefix(8).lowercased())"
        let newRole = AIRolePreset(
            id: id,
            title: title,
            systemIcon: systemIcon,
            systemPrompt: systemPrompt,
            isTransform: isTransform,
            isEnabled: true,
            isBuiltIn: false
        )
        rolePresets.append(newRole)
        save()
    }

    public func updateRole(_ role: AIRolePreset) {
        if let idx = rolePresets.firstIndex(where: { $0.id == role.id }) {
            rolePresets[idx] = role
            save()
        }
    }

    public func deleteRole(id: String) {
        if let idx = rolePresets.firstIndex(where: { $0.id == id }) {
            if rolePresets[idx].isBuiltIn {
                resetBuiltInRolePrompt(id: id)
            } else {
                rolePresets.remove(at: idx)
                save()
            }
        }
    }

    public func resetBuiltInRolePrompt(id: String) {
        if let defaultRole = AIRolePreset.defaultPresets.first(where: { $0.id == id }),
           let idx = rolePresets.firstIndex(where: { $0.id == id }) {
            rolePresets[idx].title = defaultRole.title
            rolePresets[idx].systemIcon = defaultRole.systemIcon
            rolePresets[idx].systemPrompt = defaultRole.systemPrompt
            rolePresets[idx].isTransform = defaultRole.isTransform
            save()
        }
    }

    // MARK: - Local Skills Management
    public func rescanLocalSkills() {
        self.localSkills = LocalSkillDiscoveryService.shared.scanSkills(config: self.skillConfig)
    }

    public func toggleSkillEnabled(id: String) {
        if let idx = skillConfig.disabledSkillIds.firstIndex(of: id) {
            skillConfig.disabledSkillIds.remove(at: idx)
        } else {
            skillConfig.disabledSkillIds.append(id)
        }
        if let skillIdx = localSkills.firstIndex(where: { $0.id == id }) {
            localSkills[skillIdx].isEnabled = !skillConfig.disabledSkillIds.contains(id)
        }
        if activeSkill?.id == id && skillConfig.disabledSkillIds.contains(id) {
            activeSkill = nil
        }
    }

    public func addCustomSkillDirectory(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !skillConfig.customSkillDirectories.contains(trimmed) else { return }
        skillConfig.customSkillDirectories.append(trimmed)
    }

    public func removeCustomSkillDirectory(_ path: String) {
        skillConfig.customSkillDirectories.removeAll(where: { $0 == path })
    }

    // MARK: - MCP Servers Management
    public func addMCPServer(
        name: String,
        command: String,
        arguments: String = "",
        envJSON: String = "{}",
        isEnabled: Bool = true
    ) {
        let server = AIMCPServerConfig(
            id: UUID().uuidString,
            name: name,
            command: command,
            arguments: arguments,
            envJSON: envJSON,
            isEnabled: isEnabled
        )
        mcpServers.append(server)
        save()
        let client = mcpClient
        Task { await client.invalidateCache() }
    }

    public func updateMCPServer(_ server: AIMCPServerConfig) {
        if let idx = mcpServers.firstIndex(where: { $0.id == server.id }) {
            mcpServers[idx] = server
            mcpDiscoveryErrors.removeValue(forKey: server.id)
            save()
            let client = mcpClient
            Task { await client.invalidateCache() }
        }
    }

    public func deleteMCPServer(id: String) {
        if let idx = mcpServers.firstIndex(where: { $0.id == id }) {
            mcpServers.remove(at: idx)
            mcpDiscoveryCounts.removeValue(forKey: id)
            mcpDiscoveryErrors.removeValue(forKey: id)
            discoveringMCPServerIds.remove(id)
            save()
            let client = mcpClient
            Task { await client.invalidateCache() }
        }
    }

    /// Connects to one configured MCP server (`stdio` or Streamable HTTP) and discovers its tools.
    public func discoverMCPTools(for server: AIMCPServerConfig) async {
        guard !discoveringMCPServerIds.contains(server.id) else { return }
        discoveringMCPServerIds.insert(server.id)
        mcpDiscoveryErrors.removeValue(forKey: server.id)
        defer { discoveringMCPServerIds.remove(server.id) }

        do {
            let tools = try await mcpClient.listTools(for: server, forceRefresh: true)
            mcpDiscoveryCounts[server.id] = tools.count
        } catch {
            mcpDiscoveryCounts.removeValue(forKey: server.id)
            mcpDiscoveryErrors[server.id] = error.localizedDescription
        }
    }

    /// Reads one enabled workspace pod's live read-only contribution for `purah_read_workspace_pod`.
    public func readWorkspacePodContribution(podId: String) -> PurahAIContextContribution? {
        let canonical = podId.lowercased() == "reminders" ? "todo" : podId
        guard contextPreferences.isPluginEnabled(canonical) else { return nil }

        if let store = boundStore,
           let direct = pluginAIBridge.contextContribution(for: canonical, store: store) {
            return direct
        }

        let snapshot = workspaceContextSnapshot(store: boundStore)
        if let source = AIContextSnapshot.Source.from(podId: canonical),
           let section = snapshot.sections.first(where: { $0.source == source }),
           !section.lines.isEmpty {
            return PurahAIContextContribution(
                podId: canonical,
                displayTitle: section.heading,
                summary: "",
                items: section.lines
            )
        }
        return snapshot.pluginContributions.first(where: { $0.podId == canonical })
    }

    @discardableResult
    public func importMCPServersFromLocalConfig() -> Int {
        var importedCount = 0
        let fileManager = FileManager.default
        let home = NSHomeDirectory()

        let candidatePaths = [
            (home as NSString).appendingPathComponent(".claude/claude_desktop_config.json"),
            (home as NSString).appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"),
            (home as NSString).appendingPathComponent(".config/optimus/optimus.jsonc"),
            (home as NSString).appendingPathComponent(".config/optimus/optimus.json")
        ]

        for path in candidatePaths {
            guard fileManager.fileExists(atPath: path),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let rawString = String(data: data, encoding: .utf8) else {
                continue
            }

            let cleanedString: String
            if path.hasSuffix(".jsonc") {
                let lines = rawString.components(separatedBy: .newlines)
                let strippedLines = lines.map { line -> String in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("//") { return "" }
                    return line
                }
                cleanedString = strippedLines.joined(separator: "\n")
            } else {
                cleanedString = rawString
            }

            guard let jsonData = cleanedString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                continue
            }

            let mcpDict = (json["mcpServers"] as? [String: Any]) ?? (json["mcp"] as? [String: Any])
            guard let serversDict = mcpDict else { continue }

            for (serverName, val) in serversDict {
                guard let config = val as? [String: Any] else { continue }
                let cmd = (config["command"] as? String) ?? ""
                guard !cmd.isEmpty else { continue }

                if mcpServers.contains(where: { $0.name.lowercased() == serverName.lowercased() }) {
                    continue
                }

                let args: String
                if let argsArray = config["args"] as? [String] {
                    args = argsArray.joined(separator: " ")
                } else if let argsStr = config["args"] as? String {
                    args = argsStr
                } else {
                    args = ""
                }

                let envString: String
                if let envObj = config["env"] as? [String: Any],
                   let envData = try? JSONSerialization.data(withJSONObject: envObj, options: []),
                   let envStr = String(data: envData, encoding: .utf8) {
                    envString = envStr
                } else {
                    envString = "{}"
                }

                let newServer = AIMCPServerConfig(
                    id: UUID().uuidString,
                    name: serverName,
                    command: cmd,
                    arguments: args,
                    envJSON: envString,
                    isEnabled: true
                )
                mcpServers.append(newServer)
                importedCount += 1
            }
        }

        if importedCount > 0 {
            save()
            let client = mcpClient
            Task { await client.invalidateCache() }
        }
        return importedCount
    }

    // MARK: - Model Discovery
    public func availableModels(for provider: AIProviderKind) -> [String] {
        if let fetched = fetchedModels[provider], !fetched.isEmpty {
            return fetched
        }
        switch provider {
        case .httpOpenAI:
            return ["gpt-4o", "gpt-4o-mini", "o1", "o3-mini", "gpt-4-turbo"]
        case .httpAnthropic:
            return ["claude-sonnet-4-20250514", "claude-3-7-sonnet-latest", "claude-3-5-sonnet-latest", "claude-3-5-haiku-latest", "claude-3-opus-latest"]
        case .httpOllama:
            return ["llama3.2", "llama3.1", "qwen2.5-coder", "deepseek-r1", "mistral", "phi3"]
        case .appleIntelligence:
            return ["apple-intelligence-on-device"]
        case .localCLI:
            return ["default"]
        }
    }

    public func fetchModelsForCurrentProvider() async {
        isFetchingModels = true
        fetchModelsStatusMessage = nil
        let provider = selectedProvider
        let openAIProfile = activeHTTPProfile(for: .openAICompatible)
        let anthropicProfile = activeHTTPProfile(for: .anthropic)
        let baseURL: String = {
            switch provider {
            case .httpOpenAI: return openAIProfile.baseURL
            case .httpOllama: return ollamaBaseURL
            case .httpAnthropic: return anthropicProfile.baseURL
            default: return ""
            }
        }()
        let apiKey: String = {
            switch provider {
            case .httpOpenAI: return self.apiKey(for: openAIProfile)
            case .httpAnthropic: return self.apiKey(for: anthropicProfile)
            default: return ""
            }
        }()

        do {
            let models = try await AIAssistantService.shared.fetchAvailableModels(
                provider: provider,
                baseURL: baseURL,
                apiKey: apiKey
            )
            fetchedModels[provider] = models
            if !models.isEmpty {
                switch provider {
                case .httpOpenAI:
                    if openAIModel.isEmpty || openAIModel == "gpt-4o-mini" || !models.contains(openAIModel) {
                        openAIModel = models[0]
                    }
                case .httpOllama:
                    if ollamaModel.isEmpty || !models.contains(ollamaModel) {
                        ollamaModel = models[0]
                    }
                case .httpAnthropic:
                    if anthropicModel.isEmpty || !models.contains(anthropicModel) {
                        anthropicModel = models[0]
                    }
                default:
                    break
                }
            }
            var rawModels: [String: [String]] = [:]
            for (p, m) in fetchedModels {
                rawModels[p.rawValue] = m
            }
            storage.setCodable(rawModels, forKey: "fetchedModels")
            save()
            fetchModelsStatusMessage = "Found \(models.count) models"
        } catch {
            fetchModelsStatusMessage = "Failed: \(AINetworkDiagnosis.message(for: error))"
        }
        isFetchingModels = false
    }

    public func refreshCapturedSelection() {
        if let captured = AIAssistantService.shared.captureFrontmostSelection() {
            self.capturedSelection = captured.text
            self.capturedSourceApp = captured.sourceApp
        } else {
            self.capturedSelection = nil
            self.capturedSourceApp = nil
        }
    }

    /// Captures lightweight L1 external-window metadata when the AI drawer opens
    /// for `.assistant` / `.interpreter` roles. Zero work runs for `.transform` roles.
    public func refreshLightScreenContext(for role: AIRolePreset? = nil) {
        let effectiveRole = role ?? selectedRole
        let policy = AIRoleCapabilityPolicy.resolve(for: effectiveRole)
        guard policy.attachesLightScreenContext else { return }
        guard isAutoScreenPerceptionEnabled else { return }
        if liveScreenContext?.level == .visualL2 {
            return
        }
        screenCaptureErrorMessage = nil
        liveScreenContext = perceptionService.captureLightContext(allowAXSelection: true)
    }

    /// Strips any L2 screenshot / OCR from `liveScreenContext`, returning cleanly to L1 metadata.
    public func clearVisualCapture() {
        if let existing = liveScreenContext {
            if let imagePath = existing.capturedImagePath {
                stagedAttachments.removeAll { $0.filePath == imagePath }
            }
            liveScreenContext = existing.strippingVisualCapture()
        }
        screenCaptureErrorMessage = nil
    }

    /// On-demand L2 capture of the active external window (ScreenCaptureKit + Vision OCR).
    /// When the active provider uses `.inlineImage`, the screenshot is attached inline on send.
    public func captureCurrentWindowVisual() async {
        guard !isCapturingWindowVisual else { return }
        isCapturingWindowVisual = true
        screenCaptureErrorMessage = nil
        defer { isCapturingWindowVisual = false }

        do {
            let captured = try await perceptionService.captureActiveWindowVisual()
            liveScreenContext = captured
            isScreenContextAttached = true
        } catch {
            screenCaptureErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Prompt Execution & Streaming
    public func latestAssistantMessage(for roleId: String) -> AIChatMessage? {
        activeSession?.messages.last(where: {
            $0.role == .assistant && ($0.roleId == roleId || $0.quickAction?.id == roleId)
        })
    }

    public func latestUserMessage(for roleId: String) -> AIChatMessage? {
        activeSession?.messages.last(where: {
            $0.role == .user && ($0.roleId == roleId || $0.quickAction?.id == roleId)
        })
    }

    /// Toggles a Markdown checklist line (`- [ ]` <-> `- [x]`) directly inside an assistant
    /// message in the active session and persists the updated session.
    public func toggleChecklistLine(at lineIndex: Int, inMessageId messageId: UUID, displayedText: String? = nil) {
        guard let sessionId = activeSession?.id,
              let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
              let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageId }) else {
            return
        }
        let rawContent = sessions[sIdx].messages[mIdx].content
        var rawLines = rawContent.components(separatedBy: "\n")

        if rawLines.indices.contains(lineIndex),
           let toggled = QuickNotesMarkdownHelper.togglingChecklist(in: rawLines[lineIndex]) {
            let matchesDisplayed: Bool = {
                guard let displayed = displayedText else { return true }
                let displayedLines = displayed.components(separatedBy: "\n")
                return displayedLines.indices.contains(lineIndex) && displayedLines[lineIndex] == rawLines[lineIndex]
            }()
            if matchesDisplayed {
                rawLines[lineIndex] = toggled
                sessions[sIdx].messages[mIdx].content = rawLines.joined(separator: "\n")
                sessions[sIdx].updatedAt = Date()
                persistSession(sessions[sIdx])
                return
            }
        }

        // Fallback when a stripped action fence shifted line indices: match the line text.
        if let displayed = displayedText {
            let displayedLines = displayed.components(separatedBy: "\n")
            if displayedLines.indices.contains(lineIndex),
               let matchIdx = rawLines.firstIndex(of: displayedLines[lineIndex]),
               let toggled = QuickNotesMarkdownHelper.togglingChecklist(in: rawLines[matchIdx]) {
                rawLines[matchIdx] = toggled
                sessions[sIdx].messages[mIdx].content = rawLines.joined(separator: "\n")
                sessions[sIdx].updatedAt = Date()
                persistSession(sessions[sIdx])
            }
        }
    }

    public func sendPrompt(
        _ prompt: String,
        quickAction: AIQuickActionType? = nil,
        role: AIRolePreset? = nil,
        originalSelection: String? = nil,
        includeHistory: Bool = false,
        customSystemPrompt: String? = nil,
        bypassFileCheck: Bool = false,
        skipFileEnrichment: Bool = false
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasVisualCapture = isScreenContextAttached && liveScreenContext?.level == .visualL2
        guard !trimmed.isEmpty || !stagedAttachments.isEmpty || activeSkill != nil || hasVisualCapture else { return }

        // Interactive local file access permission check
        if !bypassFileCheck && !skipFileEnrichment {
            let referencedPaths = AIAssistantService.extractReferencedLocalPaths(in: trimmed)
            let unapprovedPaths = referencedPaths.filter { !self.isPathAllowed($0) }
            if !unapprovedPaths.isEmpty {
                self.pendingPermissionRequest = PendingFilePermissionRequest(
                    paths: unapprovedPaths,
                    prompt: trimmed,
                    role: role,
                    originalSelection: originalSelection,
                    includeHistory: includeHistory,
                    activeSkill: activeSkill
                )
                return
            }
        }

        stopStreaming()
        viewingStepIndex = nil

        if sessions.isEmpty || !sessions.contains(where: { $0.id == activeSessionId }) {
            createNewSession()
        }

        guard let sessionIdx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }

        // After the session reset, which clears staged attachments.
        if !skipFileEnrichment {
            attachReferencedImages(in: trimmed)
        }

        let effectiveAction = quickAction ?? (role.flatMap { AIQuickActionType(rawValue: $0.id) })
        let effectiveRoleTitle = role?.title ?? effectiveAction?.title
        let effectiveRoleId = role?.id ?? effectiveAction?.id
        let skillInvocationTrigger = activeSkill.map { "/\($0.trigger)" }
        let resolvedOriginal: String?
        if let originalSelection = originalSelection, !originalSelection.isEmpty {
            resolvedOriginal = originalSelection
        } else if !trimmed.isEmpty {
            resolvedOriginal = trimmed
        } else if let skillTrigger = skillInvocationTrigger {
            resolvedOriginal = skillTrigger
        } else {
            resolvedOriginal = nil
        }

        // Built-in skills local enrichment
        let skillBlocksForHistory: String? = activeSkill.map { skill in
            let trigger = "/\(skill.trigger)"
            let body = skill.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? trigger : "\(trigger)\n\n\(body)"
        }
        var enrichedPrompt: String
        let skillDirectories: [String]
        if skipFileEnrichment {
            enrichedPrompt = trimmed
            skillDirectories = []
        } else {
            let (enriched, _) = AIAssistantService.enrichPromptWithLocalSkills(
                trimmed,
                skills: skillConfig,
                allowedPaths: allowedFilePaths,
                activeSkill: activeSkill,
                availableSkills: localSkills,
                skillDelivery: AIAssistantService.skillDelivery(for: selectedProvider, cli: selectedCLI)
            )
            enrichedPrompt = enriched
            skillDirectories = AIAssistantService.skillDirectories(
                activeSkill: activeSkill,
                prompt: trimmed,
                availableSkills: localSkills
            )
        }
        activeSkill = nil

        let rolePolicy = AIRoleCapabilityPolicy.resolve(for: role, action: effectiveAction)
        let capabilities = currentProviderCapabilities
        let capturedActiveAppBundleId = isScreenContextAttached ? liveScreenContext?.bundleIdentifier : nil

        if isLongTermMemoryEnabled && rolePolicy.readsLongTermMemory {
            let memoryBlock = memoryStore.recallPromptBlock(
                query: trimmed,
                activeAppBundleId: capturedActiveAppBundleId
            )
            if !memoryBlock.isEmpty {
                enrichedPrompt = memoryBlock + "\n\n" + enrichedPrompt
            }
        }

        if rolePolicy.attachesWorkspaceContext {
            let context = workspaceContextSnapshot().promptBlock()
            if !context.isEmpty {
                enrichedPrompt = context + "\n\n" + enrichedPrompt
            }
        }

        var attachedVisualForThisTurn = false
        if rolePolicy.attachesLightScreenContext,
           isScreenContextAttached,
           let screenContext = liveScreenContext {
            let effectiveContext = rolePolicy.allowsVisualCapture
                ? screenContext
                : screenContext.strippingVisualCapture()
            let screenBlock = effectiveContext.promptBlock(for: capabilities.visualTransport)
            if !screenBlock.isEmpty {
                enrichedPrompt = screenBlock + "\n\n" + enrichedPrompt
            }
            if rolePolicy.allowsVisualCapture,
               effectiveContext.level == .visualL2 {
                attachedVisualForThisTurn = true
                if capabilities.visualTransport == .inlineImage,
                   let imagePath = effectiveContext.capturedImagePath,
                   !stagedAttachments.contains(where: { $0.filePath == imagePath }),
                   let attachment = aiService.makeAttachment(from: URL(fileURLWithPath: imagePath)) {
                    stagedAttachments.append(attachment)
                }
            }
        }

        var effectivePromptOverride = customSystemPrompt ?? role?.systemPrompt ?? quickAction?.buildSystemPrompt()
        if customSystemPrompt == nil {
            if effectiveRoleId == "translate" {
                if translateTargetLanguage == .auto {
                    if AITargetLanguage.isPrimarilyChinese(trimmed) {
                        effectivePromptOverride = """
                        You are a professional translator. Translate the user's Chinese text into natural, fluent, idiomatic English.
                        CRITICAL RULES:
                        1. Your output MUST be in English ONLY. Do NOT output Chinese.
                        2. Output ONLY the English translation without any explanation, quotes, or conversational filler.
                        """
                    } else {
                        effectivePromptOverride = """
                        You are a professional translator. Translate the user's text into natural, fluent Simplified Chinese (\u{7B80}\u{4F53}\u{4E2D}\u{6587}).
                        CRITICAL RULES:
                        1. Your output MUST be in Simplified Chinese ONLY.
                        2. Output ONLY the Chinese translation without any explanation, quotes, or conversational filler.
                        """
                    }
                } else {
                    let targetLangName = translateTargetLanguage.promptInstructionTargetName
                    effectivePromptOverride = """
                    You are a professional translator. Translate the user's text into natural, fluent \(targetLangName).
                    CRITICAL RULES:
                    1. Your output MUST be in \(targetLangName) ONLY.
                    2. Output ONLY the \(targetLangName) translation without any explanation, quotes, or conversational filler.
                    """
                }
            } else if effectiveRoleId == "polish" {
                let toneModifier: String
                switch selectedPolishTone {
                case .concise:
                    toneModifier = "Deliver the revision in a concise, compact, and punchy tone without unnecessary words."
                case .formal:
                    toneModifier = "Deliver the revision in an authoritative, professional, and formal tone."
                case .friendly:
                    toneModifier = "Deliver the revision in a warm, empathetic, and friendly tone."
                }
                let langModifier: String
                switch polishTargetLanguage {
                case .auto:
                    let isChinese = AITargetLanguage.isPrimarilyChinese(trimmed)
                    if isChinese {
                        langModifier = "CRITICAL LANGUAGE RULE: The input text is in Chinese. You MUST output the polished/corrected text in Chinese ONLY (\u{4FDD}\u{6301}\u{4E2D}\u{6587}\u{6DA6}\u{8272}\u{FF0C}\u{4E25}\u{7981}\u{7FFB}\u{8BD1}\u{6210}\u{82F1}\u{6587}\u{6216}\u{5176}\u{4ED6}\u{8BED}\u{8A00})."
                    } else {
                        langModifier = "CRITICAL LANGUAGE RULE: The input text is in English (or non-Chinese). You MUST output the polished/corrected text in the EXACT SAME original language as the input (do NOT translate it into Chinese)."
                    }
                default:
                    langModifier = "Translate and polish into \(polishTargetLanguage.promptInstructionTargetName)."
                }
                effectivePromptOverride = """
                You are an elite prose and copy editor. Refine, polish, and elevate the provided text for clarity, rhythm, and elegance.
                Tone requirement: \(toneModifier)
                \(langModifier)
                Strict output rules:
                1. Output ONLY the refined text.
                2. Do NOT add conversational preamble, pleasantries, or commentary.
                3. Preserve formatting and markdown structure where applicable.
                """
            } else if effectiveRoleId == "grammar" {
                let isChinese = AITargetLanguage.isPrimarilyChinese(trimmed)
                let langModifier = isChinese
                    ? "CRITICAL LANGUAGE RULE: The input text is in Chinese. You MUST output the polished/corrected text in Chinese ONLY (\u{4FDD}\u{6301}\u{4E2D}\u{6587}\u{6DA6}\u{8272}\u{FF0C}\u{4E25}\u{7981}\u{7FFB}\u{8BD1}\u{6210}\u{82F1}\u{6587}\u{6216}\u{5176}\u{4ED6}\u{8BED}\u{8A00})."
                    : "CRITICAL LANGUAGE RULE: The input text is in English (or non-Chinese). You MUST output the polished/corrected text in the EXACT SAME original language as the input (do NOT translate it into Chinese)."
                effectivePromptOverride = """
                You are a meticulous professional proofreader. Fix all spelling, grammatical, punctuation, typographical, and syntax errors in the provided text.
                \(langModifier)
                Strict output rules:
                1. Output ONLY the corrected text.
                2. Do NOT add explanations or change the author's core voice.
                3. Preserve all original layout, spacing, and casing where intentional.
                """
            }
        }

        if customSystemPrompt == nil, rolePolicy.allowsToolsAndActionDrafts {
            let declaredActions = pluginAIBridge.allDeclaredActions()
            effectivePromptOverride = [
                effectivePromptOverride,
                AIActionDraftParser.instructions(pluginActions: declaredActions)
            ]
                .compactMap { $0 }
                .joined(separator: "\n\n")
        }

        let userMessageContent: String
        if !trimmed.isEmpty {
            userMessageContent = trimmed
        } else if let skillTrigger = skillInvocationTrigger {
            userMessageContent = skillTrigger
        } else {
            userMessageContent = "Sent attachments"
        }

        // A skill-only send has no text of its own. Storing just `/trigger`
        // left the transcript showing a bare token with the instructions that
        // actually ran nowhere in it, so the message could not be re-read or
        // re-sent meaningfully.
        let skillRecord: String? = trimmed.isEmpty ? skillBlocksForHistory : nil

        let userMsg = AIChatMessage(
            role: .user,
            content: userMessageContent,
            attachments: stagedAttachments,
            timestamp: Date(),
            quickAction: effectiveAction,
            originalSelection: resolvedOriginal,
            systemPromptOverride: effectivePromptOverride,
            roleTitle: effectiveRoleTitle,
            roleId: effectiveRoleId,
            skillInvocation: skillRecord
        )
        stagedAttachments.removeAll()
        if attachedVisualForThisTurn, let existing = liveScreenContext {
            liveScreenContext = existing.strippingVisualCapture()
        }

        let assistantMsgId = UUID()
        let assistantPlaceholder = AIChatMessage(
            id: assistantMsgId,
            role: .assistant,
            content: "",
            timestamp: Date(),
            quickAction: effectiveAction,
            originalSelection: resolvedOriginal,
            systemPromptOverride: effectivePromptOverride,
            roleTitle: effectiveRoleTitle,
            roleId: effectiveRoleId
        )

        sessions[sessionIdx].messages.append(userMsg)
        sessions[sessionIdx].messages.append(assistantPlaceholder)
        sessions[sessionIdx].updatedAt = Date()
        sessions[sessionIdx].providerKind = selectedProvider

        if sessions[sessionIdx].title == "New Chat" || sessions[sessionIdx].title.isEmpty {
            let firstLine = trimmed.components(separatedBy: .newlines).first(where: { !$0.isEmpty }) ?? trimmed
            let titleCandidate = String(firstLine.prefix(24)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !titleCandidate.isEmpty {
                sessions[sessionIdx].title = titleCandidate
            }
        }

        isStreaming = true
        liveToolSteps = []
        liveRunningToolTitle = nil
        activeQuickAction = effectiveAction
        activeRole = role
        pendingStreamPaint?.cancel()
        pendingStreamPaint = nil
        pendingStreamPaintTarget = nil
        accumulatedStreamRaw = ""
        streamGeneration &+= 1
        let generation = streamGeneration

        let msgsToSend: [AIChatMessage]
        if includeHistory || rolePolicy.tier == .assistant {
            var history = Array(sessions[sessionIdx].messages.dropLast())
            if let lastIdx = history.indices.last, history[lastIdx].role == .user {
                history[lastIdx].content = enrichedPrompt
            }
            let budgeted = AIContextBudget.fittingWithRollingSummary(
                history,
                existingSummary: sessions[sessionIdx].rollingSummary,
                previouslyConsolidatedCount: sessions[sessionIdx].lastConsolidatedMessageCount,
                systemPrompt: effectivePromptOverride,
                provider: selectedProvider
            )
            sessions[sessionIdx].rollingSummary = budgeted.updatedRollingSummary
            sessions[sessionIdx].lastConsolidatedMessageCount = budgeted.consolidatedMessageCount
            effectivePromptOverride = budgeted.effectiveSystemPrompt
            msgsToSend = budgeted.keptMessages
        } else {
            var single = userMsg
            single.content = enrichedPrompt
            msgsToSend = [single]
        }

        sessions[sessionIdx].messageCount = sessions[sessionIdx].effectiveMessageCount
        repository.update(sessions[sessionIdx])

        let targetSessionId = activeSessionId
        let settings = currentSettingsSnapshot
        let fallbackHTTPSettings = quietBackgroundHTTPFallbackSnapshot
        let provider = settings.provider
        let shouldAttachToolSession = rolePolicy.allowsToolsAndActionDrafts && capabilities.supportsInAppToolLoop
        let capturedRole = role
        let capturedUserTextForMemory = userMessageContent
        let capturedSkillConfig = skillConfig
        let capturedAllowedPaths = allowedFilePaths
        let capturedContextPrefs = contextPreferences
        let capturedMCPServers = mcpServers
        let capturedMCPClient = mcpClient
        let capturedMCPConfigPath = AIAssistantService.mcpConfigPath(servers: mcpServers)

        // The CLI's own record of this conversation. Tagged with its executable
        // identity so switching CLIs never passes a foreign session ID.
        let sessionIdBox = CLIStreamSessionIDBox()
        let toolStepsBox = ToolInvocationStepsBox()
        let cliOwnerId = AIAssistantService.cliSessionOwnerId(
            executable: settings.cli,
            cliPath: settings.customCLIPath
        )
        let resumeCLISessionId = provider == .localCLI
            ? sessions[sessionIdx].resumableCLISessionId(for: cliOwnerId)
            : nil

        let hasEnabledMCP = capturedMCPServers.contains {
            $0.isEnabled && !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        let podReader: AIToolOrchestrator.WorkspacePodReader = { [weak self] podId in
            await MainActor.run {
                self?.readWorkspacePodContribution(podId: podId)
            }
        }
        let stepStartedHandler: @Sendable (AIToolInvocationStep) -> Void = { [weak self] step in
            toolStepsBox.upsert(step)
            Task { @MainActor [weak self] in
                self?.recordToolStep(
                    step,
                    isRunning: true,
                    forSession: targetSessionId,
                    assistantMsgId: assistantMsgId,
                    generation: generation
                )
            }
        }
        let stepCompletedHandler: @Sendable (AIToolInvocationStep) -> Void = { [weak self] step in
            toolStepsBox.upsert(step)
            Task { @MainActor [weak self] in
                self?.recordToolStep(
                    step,
                    isRunning: false,
                    forSession: targetSessionId,
                    assistantMsgId: assistantMsgId,
                    generation: generation
                )
            }
        }

        let syncToolSession: AIToolExecutionSession? = (shouldAttachToolSession && !hasEnabledMCP)
            ? AIToolOrchestrator.buildLocalSession(
                role: capturedRole,
                action: effectiveAction,
                skillConfig: capturedSkillConfig,
                allowedPaths: capturedAllowedPaths,
                contextPreferences: capturedContextPrefs,
                workspacePodReader: podReader,
                onStepStarted: stepStartedHandler,
                onStepCompleted: stepCompletedHandler
            )
            : nil

        currentStreamingTask = Task { [weak self] in
            guard let self else { return }
            let resolvedToolSession: AIToolExecutionSession?
            if shouldAttachToolSession && hasEnabledMCP {
                resolvedToolSession = await AIToolOrchestrator.buildSession(
                    role: capturedRole,
                    action: effectiveAction,
                    skillConfig: capturedSkillConfig,
                    allowedPaths: capturedAllowedPaths,
                    contextPreferences: capturedContextPrefs,
                    mcpServers: capturedMCPServers,
                    mcpClient: capturedMCPClient,
                    workspacePodReader: podReader,
                    onStepStarted: stepStartedHandler,
                    onStepCompleted: stepCompletedHandler
                )
            } else {
                resolvedToolSession = syncToolSession
            }

            let request = AIExecutionRequest(
                messages: msgsToSend,
                settings: settings,
                systemPromptOverride: effectivePromptOverride,
                skillDirectories: skillDirectories,
                mcpConfigPath: capturedMCPConfigPath,
                resumeCLISessionId: resumeCLISessionId,
                toolSession: resolvedToolSession
            )

            do {
                try await self.aiService.streamChat(
                    request,
                    onCLISessionId: { sessionIdBox.set($0) },
                    onServedModel: { [weak self] served in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            // Attribution only. The auto-heal above owns the
                            // setting; a server that reports a different model
                            // than requested is telling us what answered, not
                            // asking us to change what we send next time.
                            self.recordServedModel(
                                served,
                                provider: provider,
                                forSession: targetSessionId,
                                assistantMsgId: assistantMsgId
                            )
                        }
                    },
                    onChunk: { [weak self] chunk in
                        Task { @MainActor [weak self] in
                            self?.handleChunk(chunk, forSession: targetSessionId, assistantMsgId: assistantMsgId, generation: generation)
                        }
                    }
                )
            } catch {
                Task { @MainActor [weak self] in
                    self?.handleStreamingError(error, forSession: targetSessionId, assistantMsgId: assistantMsgId)
                }
            }

            Task { @MainActor [weak self] in
                self?.handleStreamingComplete(
                    forSession: targetSessionId,
                    assistantMsgId: assistantMsgId,
                    finalToolSteps: toolStepsBox.snapshot,
                    cliSessionId: sessionIdBox.current,
                    cliExecutableId: provider == .localCLI ? cliOwnerId : nil,
                    userMessageText: capturedUserTextForMemory,
                    role: capturedRole,
                    action: effectiveAction,
                    settings: settings,
                    fallbackHTTPSettings: fallbackHTTPSettings,
                    activeAppBundleId: capturedActiveAppBundleId,
                    generation: generation
                )
            }
        }
    }

    private func recordToolStep(
        _ step: AIToolInvocationStep,
        isRunning: Bool,
        forSession sessionId: String,
        assistantMsgId: UUID,
        generation: Int
    ) {
        guard generation == streamGeneration else { return }
        liveRunningToolTitle = isRunning ? step.displayTitle : nil
        if let existingIdx = liveToolSteps.firstIndex(where: { $0.id == step.id }) {
            liveToolSteps[existingIdx] = step
        } else {
            liveToolSteps.append(step)
        }
        if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
           let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) {
            sessions[sIdx].messages[aIdx].toolSteps = liveToolSteps
        }
    }

    private func handleChunk(_ chunk: String, forSession sessionId: String, assistantMsgId: UUID, generation: Int) {
        guard isStreaming, generation == streamGeneration else { return }
        accumulatedStreamRaw += chunk
        let target = (sessionId: sessionId, assistantMsgId: assistantMsgId, generation: generation)
        pendingStreamPaintTarget = target
        guard pendingStreamPaint == nil else { return }

        if Date().timeIntervalSince(lastStreamPaint) >= Self.streamPaintInterval {
            pendingStreamPaintTarget = nil
            paintStreamedText(target)
        } else {
            pendingStreamPaint = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let self else { return }
                self.pendingStreamPaint = nil
                guard let target = self.pendingStreamPaintTarget else { return }
                self.pendingStreamPaintTarget = nil
                self.paintStreamedText(target)
            }
        }
    }

    private func paintStreamedText(_ target: (sessionId: String, assistantMsgId: UUID, generation: Int)) {
        guard isStreaming, target.generation == streamGeneration else { return }
        lastStreamPaint = Date()
        let parsed = AIThinkAndChoicesParser.parse(raw: accumulatedStreamRaw)
        if let sIdx = sessions.firstIndex(where: { $0.id == target.sessionId }),
           let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == target.assistantMsgId }) {
            sessions[sIdx].messages[aIdx].content = parsed.cleanText
            sessions[sIdx].messages[aIdx].reasoningContent = parsed.reasoning
            sessions[sIdx].messages[aIdx].choices = parsed.choices
        }
    }

    /// Lands a coalesced paint immediately. Called at the end of a turn and on
    /// stop, so the last chunk before the boundary is never left unpainted.
    private func flushPendingStreamPaint() {
        pendingStreamPaint?.cancel()
        pendingStreamPaint = nil
        guard let target = pendingStreamPaintTarget else { return }
        pendingStreamPaintTarget = nil
        paintStreamedText(target)
    }

    /// Stamps the answer with what actually produced it.
    ///
    /// Recorded on the assistant message and nowhere else. The session's own
    /// `providerKind` is a single mutable field that every send overwrites, so
    /// it can only ever describe the newest turn; a transcript whose older
    /// answers were relabelled by a later model switch would be worse than one
    /// with no labels at all.
    private func recordServedModel(
        _ served: String,
        provider: AIProviderKind,
        forSession sessionId: String,
        assistantMsgId: UUID
    ) {
        guard let sIdx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        guard let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) else { return }
        let trimmed = served.trimmingCharacters(in: .whitespacesAndNewlines)
        sessions[sIdx].messages[aIdx].resolvedModel = trimmed.isEmpty ? nil : trimmed
        sessions[sIdx].messages[aIdx].providerKind = provider
    }

    private func handleStreamingError(_ error: Error, forSession sessionId: String, assistantMsgId: UUID) {
        liveRunningToolTitle = nil
        if error is CancellationError {
            return
        }
        if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
           let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) {
            let diagnosis = AINetworkDiagnosis.message(for: error)
            sessions[sIdx].messages[aIdx].isError = true
            if sessions[sIdx].messages[aIdx].content.isEmpty {
                sessions[sIdx].messages[aIdx].content = diagnosis
            } else {
                sessions[sIdx].messages[aIdx].content += "\n\n\(diagnosis)"
            }
        }
    }

    private func handleStreamingComplete(
        forSession sessionId: String,
        assistantMsgId: UUID,
        finalToolSteps: [AIToolInvocationStep] = [],
        cliSessionId: String? = nil,
        cliExecutableId: String? = nil,
        userMessageText: String = "",
        role: AIRolePreset? = nil,
        action: AIQuickActionType? = nil,
        settings: AISettingsSnapshot? = nil,
        fallbackHTTPSettings: AISettingsSnapshot? = nil,
        activeAppBundleId: String? = nil,
        generation: Int
    ) {
        // A cancelled turn still reaches here after the request that replaced
        // it has started; its completion must not clear the new one's state.
        guard generation == streamGeneration else { return }
        // The last chunk may still be waiting in the paint window; land it
        // before the turn closes or a fast final token never reaches the text.
        flushPendingStreamPaint()
        isStreaming = false
        liveRunningToolTitle = nil
        liveToolSteps = []
        activeQuickAction = nil
        currentStreamingTask = nil

        var completedAssistantText = ""
        var completedWithError = false

        if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }) {
            if let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) {
                if !finalToolSteps.isEmpty {
                    sessions[sIdx].messages[aIdx].toolSteps = finalToolSteps
                }
                completedAssistantText = sessions[sIdx].messages[aIdx].content
                completedWithError = sessions[sIdx].messages[aIdx].isError
            }
            // The id the CLI reported this turn becomes the one the next turn
            // resumes, tagged with the exact CLI executable that issued it.
            if let cliSessionId, !cliSessionId.isEmpty {
                sessions[sIdx].cliSessionId = cliSessionId
                sessions[sIdx].cliSessionExecutableId = cliExecutableId
            }
            sessions[sIdx].updatedAt = Date()
            persistSession(sessions[sIdx])
        }

        let rolePolicy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        if !completedWithError,
           isLongTermMemoryEnabled,
           rolePolicy.writesLongTermMemory,
           !userMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let effectiveSettings = settings ?? currentSettingsSnapshot
            let consolidator = memoryConsolidator
            let service = aiService
            lastMemoryConsolidationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                guard let receipt = await consolidator.consolidateTurn(
                    userMessage: userMessageText,
                    assistantMessage: completedAssistantText,
                    role: role,
                    action: action,
                    isLongTermMemoryEnabled: self.isLongTermMemoryEnabled,
                    settings: effectiveSettings,
                    fallbackSettings: fallbackHTTPSettings,
                    sourceSessionId: sessionId,
                    activeAppBundleId: activeAppBundleId,
                    aiService: service
                ) else {
                    return
                }
                if let sIdx = self.sessions.firstIndex(where: { $0.id == sessionId }),
                   let aIdx = self.sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) {
                    self.sessions[sIdx].messages[aIdx].memoryReceipt = receipt
                    self.persistSession(self.sessions[sIdx])
                }
                self.refreshMemorySnapshot()
            }
        }

        if let store = boundStore, store.activeDrawerPodId != "ai" {
            store.triggerAlert(id: "ai")
        }
    }

    public func stopStreaming() {
        flushPendingStreamPaint()
        currentStreamingTask?.cancel()
        currentStreamingTask = nil
        isStreaming = false
        liveRunningToolTitle = nil
        liveToolSteps = []
        activeQuickAction = nil
    }

    // MARK: - Drag & Drop Ingestion

    /// Synchronous ingestion of the current drag pasteboard.
    ///
    /// Drop destinations must read `NSPasteboard(name: .drag)` during `performDrop`; the drag
    /// pasteboard is torn down as soon as the callback returns, so asynchronous
    /// `NSItemProvider.loadItem` work is only a fallback (see `handleDroppedProviders`).
    ///
    /// Accepted payloads, in priority order: file URLs, raw image data (Finder screenshots and
    /// browser images), web URLs, then plain text — mirroring the Drop Shelf ingestion pipeline.
    @discardableResult
    public func ingestDropFromDrag(
        pasteboard: NSPasteboard = NSPasteboard(name: .drag),
        providers: [NSItemProvider] = [],
        target: AIDropZoneTarget = .newSession
    ) -> Bool {
        if let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            var paths: [String] = []
            var newAttachments: [AIAttachmentItem] = []
            for fileURL in fileURLs {
                let filePath = fileURL.standardizedFileURL.path
                self.allowPath(filePath)
                if let attachment = AIAssistantService.shared.makeAttachment(from: fileURL) {
                    newAttachments.append(attachment)
                }
                paths.append(filePath)
            }
            let pathsText = paths.map { "\($0) " }.joined()
            stageDrop(text: pathsText, attachments: newAttachments, target: target)
            return true
        }

        if let imageURL = Self.writeTransientImageFromPasteboard(pasteboard),
           let attachment = AIAssistantService.shared.makeAttachment(from: imageURL) {
            self.allowPath(imageURL.path)
            stageDrop(text: "\(imageURL.path) ", attachments: [attachment], target: target)
            return true
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let webURL = urls.first(where: { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }) {
            stageDrop(text: webURL.absoluteString, attachments: [], target: target)
            return true
        }

        if let str = pasteboard.string(forType: .string), !str.isEmpty {
            stageDrop(text: str, attachments: [], target: target)
            return true
        }

        return handleDroppedProviders(providers, target: target)
    }

    /// Stages files or images copied to the general pasteboard as attachments.
    ///
    /// ⌘V in most apps pastes a picture into whatever is focused; the composer had no image
    /// support at all, so the paste looked ignored. Only a picture or a file is claimed here —
    /// plain text returns false and reaches the text view normally.
    @discardableResult
    public func ingestPasteboardAttachments(_ pasteboard: NSPasteboard = .general) -> Bool {
        guard stagedAttachments.count < AIAttachmentBudget.maxAttachments else { return false }

        var items: [AIAttachmentItem] = []
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            for url in urls {
                self.allowPath(url.standardizedFileURL.path)
                if let attachment = AIAssistantService.shared.makeAttachment(from: url) {
                    items.append(attachment)
                }
            }
        } else if let imageURL = Self.writeTransientImageFromPasteboard(pasteboard),
                  let attachment = AIAssistantService.shared.makeAttachment(from: imageURL) {
            self.allowPath(imageURL.path)
            items.append(attachment)
        }

        guard !items.isEmpty else { return false }
        let slots = max(AIAttachmentBudget.maxAttachments - stagedAttachments.count, 0)
        let staged = Array(items.prefix(slots))
        // Over-budget attachments are dropped from the UI; their files go too,
        // or nothing would ever own them.
        discardStagedAttachmentFiles(Array(items.dropFirst(staged.count)))
        stagedAttachments.append(contentsOf: staged)
        // Nothing on screen would otherwise change, and a paste that appears to do nothing
        // is indistinguishable from a broken one. Name the file in the prompt, as a drop does.
        let echo = staged
            .map { "[\(($0.name as NSString).lastPathComponent)]" }
            .joined(separator: " ")
        currentInputText = currentInputText.isEmpty ? echo : currentInputText + " " + echo
        focusRequestCounter += 1
        return true
    }

    /// Attaches images named by path in the prompt.
    ///
    /// Dropping a desktop picture writes its path into the prompt, and a path is not a picture:
    /// text enrichment cannot inline a PNG, so the model answered "I cannot read local files"
    /// while the image sat on disk one line away.
    private func attachReferencedImages(in prompt: String) {
        for path in AIAssistantService.extractReferencedLocalPaths(in: prompt) {
            guard isPathAllowed(path),
                  !stagedAttachments.contains(where: { $0.filePath == path }),
                  stagedAttachments.count < AIAttachmentBudget.maxAttachments else { continue }
            guard let attachment = AIAssistantService.shared.makeAttachment(from: URL(fileURLWithPath: path)),
                  attachment.kind == .image else { continue }
            stagedAttachments.append(attachment)
        }
    }

    /// Stages a cross-pod handoff payload into a new session without auto-sending.
    ///
    /// Prefilling instead of auto-sending keeps token spend strictly under user control
    /// and lets the user adjust the prompt or pick a role before submitting.
    @discardableResult
    public func stageHandoff(text: String?, filePaths: [String] = []) -> Bool {
        var attachments: [AIAttachmentItem] = []
        var pathTokens: [String] = []
        for path in filePaths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            // Never persist `allowPath` from a handoff: third-party plugins must not
            // silently expand permanent AI file access. Existing `sendPrompt` permission
            // checks still prompt the user before reading unapproved files.
            if let attachment = AIAssistantService.shared.makeAttachment(from: url) {
                attachments.append(attachment)
            }
            pathTokens.append(url.path)
        }
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedText: String
        if !trimmedText.isEmpty {
            resolvedText = trimmedText
        } else if !pathTokens.isEmpty {
            resolvedText = pathTokens.map { "\($0) " }.joined()
        } else {
            return false
        }
        stageDrop(text: resolvedText, attachments: attachments, target: .newSession)
        return true
    }

    /// Routes staged drop content to the New Session or Follow-up slot.
    ///
    /// Attachments are re-applied after `createNewSession()` because starting a session resets
    /// `stagedAttachments`; without this the files were dropped but silently detached.
    private func stageDrop(text: String, attachments: [AIAttachmentItem], target: AIDropZoneTarget) {
        self.stopStreaming()
        let budgetSlots = max(AIAttachmentBudget.maxAttachments - attachments.count, 0)

        if target == .newSession {
            self.createNewSession()
            self.stagedAttachments = Array(attachments.prefix(AIAttachmentBudget.maxAttachments))
            self.currentInputText = text
            self.stagedDropText = text
            self.isEditingSource = false
            self.isRefiningOutput = false
            self.isAwaitingRoleForDroppedContent = true
        } else {
            if self.stagedAttachments.count < AIAttachmentBudget.maxAttachments {
                let accepted = attachments.prefix(budgetSlots)
                discardStagedAttachmentFiles(Array(attachments.dropFirst(accepted.count)))
                self.stagedAttachments.append(contentsOf: accepted)
            } else {
                discardStagedAttachmentFiles(attachments)
            }
            self.refineInputText = text
            self.stagedDropText = text
            self.isEditingSource = false
            self.isRefiningOutput = true
            self.isAwaitingRoleForDroppedContent = false
        }
        self.focusRequestCounter += 1
    }

    /// Deletes staged assets that never made it into a message.
    ///
    /// A sent attachment is owned by the transcript, and `AIChatSession.assetPaths`
    /// removes it with the session. One that was dropped instead — new session,
    /// past the attachment budget — has no other owner, so its file would sit in
    /// `assets/drops` forever. Files outside the AI sandbox are never touched:
    /// those are the person's own documents.
    private func discardStagedAttachmentFiles(_ attachments: [AIAttachmentItem]) {
        guard !attachments.isEmpty else { return }
        let root = PurahPluginFileStorage(pluginId: "ai").rootDirectory.standardized.path
        for attachment in attachments {
            guard let path = attachment.filePath else { continue }
            let normalized = URL(fileURLWithPath: path).standardized.path
            guard normalized.hasPrefix(root + "/") else { continue }
            try? FileManager.default.removeItem(atPath: normalized)
        }
    }

    /// Persists raw drag image data (`.png` / `.tiff`) into the plugin cache so it can be attached.
    private static func writeTransientImageFromPasteboard(_ pasteboard: NSPasteboard) -> URL? {
        let pngData: Data?
        if let png = pasteboard.data(forType: .png) {
            pngData = png
        } else if let tiff = pasteboard.data(forType: .tiff) {
            pngData = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) ?? tiff
        } else {
            pngData = nil
        }
        guard let data = pngData, !data.isEmpty else { return nil }

        let fileStorage = PurahPluginFileStorage(pluginId: "ai")
        let directory = fileStorage.assetsDirectory
            .appendingPathComponent("drops", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("Drop_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6)).png")
        guard (try? data.write(to: fileURL, options: .atomic)) != nil else { return nil }
        return fileURL
    }

    /// Asynchronous fallback for sources that only vend `NSItemProvider`s.
    ///
    /// Providers load on a background queue, so staging is funneled back through `stageDrop`
    /// (which re-applies attachments after a new session is created).
    @discardableResult
    public func handleDroppedProviders(
        _ providers: [NSItemProvider],
        target: AIDropZoneTarget = .newSession,
        onStaged: (@MainActor () -> Void)? = nil
    ) -> Bool {
        var handled = false

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
                    guard let fileURL = Self.resolveFileURL(from: item) else { return }
                    let filePath = fileURL.standardizedFileURL.path
                    let fileSize: Int64 = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { Int64($0) } ?? 0
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let attachment = AIAssistantService.shared.makeAttachment(from: fileURL)
                        self.allowPath(filePath)
                        self.stagedDropTitle = "\(filePath) (\(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)))"
                        self.stageDrop(
                            text: "\(filePath) ",
                            attachments: attachment.map { [$0] } ?? [],
                            target: target
                        )
                        onStaged?()
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                        || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                let typeId = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                    ? UTType.utf8PlainText.identifier
                    : UTType.plainText.identifier
                provider.loadItem(forTypeIdentifier: typeId, options: nil) { [weak self] item, _ in
                    let text: String?
                    if let string = item as? String {
                        text = string
                    } else if let data = item as? Data {
                        text = String(data: data, encoding: .utf8)
                    } else {
                        text = nil
                    }
                    guard let str = text, !str.isEmpty else { return }

                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.stagedDropTitle = "Dropped Text (\(str.count) chars)"
                        self.stageDrop(text: str, attachments: [], target: target)
                        onStaged?()
                    }
                }
            }
        }
        return handled
    }

    private nonisolated static func resolveFileURL(from item: NSSecureCoding?) -> URL? {
        if let directURL = item as? URL {
            return directURL.standardizedFileURL
        }
        if let data = item as? Data, let pathString = String(data: data, encoding: .utf8) {
            if pathString.hasPrefix("file://"), let parsed = URL(string: pathString) {
                return parsed.standardizedFileURL
            }
            return URL(fileURLWithPath: pathString).standardizedFileURL
        }
        return nil
    }

    // MARK: - Markdown Export
    public func exportSessionMarkdown(session: AIChatSession) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short

        var md = "# \(session.title)\n\n"
        md += "- **Created**: \(dateFormatter.string(from: session.createdAt))\n"
        md += "- **Updated**: \(dateFormatter.string(from: session.updatedAt))\n"
        md += "- **Provider**: \(session.providerKind.displayName)\n"
        // The session's own provider field is the one last used. Real
        // attribution lives per answer, so an archive of a session that changed
        // models keeps that history in the doc rather than flattening it.
        let resolvedMessages = !session.messages.isEmpty
            ? session.messages
            : (transcriptStore.loadMessages(sessionId: session.id) ?? [])

        var hydratedForExport = session
        hydratedForExport.messages = resolvedMessages
        let models = hydratedForExport.answeredModels
        if !models.isEmpty {
            md += "- **Models**: \(models.joined(separator: ", "))\n"
        }
        md += "\n---\n\n"

        for message in resolvedMessages {
            let roleHeader: String
            switch message.role {
            case .user:
                let roleName = message.roleTitle ?? message.quickAction?.title ?? "User"
                roleHeader = "### \(roleName)"
            case .assistant:
                let roleName = message.roleTitle ?? message.quickAction?.title ?? "AI Assistant"
                roleHeader = "### \(roleName)"
            case .system:
                roleHeader = "### System"
            }

            var attribution = ""
            if message.role == .assistant {
                let model = message.resolvedModel?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let provider = message.providerKind?.displayName ?? ""
                let parts = [model, provider].filter { !$0.isEmpty }
                if !parts.isEmpty { attribution = " · \(parts.joined(separator: " · "))" }
            }

            md += "\(roleHeader) (\(dateFormatter.string(from: message.timestamp))\(attribution))\n\n"

            if let reasoning = message.reasoningContent, !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                md += "<details>\n<summary>Thinking Process</summary>\n\n\(reasoning)\n\n</details>\n\n"
            }

            if !message.content.isEmpty {
                md += "\(message.content)\n\n"
            }

            if !message.attachments.isEmpty {
                md += "**Attachments:**\n"
                for att in message.attachments {
                    let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(att.byteSize), countStyle: .file)
                    md += "- `\(att.name)` (\(sizeStr))\n"
                }
                md += "\n"
            }

            md += "---\n\n"
        }

        return md
    }
}
