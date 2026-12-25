// Sources/PurahUI/Plugins/States/AIAssistantPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import PurahCore
import UniformTypeIdentifiers

// MARK: - Drop Zone Target
public enum AIDropZoneTarget: Sendable {
    case timelineComposer
    case workbenchSource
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

final class SubagentDispatchFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var dispatched: Bool = false

    func markDispatched() {
        lock.lock()
        dispatched = true
        lock.unlock()
    }

    var didDispatch: Bool {
        lock.lock()
        defer { lock.unlock() }
        return dispatched
    }
}

// MARK: - Queued Follow-Up Prompt
public struct QueuedMainPrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let prompt: String
    public let attachments: [AIAttachmentItem]
    public let activeSkill: AILocalSkill?
    public let role: AIRolePreset?
    public let quickAction: AIQuickActionType?
    public let includeHistory: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        prompt: String,
        attachments: [AIAttachmentItem] = [],
        activeSkill: AILocalSkill? = nil,
        role: AIRolePreset? = nil,
        quickAction: AIQuickActionType? = nil,
        includeHistory: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.prompt = prompt
        self.attachments = attachments
        self.activeSkill = activeSkill
        self.role = role
        self.quickAction = quickAction
        self.includeHistory = includeHistory
        self.createdAt = createdAt
    }
}

public struct CompletedSubagentNotice: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let sessionId: String
    public let isFailed: Bool

    public init(id: String, title: String, sessionId: String, isFailed: Bool) {
        self.id = id
        self.title = title
        self.sessionId = sessionId
        self.isFailed = isFailed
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
    public let now: Date?

    public init(
        paths: [String],
        prompt: String,
        role: AIRolePreset? = nil,
        originalSelection: String? = nil,
        includeHistory: Bool = false,
        activeSkill: AILocalSkill? = nil,
        now: Date? = nil
    ) {
        self.paths = paths
        self.prompt = prompt
        self.role = role
        self.originalSelection = originalSelection
        self.includeHistory = includeHistory
        self.activeSkill = activeSkill
        self.now = now
    }
}

public enum AISearchFilterTab: String, CaseIterable, Sendable, Hashable {
    case all
    case starred
}

public enum AISearchLookupResult: Identifiable, Equatable, Sendable {
    case timelineMessage(sessionId: String, sessionTitle: String, message: AIChatMessage)

    public var id: String {
        switch self {
        case .timelineMessage(let sessionId, _, let message):
            return "msg_\(sessionId)_\(message.id.uuidString)"
        }
    }

    public var timestamp: Date {
        switch self {
        case .timelineMessage(_, _, let message):
            return message.timestamp
        }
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
    public let crystalService: MemoryCrystalService
    public let transcriptStore: AISessionTranscriptStore
    public let memoryConsolidator: MemoryConsolidator
    public let voiceInputService: AIVoiceInputService
    @ObservationIgnored public weak var boundStore: PurahWorkspaceStore?
    @ObservationIgnored private var isSyncingProfileFields: Bool = false
    @ObservationIgnored private var lastMemoryConsolidationTask: Task<Void, Never>?
    @ObservationIgnored private var pendingCLIBatchTurns: [(user: String, assistant: String)] = []
    @ObservationIgnored private var inFlightCLIBatchTurns: [(user: String, assistant: String)] = []
    @ObservationIgnored private var cliIdleConsolidationTimerTask: Task<Void, Never>?
    @ObservationIgnored private var activeCLIBatchConsolidationTask: Task<Void, Never>?
    @ObservationIgnored public var cliBatchIdleDelay: TimeInterval = 30.0
    @ObservationIgnored public var allowCLIBatchSubprocessInTests: Bool = false
    @ObservationIgnored public var appleIntelligenceAvailabilityOverride: Bool? = nil
    public static let cliBatchMinTurnThreshold: Int = 3

    // MARK: - Background Subagents & Follow-up Queue
    public let subagentManager = AISubagentManager(maxConcurrentJobs: 3)
    public private(set) var queuedUserPrompts: [QueuedMainPrompt] = []
    public var completedSubagentNotice: CompletedSubagentNotice? = nil
    @ObservationIgnored private var deferredSubagentJobs: [AISubagentJob] = []
    @ObservationIgnored private var lastAttemptedVisualContext: AmbientScreenContext? = nil
    /// Cached backend availability so SwiftUI empty-state re-renders never scan PATH on every keystroke.
    public private(set) var cachedAvailability: AIAssistantAvailability? = nil
    /// Cached provider capabilities so composer renders never hit `FileSecretStore` on disk per keystroke.
    @ObservationIgnored private var cachedProviderCapabilities: AIProviderCapabilities? = nil
    @ObservationIgnored private var localSkillsVersion: Int = 0
    @ObservationIgnored private var rolePresetsVersion: Int = 0
    @ObservationIgnored private var cachedRecommendedSkillsKey: RecommendedSkillsCacheKey? = nil
    @ObservationIgnored private var cachedRecommendedSkills: [AILocalSkill] = []
    @ObservationIgnored private var cachedSuggestedRolesKey: SuggestedRolesCacheKey? = nil
    @ObservationIgnored private var cachedSuggestedRoles: [AIRolePreset] = []

    private struct RecommendedSkillsCacheKey: Equatable {
        let effectiveInput: String
        let screenContextSignature: String
        let activeSkillId: String?
        let localSkillsVersion: Int
        let limit: Int
    }

    private struct SuggestedRolesCacheKey: Equatable {
        let trimmedInput: String
        let rolePresetsVersion: Int
        let limit: Int
    }

    /// Display name of the provider powering the currently streaming turn when the user switches mid-stream.
    public var midStreamSwitchedFromProviderName: String? = nil

    // MARK: - Persistent Stepped Chip State (survives rail collapse / page flip)
    public var steppedInputs: [String: String] = [:]
    public var steppedOutputs: [String: String] = [:]
    public var steppedRunningRoleIds: Set<String> = []
    @ObservationIgnored private var steppedRawStreams: [String: String] = [:]
    @ObservationIgnored private var steppedRunTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var steppedRunIds: [String: UUID] = [:]
    @ObservationIgnored private var activePlaybookSteppedKey: (key: String, generation: Int)? = nil

    public func refreshAvailability() {
        cachedAvailability = AIAssistantAvailability.current(
            storage: storage,
            secretStore: secretStore
        )
    }

    private func invalidateAvailability() {
        cachedAvailability = nil
        cachedProviderCapabilities = nil
        AIHTTPReachabilityTracker.shared.notifySettingsChanged()
    }

    public func removeQueuedPrompt(id: UUID) {
        queuedUserPrompts.removeAll { $0.id == id }
    }

    public func clearQueuedPrompts() {
        queuedUserPrompts.removeAll()
    }

    // MARK: - File Permission Control
    public var allowedFilePaths: Set<String> = []
    public var pendingPermissionRequest: PendingFilePermissionRequest? = nil

    // MARK: - Tool Permission Control
    /// A gate the agent CLI raised mid-run. Unlike `pendingPermissionRequest`
    /// — which is Purah deciding whether to *send* a prompt that references a
    /// path — this is the agent deciding, while running, that it needs the
    /// user's consent before touching something.
    public var pendingToolPermission: PendingToolPermissionRequest? = nil
    public private(set) var pendingToolPermissionQueue: [PendingToolPermissionRequest] = []

    // MARK: - Local Skills & Slash Commands
    public var localSkills: [AILocalSkill] = [] {
        didSet {
            localSkillsVersion &+= 1
            cachedRecommendedSkillsKey = nil
        }
    }
    public var activeSkill: AILocalSkill? = nil
    public var isSlashMenuVisible: Bool = false
    public var slashQuery: String = ""
    public var selectedSlashIndex: Int = 0
    public var slashTokenRange: NSRange? = nil
    @ObservationIgnored private var previousSlashQuery: String = ""

    // MARK: - Provider Settings
    public var selectedProvider: AIProviderKind {
        didSet {
            storage.set(selectedProvider.rawValue, forKey: "selectedProvider")
            if oldValue != selectedProvider {
                AIPermissionBridge.shared.clearSessionApprovals()
                invalidateAvailability()
                if isStreaming {
                    midStreamSwitchedFromProviderName = oldValue.displayName
                }
            }
        }
    }

    public var selectedCLI: AICLIExecutable {
        didSet {
            storage.set(selectedCLI.rawValue, forKey: "selectedCLI")
            if oldValue != selectedCLI {
                AIPermissionBridge.shared.clearSessionApprovals()
                invalidateAvailability()
                if isStreaming && selectedProvider == .localCLI {
                    midStreamSwitchedFromProviderName = oldValue.displayName
                }
            }
        }
    }

    public var executionPermissionMode: AIExecutionPermissionMode {
        didSet {
            storage.set(executionPermissionMode.rawValue, forKey: "executionPermissionMode")
            AIPermissionBridge.shared.executionPermissionMode = executionPermissionMode
        }
    }

    public func quickEnableCLI(_ cli: AICLIExecutable) {
        selectedCLI = cli
        selectedProvider = .localCLI
    }

    public var activeCLIExecutable: AICLIExecutable {
        selectedCLI
    }

    /// Per-pill harnesses. A path or template typed under Custom must not run
    /// when the person switches to Claude, Pi, or Codex.
    public var cliHarnesses: [String: CLIHarnessSettings] {
        didSet {
            CLIHarnessStore.save(cliHarnesses, to: storage)
            if oldValue != cliHarnesses {
                invalidateAvailability()
            }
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

    public var discoveredCLIContract: CLIDiscoveredContract? {
        get { harness(for: selectedCLI).discoveredContract }
        set { updateHarness(for: selectedCLI) { $0.discoveredContract = newValue } }
    }

    public func setCustomCLIArguments(
        _ value: String,
        inferred: Bool,
        contract: CLIDiscoveredContract? = nil
    ) {
        updateHarness(for: selectedCLI) {
            $0.arguments = value
            $0.argumentsAreInferred = inferred
            if let contract {
                $0.discoveredContract = contract
            }
        }
    }

    public var slotRoutes: [AIExecutionSlot: AISlotRouteSelection] {
        didSet {
            AIModelRouterStore.save(slotRoutes, to: storage)
        }
    }

    public func routeSelection(for slot: AIExecutionSlot) -> AISlotRouteSelection {
        slotRoutes[slot] ?? .followMain
    }

    public func setRouteSelection(_ selection: AISlotRouteSelection, for slot: AIExecutionSlot) {
        guard slot != .mainAssistant else { return }
        if selection == .followMain {
            slotRoutes.removeValue(forKey: slot)
        } else {
            slotRoutes[slot] = selection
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
        cliHarnesses = all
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
            if !isSyncingProfileFields, oldValue != openAIBaseURL {
                invalidateAvailability()
            }
        }
    }

    public var openAIAPIKey: String {
        didSet {
            guard openAIAPIKey != oldValue else { return }
            let secretKey = activeHTTPProfile(for: .openAICompatible).secretKey
            secretStore.setSecret(openAIAPIKey, forKey: secretKey)
            if secretKey == "ai.openAIAPIKey" {
                secretStore.setSecret(openAIAPIKey, forKey: "ai.openAIAPIKey")
            }
            if !isSyncingProfileFields {
                invalidateAvailability()
            }
        }
    }

    public var openAIModel: String {
        didSet {
            storage.set(openAIModel, forKey: "openAIModel")
            syncLegacyFieldToActiveProfile(protocolKind: .openAICompatible) { $0.model = openAIModel }
            if !isSyncingProfileFields, oldValue != openAIModel {
                invalidateAvailability()
            }
        }
    }

    public var anthropicBaseURL: String {
        didSet {
            storage.set(anthropicBaseURL, forKey: "anthropicBaseURL")
            syncLegacyFieldToActiveProfile(protocolKind: .anthropic) { $0.baseURL = anthropicBaseURL }
            if !isSyncingProfileFields, oldValue != anthropicBaseURL {
                invalidateAvailability()
            }
        }
    }

    public var anthropicAPIKey: String {
        didSet {
            guard anthropicAPIKey != oldValue else { return }
            secretStore.setSecret(anthropicAPIKey, forKey: activeHTTPProfile(for: .anthropic).secretKey)
            if activeHTTPProfile(for: .anthropic).secretKey == "ai.anthropicAPIKey" {
                secretStore.setSecret(anthropicAPIKey, forKey: "ai.anthropicAPIKey")
            }
            if !isSyncingProfileFields {
                invalidateAvailability()
            }
        }
    }

    public var anthropicModel: String {
        didSet {
            storage.set(anthropicModel, forKey: "anthropicModel")
            syncLegacyFieldToActiveProfile(protocolKind: .anthropic) { $0.model = anthropicModel }
            if !isSyncingProfileFields, oldValue != anthropicModel {
                invalidateAvailability()
            }
        }
    }

    public var ollamaBaseURL: String {
        didSet {
            storage.set(ollamaBaseURL, forKey: "ollamaBaseURL")
            if oldValue != ollamaBaseURL {
                invalidateAvailability()
            }
        }
    }

    public var ollamaModel: String {
        didSet {
            storage.set(ollamaModel, forKey: "ollamaModel")
            if oldValue != ollamaModel {
                invalidateAvailability()
            }
        }
    }

    public var cliModel: String {
        didSet {
            storage.set(cliModel, forKey: "cliModel")
            if oldValue != cliModel {
                cachedProviderCapabilities = nil
            }
        }
    }

    /// Named HTTP provider profiles (e.g. OpenAI, OpenRouter, DeepSeek, Custom Anthropic).
    public var httpProviderProfiles: [AIHTTPProviderProfile] {
        didSet {
            AIHTTPProviderProfileStore.saveProfiles(httpProviderProfiles, to: storage)
            cachedProviderCapabilities = nil
        }
    }

    public var activeOpenAIProfileId: String {
        didSet {
            AIHTTPProviderProfileStore.setActiveProfileId(activeOpenAIProfileId, for: .openAICompatible, in: storage)
            mirrorActiveProfileToLegacyFields(for: .openAICompatible)
            if oldValue != activeOpenAIProfileId {
                invalidateAvailability()
            }
        }
    }

    public var activeAnthropicProfileId: String {
        didSet {
            AIHTTPProviderProfileStore.setActiveProfileId(activeAnthropicProfileId, for: .anthropic, in: storage)
            mirrorActiveProfileToLegacyFields(for: .anthropic)
            if oldValue != activeAnthropicProfileId {
                invalidateAvailability()
            }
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
        normalized.maxTokens = normalized.maxTokens.map { max(256, $0) }
        guard httpProviderProfiles[idx] != normalized else { return }
        httpProviderProfiles[idx] = normalized
        if normalized.protocolKind == .openAICompatible, activeOpenAIProfileId == normalized.id {
            mirrorActiveProfileToLegacyFields(for: .openAICompatible)
        } else if normalized.protocolKind == .anthropic, activeAnthropicProfileId == normalized.id {
            mirrorActiveProfileToLegacyFields(for: .anthropic)
        }
        invalidateAvailability()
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
        var didChangeActiveProfile = false
        if let fallback = profiles(for: removed.protocolKind).first {
            if removed.protocolKind == .openAICompatible && activeOpenAIProfileId == id {
                activeOpenAIProfileId = fallback.id
                didChangeActiveProfile = true
            } else if removed.protocolKind == .anthropic && activeAnthropicProfileId == id {
                activeAnthropicProfileId = fallback.id
                didChangeActiveProfile = true
            }
        }
        if !didChangeActiveProfile {
            invalidateAvailability()
        }
    }

    public func apiKey(for profile: AIHTTPProviderProfile) -> String {
        secretStore.secret(forKey: profile.secretKey) ?? ""
    }

    public func setAPIKey(_ key: String, for profile: AIHTTPProviderProfile) {
        let previous = secretStore.secret(forKey: profile.secretKey) ?? ""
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
        if previous != key {
            invalidateAvailability()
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
            rolePresetsVersion &+= 1
            cachedSuggestedRolesKey = nil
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

    public var playbooks: [AIPersonalPlaybook] {
        didSet {
            storage.setCodable(playbooks, forKey: "personalPlaybooksJSON")
            boundStore?._aiPlaybooks = playbooks
        }
    }
    @ObservationIgnored private var deletedBuiltInPlaybookIds: Set<String> = []

    public var railPinnedPlaybooks: [AIPersonalPlaybook] {
        playbooks.filter(\.pinToRail)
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
            discoveredCLIContract: discoveredCLIContract,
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
            profileName: resolvedProfileName,
            executionPermissionMode: executionPermissionMode
        )
    }

    /// Resolved capability matrix for the active provider, CLI, model, and endpoint.
    /// Cached and invalidated inside `invalidateAvailability()` so composer renders never
    /// read `FileSecretStore` from disk on every keystroke.
    public var currentProviderCapabilities: AIProviderCapabilities {
        if let cached = cachedProviderCapabilities {
            return cached
        }
        let resolvedModel: String
        let resolvedEndpoint: String?
        switch selectedProvider {
        case .httpOpenAI:
            let profile = activeHTTPProfile(for: .openAICompatible)
            resolvedModel = profile.model
            resolvedEndpoint = profile.baseURL
        case .httpAnthropic:
            let profile = activeHTTPProfile(for: .anthropic)
            resolvedModel = profile.model
            let trimmed = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedEndpoint = trimmed.isEmpty ? nil : trimmed
        case .httpOllama:
            resolvedModel = ollamaModel
            resolvedEndpoint = ollamaBaseURL
        case .localCLI:
            resolvedModel = cliModel.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedEndpoint = nil
        case .appleIntelligence:
            resolvedModel = ""
            resolvedEndpoint = nil
        }
        let resolved = AIProviderCapabilities.resolve(
            provider: selectedProvider,
            cliExecutable: selectedCLI,
            model: resolvedModel,
            baseURL: resolvedEndpoint,
            discoveredContract: discoveredCLIContract
        )
        cachedProviderCapabilities = resolved
        return resolved
    }

    /// Memoized local skill recommendations so keystroke renders do not re-tokenize every
    /// `SKILL.md` description when input is short (`< 3` chars) or unchanged.
    public func memoizedRecommendedSkills(
        for inputText: String,
        screenContext: AmbientScreenContext?,
        activeSkill: AILocalSkill?,
        limit: Int = 2
    ) -> [AILocalSkill] {
        guard limit > 0, !localSkills.isEmpty else { return [] }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInput = trimmed.count < 3 ? "" : trimmed
        let screenSignature: String
        if let ctx = screenContext, ctx.level != .none {
            screenSignature = "\(ctx.level.rawValue)|\(ctx.appName)|\(ctx.bundleIdentifier ?? "")|\(ctx.windowTitle ?? "")|\(ctx.browserURL ?? "")"
        } else {
            screenSignature = ""
        }
        let key = RecommendedSkillsCacheKey(
            effectiveInput: effectiveInput,
            screenContextSignature: screenSignature,
            activeSkillId: activeSkill?.id,
            localSkillsVersion: localSkillsVersion,
            limit: limit
        )
        if cachedRecommendedSkillsKey == key {
            return cachedRecommendedSkills
        }
        let computed = LocalSkillMatcher.recommendedSkills(
            from: localSkills,
            screenContext: screenContext,
            inputText: effectiveInput,
            limit: limit,
            activeSkill: activeSkill
        )
        cachedRecommendedSkillsKey = key
        cachedRecommendedSkills = computed
        return computed
    }

    /// Memoized contextual role intent suggestions keyed by normalized input and role presets version.
    public func memoizedSuggestedRoles(
        for inputText: String,
        limit: Int = 3
    ) -> [AIRolePreset] {
        guard limit > 0 else { return [] }
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, !trimmed.hasPrefix("/") else {
            return []
        }
        let key = SuggestedRolesCacheKey(
            trimmedInput: trimmed,
            rolePresetsVersion: rolePresetsVersion,
            limit: limit
        )
        if cachedSuggestedRolesKey == key {
            return cachedSuggestedRoles
        }
        let computed = RoleIntentSuggester.suggestedRoles(
            for: trimmed,
            enabledRoles: enabledRoles,
            limit: limit
        )
        cachedSuggestedRolesKey = key
        cachedSuggestedRoles = computed
        return computed
    }

    /// Resolves the `AISettingsSnapshot` for a workload slot via `AIModelRouter`.
    public func resolvedSettingsSnapshot(
        for slot: AIExecutionSlot,
        isAppleIntelligenceAvailable: Bool? = nil
    ) -> AISettingsSnapshot? {
        let appleAvailable = isAppleIntelligenceAvailable
            ?? appleIntelligenceAvailabilityOverride
            ?? aiService.checkAppleIntelligenceStatus().isAvailable
        return AIModelRouter.resolveSnapshot(
            for: slot,
            main: currentSettingsSnapshot,
            routes: slotRoutes,
            profiles: httpProviderProfiles,
            storage: storage,
            secretStore: secretStore,
            isAppleIntelligenceAvailable: appleAvailable
        )
    }

    /// Quiet HTTP fallback profile used only when `selectedProvider == .localCLI`
    /// so background memory consolidation never spawns a CLI subprocess.
    public var quietBackgroundHTTPFallbackSnapshot: AISettingsSnapshot? {
        AIModelRouter.resolveSnapshot(
            for: .backgroundMemory,
            main: AISettingsSnapshot(provider: .localCLI, cli: selectedCLI),
            routes: [:],
            profiles: httpProviderProfiles,
            storage: storage,
            secretStore: secretStore,
            isAppleIntelligenceAvailable: false
        )
    }

    /// Executes a single-turn streaming request (e.g. stepped role chip) through
    /// this state's injected `AIAssistantService` and slot-routed provider snapshot.
    @discardableResult
    public func streamEphemeralTurn(
        messages: [AIChatMessage],
        role: AIRolePreset? = nil,
        systemPromptOverride: String?,
        onChunk: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        cancelPendingCLIBatchConsolidation(preserveInFlightTurns: true)
        let resolvedRole = role ?? messages.last?.roleId.flatMap { rid in
            rolePresets.first(where: { $0.id == rid })
                ?? AIQuickActionType(rawValue: rid).map { AIRolePreset.from(action: $0) }
        }
        let resolvedAction = messages.last?.quickAction
            ?? resolvedRole.flatMap { AIQuickActionType(rawValue: $0.id) }
        let rolePolicy = AIRoleCapabilityPolicy.resolve(for: resolvedRole, action: resolvedAction)
        let slot: AIExecutionSlot = rolePolicy.tier == .transform ? .fastWorkflow : .mainAssistant
        let routedSettings = resolvedSettingsSnapshot(for: slot) ?? currentSettingsSnapshot

        var effectiveSystemPrompt = systemPromptOverride
        if isLongTermMemoryEnabled, !isCurrentSessionIncognito, rolePolicy.memoryReadScope == .proceduralRulesOnly {
            let roleId = resolvedRole?.id ?? resolvedAction?.id
            let proceduralBlock = memoryStore.recallPromptBlock(
                query: messages.last?.content ?? "",
                roleId: roleId,
                allowedNamespaces: rolePolicy.allowedReadNamespaces(roleId: roleId),
                allowedTypes: rolePolicy.allowedReadTypes,
                maxChars: 600
            )
            if !proceduralBlock.isEmpty {
                effectiveSystemPrompt = [effectiveSystemPrompt, proceduralBlock]
                    .compactMap { $0 }
                    .joined(separator: "\n\n")
            }
        }

        let request = AIExecutionRequest(
            messages: messages,
            settings: routedSettings,
            systemPromptOverride: effectiveSystemPrompt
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
        preferencesOverride: AIContextPreferences? = nil,
        now: Date = Date()
    ) -> AIContextSnapshot {
        let prefs = preferencesOverride ?? contextPreferences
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
            if prefs.isEnabled(.shelf),
               let plugin = PluginRegistry.shared.plugin(for: "shelf") as? DropShelfPlugin,
               !plugin.state.files.isEmpty {
                let totalSize = ByteCountFormatter.string(fromByteCount: plugin.state.totalByteCount, countStyle: .file)
                let items = plugin.state.files.prefix(10).map { item -> String in
                    let star = item.isFavorite ? "[starred] " : ""
                    let size = item.sizeDescription.isEmpty ? "" : " (\(item.sizeDescription))"
                    return "\(star)\(item.name)\(size) [\(item.ingestMode.rawValue)]"
                }
                externalContributions.append(PurahAIContextContribution(
                    podId: "shelf",
                    displayTitle: "Drop Shelf",
                    summary: "\(plugin.state.files.count) stashed items (\(totalSize))",
                    items: Array(items)
                ))
            }
            if prefs.isEnabled(.scripts),
               let plugin = PluginRegistry.shared.plugin(for: "scripts") as? ScriptRunwayPlugin,
               !plugin.state.enabledActions.isEmpty {
                let items = plugin.state.enabledActions.prefix(10).map { action in
                    action.description.isEmpty
                        ? "\(action.name) [\(action.commandType.rawValue)]"
                        : "\(action.name) [\(action.commandType.rawValue)] — \(action.description)"
                }
                externalContributions.append(PurahAIContextContribution(
                    podId: "scripts",
                    displayTitle: "Script Runway",
                    summary: "\(plugin.state.enabledActions.count) enabled script(s)",
                    items: Array(items)
                ))
            }
            if prefs.isEnabled(.terminal),
               let plugin = PluginRegistry.shared.plugin(for: "terminal") as? TerminalPlugin {
                var items: [String] = []
                if let cwd = plugin.terminalManager.activeTabCurrentDirectory, !cwd.isEmpty {
                    items.append("Working directory: \(cwd)")
                }
                if let last = plugin.state.lastCommandCompletion {
                    items.append("Last command: `\(last.command)` (exit \(last.exitCode), \(last.formattedDuration))")
                }
                externalContributions.append(PurahAIContextContribution(
                    podId: "terminal",
                    displayTitle: "Terminal",
                    summary: "shell: \(plugin.terminalManager.shellName)",
                    items: items
                ))
            }
            if prefs.isEnabled(.music),
               let plugin = PluginRegistry.shared.plugin(for: "music") as? MusicPlugin,
               !plugin.state.track.title.isEmpty {
                let track = plugin.state.track
                let status = track.isPlaying ? "Playing" : "Paused"
                externalContributions.append(PurahAIContextContribution(
                    podId: "music",
                    displayTitle: "Music",
                    summary: "\(status): \(track.title)",
                    items: ["Track: \(track.title)\(track.artist.isEmpty ? "" : " by \(track.artist)")"]
                ))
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

    public var includeBreadcrumbTrailInPrompt: Bool {
        didSet {
            storage.set(includeBreadcrumbTrailInPrompt, forKey: "includeBreadcrumbTrailInPrompt")
        }
    }

    public var isBreadcrumbCaptureEnabled: Bool {
        didSet {
            storage.set(isBreadcrumbCaptureEnabled, forKey: "isBreadcrumbCaptureEnabled")
            perceptionService.isBreadcrumbCaptureEnabled = isBreadcrumbCaptureEnabled
        }
    }

    public var isLongTermMemoryEnabled: Bool {
        didSet {
            storage.set(isLongTermMemoryEnabled, forKey: "isLongTermMemoryEnabled")
        }
    }
    public var isCalmRitualsEnabled: Bool {
        didSet {
            storage.set(isCalmRitualsEnabled, forKey: "isCalmRitualsEnabled")
            if !isCalmRitualsEnabled {
                activeRitualBrief = nil
            }
        }
    }
    public var activeRitualBrief: AIRitualBrief? = nil
    @ObservationIgnored private var dismissedRitualIdOrder: [String] = []
    @ObservationIgnored private weak var lastRitualStore: PurahWorkspaceStore?
    public var dismissedRitualIds: Set<String> {
        Set(dismissedRitualIdOrder)
    }

    public var personalMemories: [PersonalMemoryItem] = []
    public var archivedPersonalMemories: [ArchivedPersonalMemoryItem] = []
    public var episodicDigests: [AISessionEpisodicDigest] = []
    public var memoryCrystals: [MemoryCrystal] = []
    public var activeFocusSeeds: [MemoryCrystal] = []
    public var crystalContourCount: Int = 0
    public var isSleepPreviewRunning: Bool = false
    public var pendingSleepPreviewReport: MemorySleepReport? = nil
    public var lastSleepRunSummary: String? = nil

    public var liveScreenContext: AmbientScreenContext? = nil
    public var isScreenContextAttached: Bool = true
    public var isCapturingWindowVisual: Bool = false
    public var screenCaptureErrorMessage: String? = nil

    public var currentInputText: String = ""
    public var isRefiningOutput: Bool = false
    public var isEditingSource: Bool = false
    public var refineInputText: String = ""
    public var focusRequestCounter: Int = 0
    public var pendingQuickAskFocus: Bool = false
    public var isShowingHistoryPanel: Bool = false {
        didSet {
            if isShowingHistoryPanel && isShowingMemoryBook {
                isShowingMemoryBook = false
            }
        }
    }
    public var isShowingMemoryBook: Bool = false {
        didSet {
            if isShowingMemoryBook && isShowingHistoryPanel {
                isShowingHistoryPanel = false
                historySearchFocusNonce = 0
            }
        }
    }
    public private(set) var activeResonanceMatches: [PersonalResonanceMatch] = []
    public var attachedResonanceMatches: [PersonalResonanceMatch] = []
    public var isResonancePreviewExpanded: Bool = false
    @ObservationIgnored private var dismissedResonanceQuery: String?
    @ObservationIgnored private var resonanceProbeTask: Task<Void, Never>?
    @ObservationIgnored private var lastEpisodicDistillationTask: Task<Void, Never>?
    @ObservationIgnored public var resonanceExternalCandidateProvider: (@MainActor () -> [PersonalResonanceCandidate])? = nil
    public var historySearchFocusNonce: Int = 0
    public var viewingStepIndex: Int? = nil
    public var scrollToMessageId: UUID? = nil
    public var scrollToMessageNonce: Int = 0

    public static let defaultChapterIdleInterval: TimeInterval = AIChatSession.defaultChapterIdleInterval
    private static let workflowBufferSentinelSessionId = "__workflow_buffer__"
    public var workflowMessages: [AIChatMessage] = []
    public var workflowViewingStepIndex: Int? = nil

    /// Which field opened the slash menu. The follow-up bar and the composer
    /// share one menu, and only one of them is on screen at a time, but the
    /// token has to be removed from the field it was typed in.
    public internal(set) var slashTarget: SlashInputTarget = .composer

    public var selectedRole: AIRolePreset {
        rolePresets.first(where: { $0.id == selectedRoleId })
            ?? rolePresets.first(where: { $0.id == AIQuickActionType.ask.id })
            ?? rolePresets.first(where: { !$0.isTransform })
            ?? rolePresets.first
            ?? AIRolePreset.from(action: .ask)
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
    /// Per-draft keys currently executing an async `.shell` draft (prevents duplicate clicks).
    public var runningActionDraftKeys: Set<String> = []

    public static func actionDraftKey(messageId: UUID, index: Int) -> String {
        "\(messageId.uuidString)#\(index)"
    }

    public func isActionDraftSaved(messageId: UUID, index: Int, totalCount: Int) -> Bool {
        if savedActionDraftKeys.contains(Self.actionDraftKey(messageId: messageId, index: index)) {
            return true
        }
        if totalCount == 1 && savedActionDraftIDs.contains(messageId) {
            return true
        }
        if let msg = sessions.lazy.flatMap(\.messages).first(where: { $0.id == messageId }),
           msg.savedDraftIndices?.contains(index) == true {
            return true
        }
        return false
    }

    public func markActionDraftSaved(messageId: UUID, index: Int, totalCount: Int) {
        savedActionDraftKeys.insert(Self.actionDraftKey(messageId: messageId, index: index))
        if totalCount == 1 {
            savedActionDraftIDs.insert(messageId)
        }
        if let sIdx = sessions.firstIndex(where: { $0.messages.contains(where: { $0.id == messageId }) }),
           let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == messageId }) {
            var indices = sessions[sIdx].messages[mIdx].savedDraftIndices ?? []
            if !indices.contains(index) {
                indices.append(index)
                sessions[sIdx].messages[mIdx].savedDraftIndices = indices
                persistSession(sessions[sIdx])
            }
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
    public var liveStatusText: String? = nil
    public var mcpDiscoveryCounts: [String: Int] = [:]
    public var mcpDiscoveryErrors: [String: String] = [:]
    public var discoveringMCPServerIds: Set<String> = []
    public var capturedSelection: String? = nil
    public var capturedSourceApp: String? = nil
    public var stagedAttachments: [AIAttachmentItem] = [] {
        didSet {
            refreshDropTriage(runOCR: !PurahPluginFileStorage.isRunningTests)
        }
    }
    public private(set) var triageSuggestions: [AIDropTriageSuggestion] = []
    @ObservationIgnored private var attachmentOCRCache: [UUID: String] = [:]
    @ObservationIgnored private var triageOCRTask: Task<Void, Never>?
    public var activeQuickAction: AIQuickActionType? = nil
    public var activeRole: AIRolePreset? = nil

    // MARK: - Staged Drop State
    public var stagedDropText: String? = nil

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

    public var isCurrentSessionIncognito: Bool {
        activeSession?.isIncognito ?? false
    }

    public func toggleCurrentSessionIncognito() {
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }
        sessions[idx].isIncognito.toggle()
        sessions[idx].updatedAt = Date()
        persistSession(sessions[idx])
        if sessions[idx].isIncognito {
            resonanceProbeTask?.cancel()
            resonanceProbeTask = nil
            activeResonanceMatches = []
            attachedResonanceMatches = []
            isResonancePreviewExpanded = false
        }
    }

    public func activeChapterMessages(in messages: [AIChatMessage]) -> [AIChatMessage] {
        AIChatSession.activeChapterMessages(in: messages)
    }

    @discardableResult
    public func insertChapterBoundaryIfNeeded(
        now: Date = Date(),
        calendar: Calendar = .current,
        deferCLIBatchToPostStream: Bool = false
    ) -> Bool {
        guard let sessionIdx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return false }
        let messages = sessions[sessionIdx].messages
        guard !messages.isEmpty else { return false }
        if messages.last?.isChapterBoundary == true {
            return false
        }
        let chapterMsgs = activeChapterMessages(in: messages)
        guard let lastMsg = chapterMsgs.last else { return false }

        let reason: AIChapterBoundaryReason?
        if !calendar.isDate(lastMsg.timestamp, inSameDayAs: now) && now > lastMsg.timestamp {
            reason = .newDay
        } else if now.timeIntervalSince(lastMsg.timestamp) >= Self.defaultChapterIdleInterval {
            reason = .idleGap
        } else {
            reason = nil
        }

        guard let boundaryReason = reason else { return false }
        appendChapterBoundary(
            toSessionAt: sessionIdx,
            reason: boundaryReason,
            now: now,
            deferCLIBatchToPostStream: deferCLIBatchToPostStream
        )
        return true
    }

    @discardableResult
    public func startNewTopic(now: Date = Date()) -> Bool {
        stopStreaming()
        AIPermissionBridge.shared.clearSessionApprovals()
        isEditingSource = false
        isRefiningOutput = false
        viewingStepIndex = nil
        guard let sessionIdx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return false }
        let messages = sessions[sessionIdx].messages
        guard !messages.isEmpty else { return false }
        if messages.last?.isChapterBoundary == true {
            return false
        }
        let chapterMsgs = activeChapterMessages(in: messages)
        guard !chapterMsgs.isEmpty else { return false }

        appendChapterBoundary(
            toSessionAt: sessionIdx,
            reason: .manualNewTopic,
            now: now,
            deferCLIBatchToPostStream: false
        )
        return true
    }

    private func appendChapterBoundary(
        toSessionAt sessionIdx: Int,
        reason: AIChapterBoundaryReason,
        now: Date,
        deferCLIBatchToPostStream: Bool
    ) {
        let sessionSnapshot = sessions[sessionIdx]
        let finishedChapter = activeChapterMessages(in: sessionSnapshot.messages)
        if isLongTermMemoryEnabled && !sessionSnapshot.isIncognito {
            let digestId = "\(sessionSnapshot.id)_chapter_\(UUID().uuidString.prefix(8).lowercased())"
            if let digest = PersonalMemoryStore.makeEpisodicDigest(
                from: sessionSnapshot,
                messages: finishedChapter,
                digestId: digestId,
                updatedAt: now
            ) {
                memoryStore.saveEpisodicDigest(digest)
                refreshMemorySnapshot()
                scheduleAsyncEpisodicDigestDistillation(
                    session: sessionSnapshot,
                    messages: finishedChapter,
                    digestId: digestId
                )
            }

            if shouldUseCLIBatchMemoryConsolidation {
                let batchTurns = drainUnconsolidatedChapterTurns(from: finishedChapter)
                if !batchTurns.isEmpty {
                    if deferCLIBatchToPostStream {
                        pendingCLIBatchTurns.append(contentsOf: batchTurns)
                    } else {
                        triggerCLIBatchConsolidation(
                            turns: batchTurns,
                            sessionId: sessionSnapshot.id,
                            activeAppBundleId: isScreenContextAttached ? liveScreenContext?.bundleIdentifier : nil,
                            now: now
                        )
                    }
                }
            }
        }

        let boundary = AIChatMessage(
            role: .system,
            content: "",
            timestamp: now,
            isChapterBoundary: true,
            chapterReason: reason
        )
        sessions[sessionIdx].messages.append(boundary)
        sessions[sessionIdx].cliSessionId = nil
        sessions[sessionIdx].cliSessionExecutableId = nil
        sessions[sessionIdx].rollingSummary = nil
        sessions[sessionIdx].lastConsolidatedMessageCount = 0
        sessions[sessionIdx].updatedAt = now
        persistSession(sessions[sessionIdx])
    }

    public func resetWorkflowBuffer() {
        stopStreaming()
        workflowMessages.removeAll()
        workflowViewingStepIndex = nil
        isEditingSource = false
        isRefiningOutput = false
        refineInputText = ""
        currentInputText = ""
        capturedSelection = nil
        stagedDropText = nil
        activeSkill = nil
    }

    /// Clears the transient stateless transform card and returns to the Personal Assistant timeline.
    public func returnToAssistantTimeline() {
        stopStreaming()
        workflowMessages.removeAll()
        workflowViewingStepIndex = nil
        isEditingSource = false
        isRefiningOutput = false
        refineInputText = ""
        activeRole = nil
        activeQuickAction = nil
        if rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
            selectedRoleId = AIQuickActionType.ask.id
        } else if let firstAssistant = rolePresets.first(where: { !$0.isTransform }) {
            selectedRoleId = firstAssistant.id
        } else {
            selectedRoleId = AIQuickActionType.ask.id
        }
        focusRequestCounter &+= 1
    }

    /// Executes a 1-click contextual role suggestion from the Assistant composer:
    /// Transform roles open the stateless Transform workbench and immediately run on `currentInputText`;
    /// Non-transform roles send directly on the continuous Personal Assistant timeline.
    public func applySuggestedRole(_ chosenRole: AIRolePreset) {
        let trimmed = currentInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let policy = AIRoleCapabilityPolicy.resolve(for: chosenRole)
        if policy.tier == .transform {
            workflowMessages.removeAll()
            workflowViewingStepIndex = nil
            isEditingSource = false
            isRefiningOutput = false
            refineInputText = ""
            stagedDropText = nil
            selectedRoleId = chosenRole.id
            currentInputText = trimmed
            sendPrompt(trimmed, role: chosenRole, originalSelection: trimmed)
        } else {
            currentInputText = ""
            stagedDropText = nil
            if rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
                selectedRoleId = AIQuickActionType.ask.id
            }
            sendPrompt(trimmed, role: chosenRole, includeHistory: policy.tier == .assistant)
        }
    }

    public func promoteWorkflowResultToAssistant(_ text: String, roleTitle: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
            selectedRoleId = AIQuickActionType.ask.id
        } else if let firstAssistant = rolePresets.first(where: { !$0.isTransform }) {
            selectedRoleId = firstAssistant.id
        }
        isEditingSource = false
        isRefiningOutput = false
        currentInputText = trimmed
        capturedSelection = trimmed
        focusRequestCounter &+= 1
    }

    public func toggleStarMessage(id: UUID, inSession sessionId: String? = nil) {
        let preferredId = sessionId ?? activeSessionId
        if let sIdx = sessions.firstIndex(where: { $0.id == preferredId }) {
            _ = hydrateSessionIfNeeded(id: sessions[sIdx].id)
            if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == id }) {
                sessions[sIdx].messages[mIdx].isStarred.toggle()
                sessions[sIdx].updatedAt = Date()
                persistSession(sessions[sIdx])
                return
            }
        }

        for sIdx in sessions.indices {
            _ = hydrateSessionIfNeeded(id: sessions[sIdx].id)
            if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == id }) {
                sessions[sIdx].messages[mIdx].isStarred.toggle()
                sessions[sIdx].updatedAt = Date()
                persistSession(sessions[sIdx])
                return
            }
        }
    }

    public func requestScrollToMessage(_ messageId: UUID, inSession sessionId: String? = nil) {
        if let sessionId, sessionId != activeSessionId, sessions.contains(where: { $0.id == sessionId }) {
            switchSession(to: sessionId)
        }
        if selectedRole.isTransform {
            if rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
                selectedRoleId = AIQuickActionType.ask.id
            } else if let firstAssistant = rolePresets.first(where: { !$0.isTransform }) {
                selectedRoleId = firstAssistant.id
            }
        }
        scrollToMessageId = messageId
        scrollToMessageNonce &+= 1
    }

    public func searchAndSavedResults(
        query: String,
        filter: AISearchFilterTab
    ) -> [AISearchLookupResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [AISearchLookupResult] = []

        for session in sessions {
            let messages = !session.messages.isEmpty
                ? session.messages
                : (transcriptStore.loadMessages(sessionId: session.id) ?? [])
            for msg in messages where !msg.isChapterBoundary && msg.role != .system && !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if filter == .starred && !msg.isStarred {
                    continue
                }
                if !trimmed.isEmpty {
                    let matchesContent = msg.content.localizedCaseInsensitiveContains(trimmed)
                    let matchesReasoning = msg.reasoningContent?.localizedCaseInsensitiveContains(trimmed) == true
                    let matchesTitle = session.title.localizedCaseInsensitiveContains(trimmed)
                    if !matchesContent && !matchesReasoning && !matchesTitle {
                        continue
                    }
                }
                results.append(.timelineMessage(
                    sessionId: session.id,
                    sessionTitle: session.title,
                    message: msg
                ))
            }
        }

        return results.sorted { $0.timestamp > $1.timestamp }
    }

    // MARK: - Step Version History Navigation
    public var workflowSteps: [(user: AIChatMessage?, assistant: AIChatMessage)] {
        var steps: [(user: AIChatMessage?, assistant: AIChatMessage)] = []
        for (index, msg) in workflowMessages.enumerated() where msg.role == .assistant {
            let precedingUser = workflowMessages[..<index].reversed().first(where: { $0.role == .user })
            steps.append((user: precedingUser, assistant: msg))
        }
        return steps
    }

    public var workflowEffectiveStepIndex: Int {
        guard !workflowSteps.isEmpty else { return 0 }
        if let explicit = workflowViewingStepIndex {
            return min(max(explicit, 0), workflowSteps.count - 1)
        }
        return max(workflowSteps.count - 1, 0)
    }

    public var currentViewedWorkflowAssistantMessage: AIChatMessage? {
        guard !workflowSteps.isEmpty, workflowEffectiveStepIndex < workflowSteps.count else { return nil }
        return workflowSteps[workflowEffectiveStepIndex].assistant
    }

    public var currentViewedWorkflowUserMessage: AIChatMessage? {
        guard !workflowSteps.isEmpty, workflowEffectiveStepIndex < workflowSteps.count else { return nil }
        return workflowSteps[workflowEffectiveStepIndex].user
    }

    public func stepWorkflowHistory(by delta: Int) {
        isEditingSource = false
        guard !workflowSteps.isEmpty else {
            workflowViewingStepIndex = 0
            return
        }
        let target = workflowEffectiveStepIndex + delta
        workflowViewingStepIndex = min(max(target, 0), max(workflowSteps.count - 1, 0))
    }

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
        if selectedRole.isTransform, let wf = currentViewedWorkflowAssistantMessage {
            return wf
        }
        guard totalStepsCount > 0, effectiveStepIndex < assistantSteps.count else {
            return currentViewedWorkflowAssistantMessage
        }
        return assistantSteps[effectiveStepIndex].assistant
    }

    public var currentViewedUserMessage: AIChatMessage? {
        if selectedRole.isTransform, let wf = currentViewedWorkflowUserMessage {
            return wf
        }
        guard totalStepsCount > 0, effectiveStepIndex < assistantSteps.count else {
            return currentViewedWorkflowUserMessage
        }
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
        let prevOutput: String
        if selectedRole.isTransform, let wfOut = currentViewedWorkflowAssistantMessage?.content, !wfOut.isEmpty {
            prevOutput = wfOut
        } else {
            prevOutput = currentViewedAssistantMessage?.content ?? ""
        }
        guard !prevOutput.isEmpty else { return }
        currentInputText = prevOutput
        selectedRoleId = nextRole.id
        sendPrompt(prevOutput, role: nextRole, originalSelection: prevOutput)
    }

    public func switchRoleInTopBar(to role: AIRolePreset, sourceText: String = "") {
        selectedRoleId = role.id
        isEditingSource = false

        if role.isTransform {
            if let wfIdx = workflowSteps.lastIndex(where: { step in
                step.assistant.roleId == role.id ||
                step.assistant.quickAction?.id == role.id ||
                step.user?.roleId == role.id ||
                step.user?.quickAction?.id == role.id
            }) {
                workflowViewingStepIndex = wfIdx
                return
            }
        }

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

        // Personal playbooks
        for playbook in playbooks {
            items.append(
                AISlashCommandItem(
                    trigger: playbook.slashTrigger,
                    title: playbook.resolvedTitle,
                    subtitle: playbook.resolvedSubtitle,
                    icon: playbook.systemIcon,
                    colorHex: "#A855F7",
                    kind: .playbook(playbook)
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

            if case .playbook = item.kind, "playbook".hasPrefix(query) || "playbooks".hasPrefix(query) {
                return true
            }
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
        guard isSlashMenuVisible || !slashQuery.isEmpty || slashTokenRange != nil || selectedSlashIndex != 0 else {
            return
        }
        self.isSlashMenuVisible = false
        self.slashQuery = ""
        self.slashTokenRange = nil
        self.selectedSlashIndex = 0
        self.previousSlashQuery = ""
    }

    public func checkSlashTrigger(
        in text: String,
        cursorLocation: Int,
        editing target: SlashInputTarget = .composer
    ) {
        if !isSlashMenuVisible && !text.contains("/") {
            return
        }
        if slashTarget != target {
            slashTarget = target
        }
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
        let nextRange = NSRange(location: tokenStart, length: tokenLength)
        if self.slashQuery != query {
            self.slashQuery = query
        }
        if self.slashTokenRange != nextRange {
            self.slashTokenRange = nextRange
        }
        if !self.isSlashMenuVisible {
            self.isSlashMenuVisible = true
        }

        // A narrower result list is a different list: keeping the old index
        // means the highlighted row silently becomes a different command under
        // the cursor, and Enter commits something the user never aimed at.
        if query != previousSlashQuery {
            if self.selectedSlashIndex != 0 {
                self.selectedSlashIndex = 0
            }
            previousSlashQuery = query
        } else {
            let count = filteredSlashCommands.count
            let clamped = count > 0 ? min(self.selectedSlashIndex, count - 1) : 0
            if self.selectedSlashIndex != clamped {
                self.selectedSlashIndex = clamped
            }
        }
    }

    public func selectSlashCommand(_ item: AISlashCommandItem) {
        switch item.kind {
        case .role(let role):
            self.selectedRoleId = role.id
            self.activeRole = role
            self.activeQuickAction = AIQuickActionType(rawValue: role.id)
            removeSlashTokenFromInput()
            dismissSlashMenu()
        case .skill(let skill):
            self.activeSkill = skill
            removeSlashTokenFromInput()
            dismissSlashMenu()
        case .playbook(let playbook):
            let target = slashTarget
            removeSlashTokenFromInput()
            dismissSlashMenu()
            let remaining: String = {
                let raw = (target == .composer ? currentInputText : refineInputText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return raw
            }()
            if target == .composer {
                currentInputText = ""
            } else {
                refineInputText = ""
            }
            runPlaybook(
                playbook,
                customInput: remaining.isEmpty ? nil : remaining,
                store: boundStore
            )
        }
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
        crystalService: MemoryCrystalService? = nil,
        transcriptStore: AISessionTranscriptStore? = nil,
        memoryConsolidator: MemoryConsolidator? = nil,
        voiceInputService: AIVoiceInputService? = nil
    ) {
        let resolvedMemoryStore = memoryStore ?? PersonalMemoryStore(fileStorage: repository.storage)
        let resolvedCrystalService = crystalService ?? MemoryCrystalService(memoryStore: resolvedMemoryStore)
        let resolvedTranscriptStore = transcriptStore ?? AISessionTranscriptStore(fileStorage: repository.storage)
        let resolvedConsolidator = memoryConsolidator ?? MemoryConsolidator(store: resolvedMemoryStore)
        let resolvedVoiceService = voiceInputService ?? AIVoiceInputService()

        self.storage = storage
        self.aiService = aiService
        self.pluginAIBridge = pluginAIBridge
        self.perceptionService = perceptionService
        self.mcpClient = mcpClient
        self.memoryStore = resolvedMemoryStore
        self.crystalService = resolvedCrystalService
        self.transcriptStore = resolvedTranscriptStore
        self.memoryConsolidator = resolvedConsolidator
        self.voiceInputService = resolvedVoiceService
        self.repository = repository
        self.secretStore = secretStore

        let storedProviderRaw = storage.string(forKey: "selectedProvider")
        let storedCLIRaw = storage.string(forKey: "selectedCLI")

        if let rawPerm = storage.string(forKey: "executionPermissionMode"),
           let parsedPerm = AIExecutionPermissionMode(rawValue: rawPerm) {
            self.executionPermissionMode = parsedPerm
        } else {
            self.executionPermissionMode = .smartAuto
        }

        let initialProvider: AIProviderKind = {
            if let raw = storedProviderRaw, let parsed = AIProviderKind(rawValue: raw) {
                return parsed
            }
            if PurahPluginFileStorage.isRunningTests {
                return .appleIntelligence
            }
            // First-launch zero-config auto-selection:
            // 1. Existing OpenAI-compatible credentials
            if let key = secretStore.secret(forKey: "ai.openAIAPIKey"),
               !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .httpOpenAI
            }
            // 2. Installed local agent CLI (Pi first, then Claude, then Codex)
            if AIAssistantService.resolveCLIPathStatic(for: .pi) != nil
                || AIAssistantService.resolveCLIPathStatic(for: .claude) != nil
                || AIAssistantService.resolveCLIPathStatic(for: .codex) != nil {
                return .localCLI
            }
            // 3. On-device Apple Intelligence when available
            if aiService.checkAppleIntelligenceStatus().isAvailable {
                return .appleIntelligence
            }
            // 4. Default to OpenAI Compatible so the user sees actionable setup
            return .httpOpenAI
        }()

        let savedOllamaBaseURL = storage.string(forKey: "ollamaBaseURL") ?? "http://localhost:11434"
        let savedOllamaModel = storage.string(forKey: "ollamaModel") ?? "llama3.2"

        // Preserve the invocation produced by the removed Ollama preset only
        // when no custom CLI is already configured. A stored custom path is a
        // later, deliberate choice and must not be rewritten by this migration.
        let storedCLIPath = storage.string(forKey: "customCLIPath")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if storedCLIRaw == "ollama", storedCLIPath.isEmpty {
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
        let resolvedCLI: AICLIExecutable = {
            if let stored = storage.string(forKey: "selectedCLI"), !stored.isEmpty {
                return AICLIExecutable.resolved(fromStored: stored)
            }
            if !PurahPluginFileStorage.isRunningTests {
                for candidate in [AICLIExecutable.pi, .claude, .codex] {
                    if AIAssistantService.resolveCLIPathStatic(for: candidate) != nil {
                        return candidate
                    }
                }
            }
            return AICLIExecutable.resolved(fromStored: nil)
        }()
        self.selectedCLI = resolvedCLI

        var harnesses = CLIHarnessStore.loadAll(from: storage)
        if harnesses.isEmpty, storage.string(forKey: "customCLIArguments") != nil {
            let storedArguments = storage.string(forKey: "customCLIArguments") ?? "{prompt}"
            let inferred: Bool
            if let source = storage.string(forKey: "customCLIArgumentsSource") {
                inferred = source == "inferred"
            } else {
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

        FileSecretStore.migrateLegacyDefaultsKey(
            "purah.plugin.ai.openAIAPIKey", to: "ai.openAIAPIKey", store: secretStore
        )
        FileSecretStore.migrateLegacyDefaultsKey(
            "purah.plugin.ai.anthropicAPIKey", to: "ai.anthropicAPIKey", store: secretStore
        )
        var loadedProfiles = AIHTTPProviderProfileStore.loadProfiles(from: storage)
        let effectiveProvider: AIProviderKind
        if initialProvider == .httpOllama {
            let normalizedOllamaBase: String = {
                var trimmed = savedOllamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    trimmed = "http://localhost:11434"
                }
                while trimmed.hasSuffix("/") {
                    trimmed.removeLast()
                }
                if trimmed.hasSuffix("/v1") || trimmed.hasSuffix("/chat/completions") {
                    return trimmed
                }
                return "\(trimmed)/v1"
            }()
            let resolvedOllamaModel = savedOllamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "llama3.2"
                : savedOllamaModel.trimmingCharacters(in: .whitespacesAndNewlines)

            let migratedProfile: AIHTTPProviderProfile
            if let existingIdx = loadedProfiles.firstIndex(where: {
                $0.protocolKind == .openAICompatible
                    && ($0.id == "migrated-local-ollama" || ($0.name == "Local Ollama" && $0.baseURL == normalizedOllamaBase))
            }) {
                loadedProfiles[existingIdx].baseURL = normalizedOllamaBase
                loadedProfiles[existingIdx].model = resolvedOllamaModel
                migratedProfile = loadedProfiles[existingIdx]
            } else {
                let created = AIHTTPProviderProfile(
                    id: "migrated-local-ollama",
                    name: "Local Ollama",
                    protocolKind: .openAICompatible,
                    baseURL: normalizedOllamaBase,
                    model: resolvedOllamaModel,
                    maxTokens: nil
                )
                loadedProfiles.append(created)
                migratedProfile = created
            }
            AIHTTPProviderProfileStore.saveProfiles(loadedProfiles, to: storage)
            AIHTTPProviderProfileStore.setActiveProfileId(migratedProfile.id, for: .openAICompatible, in: storage)
            storage.set(AIProviderKind.httpOpenAI.rawValue, forKey: "selectedProvider")
            effectiveProvider = .httpOpenAI
        } else {
            effectiveProvider = initialProvider
        }
        self.selectedProvider = effectiveProvider
        if storedProviderRaw == nil && !PurahPluginFileStorage.isRunningTests {
            storage.set(effectiveProvider.rawValue, forKey: "selectedProvider")
        }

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
        self.ollamaBaseURL = savedOllamaBaseURL
        self.ollamaModel = savedOllamaModel
        self.cliModel = storage.string(forKey: "cliModel") ?? ""
        self.slotRoutes = AIModelRouterStore.load(from: storage)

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

        let deletedBuiltInPlaybooks = Set(
            storage.codable(forKey: "deletedBuiltInPlaybookIds", as: [String].self) ?? []
        )
        self.deletedBuiltInPlaybookIds = deletedBuiltInPlaybooks
        if let storedPlaybooks = storage.codable(forKey: "personalPlaybooksJSON", as: [AIPersonalPlaybook].self) {
            var mergedPlaybooks = storedPlaybooks
            let existingIds = Set(storedPlaybooks.map(\.id))
            for builtIn in AIPersonalPlaybook.defaultBuiltInPlaybooks()
            where !existingIds.contains(builtIn.id) && !deletedBuiltInPlaybooks.contains(builtIn.id) {
                mergedPlaybooks.append(builtIn)
            }
            self.playbooks = mergedPlaybooks
            if mergedPlaybooks.count != storedPlaybooks.count {
                storage.setCodable(mergedPlaybooks, forKey: "personalPlaybooksJSON")
            }
        } else {
            let defaults = AIPersonalPlaybook.defaultBuiltInPlaybooks()
            self.playbooks = defaults
            storage.setCodable(defaults, forKey: "personalPlaybooksJSON")
        }

        if let actions = storage.codable(forKey: "enabledActions", as: [AIQuickActionType].self) {
            self.enabledActions = actions
        } else {
            self.enabledActions = resolvedPresets.filter(\.isEnabled).compactMap { AIQuickActionType(rawValue: $0.id) }
        }

        if resolvedPresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
            self.selectedRoleId = AIQuickActionType.ask.id
        } else if let firstNonTransform = resolvedPresets.first(where: { !$0.isTransform }) {
            self.selectedRoleId = firstNonTransform.id
        } else {
            self.selectedRoleId = resolvedPresets.first?.id ?? AIQuickActionType.ask.id
        }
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

        if storage.string(forKey: "includeBreadcrumbTrailInPrompt") != nil {
            self.includeBreadcrumbTrailInPrompt = storage.bool(forKey: "includeBreadcrumbTrailInPrompt")
        } else {
            self.includeBreadcrumbTrailInPrompt = false
        }

        let breadcrumbCaptureEnabled: Bool
        if storage.string(forKey: "isBreadcrumbCaptureEnabled") != nil {
            breadcrumbCaptureEnabled = storage.bool(forKey: "isBreadcrumbCaptureEnabled")
        } else {
            breadcrumbCaptureEnabled = true
        }
        self.isBreadcrumbCaptureEnabled = breadcrumbCaptureEnabled
        perceptionService.isBreadcrumbCaptureEnabled = breadcrumbCaptureEnabled

        if storage.string(forKey: "isLongTermMemoryEnabled") != nil {
            self.isLongTermMemoryEnabled = storage.bool(forKey: "isLongTermMemoryEnabled")
        } else {
            self.isLongTermMemoryEnabled = true
        }
        if storage.string(forKey: "isCalmRitualsEnabled") != nil {
            self.isCalmRitualsEnabled = storage.bool(forKey: "isCalmRitualsEnabled")
        } else {
            self.isCalmRitualsEnabled = true
        }
        if let storedDismissedRituals = storage.codable(forKey: "dismissedRitualIds", as: [String].self) {
            self.dismissedRitualIdOrder = Array(storedDismissedRituals.suffix(60))
        } else {
            self.dismissedRitualIdOrder = []
        }
        self.personalMemories = resolvedMemoryStore.activeItems()
        self.archivedPersonalMemories = resolvedMemoryStore.archivedItems()
        self.episodicDigests = resolvedMemoryStore.episodicDigests()
        self.memoryCrystals = resolvedCrystalService.allCrystals(includeDormant: true)
        self.activeFocusSeeds = resolvedCrystalService.activeSeeds()
        self.crystalContourCount = resolvedCrystalService.contourCount()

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
        configureSubagentManager()
    }

    // MARK: - Background Subagent Manager Wiring
    private func configureSubagentManager() {
        subagentManager.runner = { [weak self] job, callbacks in
            guard let self else {
                throw CancellationError()
            }
            return try await self.runSubagentWorker(job: job, callbacks: callbacks)
        }
        subagentManager.onJobFinished = { [weak self] job in
            self?.handleSubagentJobFinished(job)
        }
    }

    private func runSubagentWorker(
        job: AISubagentJob,
        callbacks: AISubagentWorkerCallbacks
    ) async throws -> AISubagentExecutionOutcome {
        let settings = resolvedSettingsSnapshot(for: .mainAssistant) ?? currentSettingsSnapshot
        let capabilities = AIProviderCapabilities.resolve(
            provider: settings.provider,
            cliExecutable: settings.cli,
            model: settings.model ?? "",
            baseURL: settings.endpoint,
            discoveredContract: settings.discoveredCLIContract
        )
        let now = Date()

        let (skillEnrichedPrompt, _) = AIAssistantService.enrichPromptWithLocalSkills(
            job.prompt,
            skills: skillConfig,
            allowedPaths: allowedFilePaths,
            activeSkill: nil,
            availableSkills: localSkills,
            skillDelivery: AIAssistantService.skillDelivery(for: settings.provider, cli: settings.cli)
        )
        let skillDirectories = AIAssistantService.skillDirectories(
            activeSkill: nil,
            prompt: job.prompt,
            availableSkills: localSkills
        )

        let originIsIncognito = job.originSessionId.flatMap { sid in
            sessions.first(where: { $0.id == sid })?.isIncognito
        } ?? isCurrentSessionIncognito
        let allowMemory = isLongTermMemoryEnabled && !originIsIncognito

        var dynamicParts: [String] = [AIActionDraftParser.clockContextLine(now: now)]
        if allowMemory {
            let activeAppBundleId = isScreenContextAttached ? liveScreenContext?.bundleIdentifier : nil
            let askPolicy = AIRoleCapabilityPolicy.resolve(for: nil, action: .ask)
            let allowedNS = askPolicy.allowedReadNamespaces(
                roleId: AIQuickActionType.ask.id,
                activeAppBundleId: activeAppBundleId
            )
            let dynamicMemory = memoryStore.dynamicRecallBlock(
                query: job.prompt,
                activeAppBundleId: activeAppBundleId,
                roleId: AIQuickActionType.ask.id,
                allowedNamespaces: allowedNS,
                now: now
            )
            if !dynamicMemory.isEmpty {
                dynamicParts.append(dynamicMemory)
            }
        }

        let workspaceContext = workspaceContextSnapshot(now: now).promptBlock()
        if !workspaceContext.isEmpty {
            dynamicParts.append(workspaceContext)
        }

        if let workDir = job.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
           !workDir.isEmpty {
            dynamicParts.append("Working directory: \(workDir)")
        }

        dynamicParts.append(skillEnrichedPrompt)
        let enrichedPrompt = dynamicParts
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        var systemParts: [String] = [
            """
            You are Purah's isolated background subagent worker.
            Complete the assigned task thoroughly, accurately, and concisely.
            Lead with a crisp summary of findings or results, followed by supporting details if helpful.
            CRITICAL: Do NOT emit `purah-subagent` blocks or attempt to spawn recursive subagents.
            """
        ]
        if allowMemory {
            let staticCoreBlock = memoryStore.staticCoreProfileBlock()
            if !staticCoreBlock.isEmpty {
                systemParts.append(staticCoreBlock)
            }
        }
        let systemPrompt = systemParts.joined(separator: "\n\n")

        let capturedSkillConfig = skillConfig
        let capturedAllowedPaths = allowedFilePaths
        let capturedContextPrefs = contextPreferences
        let capturedLongTermMemory = allowMemory
        let capturedMCPServers = mcpServers
        let capturedMCPClient = mcpClient
        let capturedMCPConfigPath = AIAssistantService.mcpConfigPath(servers: mcpServers)
        let hasEnabledMCP = capturedMCPServers.contains {
            $0.isEnabled && !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let askRole = rolePresets.first(where: { $0.id == AIQuickActionType.ask.id })
            ?? AIRolePreset.from(action: .ask)
        let podReader: AIToolOrchestrator.WorkspacePodReader = { [weak self] podId in
            await MainActor.run {
                self?.readWorkspacePodContribution(podId: podId)
            }
        }
        let searchHandlerBlock: AIToolOrchestrator.WorkspaceSearchHandler = { [weak self] query, source, limit in
            await MainActor.run {
                self?.searchWorkspace(query: query, source: source, limit: limit)
                    ?? "Workspace search unavailable."
            }
        }
        let searchHandler: AIToolOrchestrator.WorkspaceSearchHandler? =
            (capturedContextPrefs.hasAnyEnabledSource || capturedLongTermMemory) ? searchHandlerBlock : nil

        let toolSession: AIToolExecutionSession?
        if capabilities.supportsInAppToolLoop {
            callbacks.onStatus("ai.status.runningSubagent".localized)
            if hasEnabledMCP {
                toolSession = await AIToolOrchestrator.buildSession(
                    role: askRole,
                    action: .ask,
                    skillConfig: capturedSkillConfig,
                    allowedPaths: capturedAllowedPaths,
                    contextPreferences: capturedContextPrefs,
                    mcpServers: capturedMCPServers,
                    mcpClient: capturedMCPClient,
                    workspacePodReader: podReader,
                    workspaceSearchHandler: searchHandler,
                    maxRounds: AIToolExecutionSession.subagentDefaultMaxRounds,
                    onStepStarted: {
                        callbacks.onStepStarted($0)
                        callbacks.onStatus($0.displayTitle)
                    },
                    onStepCompleted: { callbacks.onStepCompleted($0) },
                    allowLocalExecutionTools: true,
                    permissionMode: settings.executionPermissionMode,
                    workingDirectory: job.workingDirectory,
                    sourceLabel: job.title
                )
            } else {
                toolSession = AIToolOrchestrator.buildLocalSession(
                    role: askRole,
                    action: .ask,
                    skillConfig: capturedSkillConfig,
                    allowedPaths: capturedAllowedPaths,
                    contextPreferences: capturedContextPrefs,
                    workspacePodReader: podReader,
                    workspaceSearchHandler: searchHandler,
                    maxRounds: AIToolExecutionSession.subagentDefaultMaxRounds,
                    onStepStarted: {
                        callbacks.onStepStarted($0)
                        callbacks.onStatus($0.displayTitle)
                    },
                    onStepCompleted: { callbacks.onStepCompleted($0) },
                    allowLocalExecutionTools: true,
                    permissionMode: settings.executionPermissionMode,
                    workingDirectory: job.workingDirectory,
                    sourceLabel: job.title
                )
            }
        } else {
            if settings.provider == .localCLI {
                callbacks.onStatus(String(format: "ai.status.startingCLI".localized, settings.cli.displayName))
            }
            toolSession = nil
        }

        let userMessage = AIChatMessage(
            role: .user,
            content: enrichedPrompt,
            attachments: job.attachments,
            timestamp: now,
            quickAction: .ask,
            roleTitle: job.title,
            roleId: "subagent"
        )
        let request = AIExecutionRequest(
            messages: [userMessage],
            settings: settings,
            systemPromptOverride: systemPrompt,
            skillDirectories: skillDirectories,
            mcpConfigPath: capturedMCPConfigPath,
            resumeCLISessionId: nil,
            toolSession: toolSession,
            workingDirectory: job.workingDirectory
        )

        let servedModelBox = CLIStreamSessionIDBox()
        callbacks.onMetadata(settings.model, settings.provider)

        let rawOutput = try await aiService.streamChat(
            request,
            onCLISessionId: nil,
            onServedModel: { served in
                servedModelBox.set(served)
                callbacks.onMetadata(served, settings.provider)
            },
            onStatus: { status in
                callbacks.onStatus(status)
            },
            onToolStepStarted: { step in
                callbacks.onStepStarted(step)
            },
            onToolStepCompleted: { step in
                callbacks.onStepCompleted(step)
            },
            onChunk: { chunk in
                callbacks.onChunk(chunk)
            }
        )

        let parsed = AIThinkAndChoicesParser.parse(raw: rawOutput)
        let cleanText = AISubagentDispatchParser.strippingSubagentBlocks(parsed.cleanText)
        let summary = AISubagentManager.summarizeOutput(cleanText)
        return AISubagentExecutionOutcome(
            fullOutput: cleanText,
            summary: summary,
            resolvedModel: servedModelBox.current ?? settings.model,
            providerKind: settings.provider
        )
    }

    private func handleSubagentJobFinished(_ job: AISubagentJob) {
        guard job.status == .completed || job.status == .failed else { return }

        let targetSessionId = job.originSessionId ?? activeSessionId
        if isStreaming && targetSessionId == activeSessionId {
            deferredSubagentJobs.append(job)
            return
        }
        deliverFinishedSubagentJob(job)
    }

    private func flushDeferredSubagentJobs() {
        guard !deferredSubagentJobs.isEmpty else { return }
        let pending = deferredSubagentJobs
        deferredSubagentJobs.removeAll()
        for job in pending {
            deliverFinishedSubagentJob(job)
        }
    }

    private func deliverFinishedSubagentJob(_ job: AISubagentJob) {
        let targetSessionId = job.originSessionId ?? activeSessionId
        if sessions.isEmpty {
            createNewSession()
        }
        let resolvedSessionIdx: Int? = sessions.firstIndex(where: { $0.id == targetSessionId })
            ?? sessions.firstIndex(where: { $0.id == activeSessionId })
        guard let sIdx = resolvedSessionIdx else { return }
        let actualSessionId = sessions[sIdx].id

        let payload = job.toResultPayload()
        let finishedAt = job.completedAt ?? Date()
        let content = payload.summary.isEmpty ? (job.errorMessage ?? "") : payload.summary
        let resultMsg = AIChatMessage(
            role: .assistant,
            content: content,
            timestamp: finishedAt,
            roleTitle: job.title,
            roleId: "subagent",
            resolvedModel: job.resolvedModel,
            providerKind: job.providerKind,
            isError: job.status == .failed,
            toolSteps: job.toolSteps,
            subagentResult: payload
        )
        sessions[sIdx].messages.append(resultMsg)
        sessions[sIdx].updatedAt = finishedAt
        sessions[sIdx].messageCount = sessions[sIdx].effectiveMessageCount
        persistSession(sessions[sIdx])

        if job.status == .completed && isLongTermMemoryEnabled && !sessions[sIdx].isIncognito {
            recordCrystallizationForTurn(
                userMessage: job.prompt,
                sessionId: actualSessionId,
                turnId: resultMsg.id.uuidString,
                now: finishedAt
            )
            let askRole = rolePresets.first(where: { $0.id == AIQuickActionType.ask.id })
                ?? AIRolePreset.from(action: .ask)
            if let receipt = memoryConsolidator.consolidateDeterministicTurn(
                userMessage: job.prompt,
                role: askRole,
                action: .ask,
                isLongTermMemoryEnabled: isLongTermMemoryEnabled,
                hasUntrustedSelectionPassage: false,
                sourceSessionId: actualSessionId,
                activeAppBundleId: isScreenContextAttached ? liveScreenContext?.bundleIdentifier : nil
            ) {
                if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == resultMsg.id }) {
                    sessions[sIdx].messages[mIdx].memoryReceipt = receipt
                    persistSession(sessions[sIdx])
                }
                refreshMemorySnapshot()
            }
        }

        if actualSessionId != activeSessionId {
            completedSubagentNotice = CompletedSubagentNotice(
                id: job.id,
                title: job.title,
                sessionId: actualSessionId,
                isFailed: job.status == .failed
            )
            boundStore?.triggerAlert(id: "ai")
        } else if let store = boundStore, store.activeDrawerPodId != "ai" {
            store.triggerAlert(id: "ai")
        }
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
        self.currentInputText = ""
        self.stagedDropText = nil
        sendPrompt(
            req.prompt,
            quickAction: nil,
            role: req.role,
            originalSelection: req.originalSelection,
            includeHistory: req.includeHistory,
            bypassFileCheck: true,
            skipFileEnrichment: false,
            now: req.now ?? Date()
        )
    }

    public func denyPendingPermission() {
        guard let req = pendingPermissionRequest else { return }
        self.pendingPermissionRequest = nil
        self.currentInputText = ""
        self.stagedDropText = nil
        sendPrompt(
            req.prompt,
            quickAction: nil,
            role: req.role,
            originalSelection: req.originalSelection,
            includeHistory: req.includeHistory,
            bypassFileCheck: true,
            skipFileEnrichment: true,
            now: req.now ?? Date()
        )
    }

    // MARK: - Lifecycle Mount & Unmount
    public func mount(store: PurahWorkspaceStore) {
        self.boundStore = store
        self.isDecomposed = store._isAIDecomposed
        self.maxRailRoles = store.aiMaxRailRoles
        self.rolePresets = store._aiRolePresets
        self.enabledActions = store._aiRolePresets.filter(\.isEnabled).compactMap { AIQuickActionType(rawValue: $0.id) }
        store._aiPlaybooks = self.playbooks
        self.localSkills = LocalSkillDiscoveryService.shared.scanSkills(config: self.skillConfig)
        refreshCapturedSelection()
        refreshAvailability()
        bindPermissionBridge()
        evaluateRituals(store: store, triggerRailGlowIfClosed: false)

        if selectedProvider == .httpOpenAI {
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
        bridge.executionPermissionMode = executionPermissionMode
        bridge.onRequest = { [weak self] request in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Guard against cancellation/expiry racing ahead of this MainActor hop.
                guard AIPermissionBridge.shared.isPending(request.id) else { return }
                self.enqueueToolPermissionRequest(request)
                // Bring the drawer forward and alert the rail so a waiting gate is unmistakable.
                self.boundStore?.triggerAlert(id: "ai")
                self.boundStore?.activateDrawer(podId: "ai")
            }
        }
        bridge.onRequestExpired = { [weak self] requestId in
            Task { @MainActor [weak self] in
                self?.expireToolPermissionRequest(id: requestId)
            }
        }
        bridge.start()
    }

    public func expireToolPermissionRequest(id requestId: String) {
        pendingToolPermissionQueue.removeAll { $0.id == requestId }
        if pendingToolPermission?.id == requestId {
            pendingToolPermission = pendingToolPermissionQueue.first
        }
    }

    public func enqueueToolPermissionRequest(_ request: PendingToolPermissionRequest) {
        if !pendingToolPermissionQueue.contains(where: { $0.id == request.id }) {
            pendingToolPermissionQueue.append(request)
        }
        pendingToolPermission = pendingToolPermissionQueue.first
    }

    // MARK: - Tool Permission Decisions

    public func resolveToolPermission(_ decision: AIPermissionBridge.Decision) {
        let resolvedRequest: PendingToolPermissionRequest?
        if let active = pendingToolPermission {
            pendingToolPermissionQueue.removeAll { $0.id == active.id }
            resolvedRequest = active
        } else if !pendingToolPermissionQueue.isEmpty {
            resolvedRequest = pendingToolPermissionQueue.removeFirst()
        } else {
            resolvedRequest = nil
        }
        pendingToolPermission = pendingToolPermissionQueue.first
        guard let request = resolvedRequest else { return }
        AIPermissionBridge.shared.resolve(request.id, decision: decision)
    }

    public func unmount(store: PurahWorkspaceStore) {
        triageOCRTask?.cancel()
        triageOCRTask = nil
        if voiceInputService.isRecording {
            Task { @MainActor [voiceInputService] in
                _ = await voiceInputService.cancel()
            }
        }
        subagentManager.cancelAll()
        for (_, task) in steppedRunTasks { task.cancel() }
        steppedRunTasks.removeAll()
        steppedRunningRoleIds.removeAll()
        queuedUserPrompts.removeAll()
        deferredSubagentJobs.removeAll()
        stopStreaming()
        AIPermissionBridge.shared.clearSessionApprovals()
        AIPermissionBridge.shared.onRequest = nil
        AIPermissionBridge.shared.onRequestExpired = nil
        AIPermissionBridge.shared.stop()
        pendingToolPermissionQueue.removeAll()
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
        storage.set(executionPermissionMode.rawValue, forKey: "executionPermissionMode")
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
        AIModelRouterStore.save(slotRoutes, to: storage)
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
        storage.set(includeBreadcrumbTrailInPrompt, forKey: "includeBreadcrumbTrailInPrompt")
        storage.set(isBreadcrumbCaptureEnabled, forKey: "isBreadcrumbCaptureEnabled")
        storage.set(isLongTermMemoryEnabled, forKey: "isLongTermMemoryEnabled")
        storage.set(isCalmRitualsEnabled, forKey: "isCalmRitualsEnabled")
        storage.setCodable(Array(dismissedRitualIdOrder.suffix(60)), forKey: "dismissedRitualIds")
        storage.setCodable(rolePresets, forKey: "rolePresets")
        storage.setCodable(enabledActions, forKey: "enabledActions")
        storage.setCodable(playbooks, forKey: "personalPlaybooksJSON")
        storage.setCodable(Array(deletedBuiltInPlaybookIds).sorted(), forKey: "deletedBuiltInPlaybookIds")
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
        guard isLongTermMemoryEnabled, !session.isIncognito else { return }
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
        scheduleAsyncEpisodicDigestDistillation(
            session: session,
            messages: resolvedMessages,
            digestId: digest.id
        )
    }

    private func scheduleAsyncEpisodicDigestDistillation(
        session: AIChatSession,
        messages: [AIChatMessage],
        digestId: String
    ) {
        guard isLongTermMemoryEnabled, !session.isIncognito else { return }
        guard !PurahPluginFileStorage.isRunningTests || aiService.hasHTTPDataTransport else { return }
        guard let routed = resolvedSettingsSnapshot(for: .backgroundMemory),
              routed.provider != .localCLI else {
            return
        }
        let service = aiService
        let storeRef = memoryStore
        lastEpisodicDistillationTask = Task { @MainActor [weak self] in
            guard let distilled = await MemoryConsolidator.distillEpisodicDigest(
                session: session,
                messages: messages,
                digestId: digestId,
                settings: routed,
                assistant: service
            ) else {
                return
            }
            storeRef.saveEpisodicDigest(distilled)
            self?.refreshMemorySnapshot()
        }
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
        AIPermissionBridge.shared.clearSessionApprovals()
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
        if sessions[targetIdx].isIncognito {
            resonanceProbeTask?.cancel()
            resonanceProbeTask = nil
            activeResonanceMatches = []
            attachedResonanceMatches = []
            isResonancePreviewExpanded = false
        }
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

    public var timelineTurnCount: Int {
        var total = 0
        for session in sessions {
            let msgs = !session.messages.isEmpty
                ? session.messages
                : (transcriptStore.loadMessages(sessionId: session.id) ?? [])
            total += msgs.filter { !$0.isChapterBoundary && $0.role != .system }.count
        }
        return total
    }

    public var starredTimelineTurnCount: Int {
        var total = 0
        for session in sessions {
            let msgs = !session.messages.isEmpty
                ? session.messages
                : (transcriptStore.loadMessages(sessionId: session.id) ?? [])
            total += msgs.filter { !$0.isChapterBoundary && $0.role != .system && $0.isStarred }.count
        }
        return total
    }

    public func clearUnstarredTimelineTurns(now: Date = Date()) {
        stopStreaming()
        var didDistill = false
        var survivingSessions: [AIChatSession] = []

        for session in sessions {
            let fullMessages = !session.messages.isEmpty
                ? session.messages
                : (transcriptStore.loadMessages(sessionId: session.id) ?? [])
            let unstarredSubstantive = fullMessages.filter {
                !$0.isChapterBoundary && $0.role != .system && !$0.isStarred
            }

            if isLongTermMemoryEnabled, !session.isIncognito, !unstarredSubstantive.isEmpty {
                let digestId = "\(session.id)_cleanup_\(UUID().uuidString.prefix(8).lowercased())"
                if let digest = PersonalMemoryStore.makeEpisodicDigest(
                    from: session,
                    messages: unstarredSubstantive,
                    digestId: digestId,
                    updatedAt: now
                ) {
                    memoryStore.saveEpisodicDigest(digest)
                    didDistill = true
                }
            }

            let keptMessages = fullMessages.filter {
                !$0.isChapterBoundary && $0.role != .system && $0.isStarred
            }
            let keptAssetPaths = Set(keptMessages.flatMap { $0.attachments.compactMap(\.filePath) })
            let removedAttachments = unstarredSubstantive
                .flatMap(\.attachments)
                .filter { att in
                    guard let p = att.filePath else { return false }
                    return !keptAssetPaths.contains(p)
                }
            discardStagedAttachmentFiles(removedAttachments)

            let isActive = session.id == activeSessionId
            if isActive || session.isFavorite || !keptMessages.isEmpty {
                var updated = session
                updated.messages = keptMessages
                updated.messageCount = keptMessages.count
                updated.cliSessionId = nil
                updated.cliSessionExecutableId = nil
                updated.rollingSummary = nil
                updated.lastConsolidatedMessageCount = 0
                updated.updatedAt = now
                updated.cachedAnsweredModels = updated.answeredModels
                updated.cachedAssetPaths = updated.assetPaths

                if keptMessages.isEmpty {
                    transcriptStore.deleteTranscript(sessionId: updated.id)
                } else {
                    transcriptStore.saveMessages(keptMessages, sessionId: updated.id)
                }

                if isActive {
                    repository.update(updated)
                    survivingSessions.append(updated)
                } else {
                    let dehydrated = updated.dehydratedMetadataCopy()
                    repository.update(dehydrated)
                    survivingSessions.append(dehydrated)
                }
            } else {
                transcriptStore.deleteTranscript(sessionId: session.id)
                repository.remove(id: session.id)
            }
        }

        repository.saveToDisk()
        self.sessions = survivingSessions
        if sessions.isEmpty {
            createNewSession()
        } else if !sessions.contains(where: { $0.id == activeSessionId }), let first = sessions.first {
            activeSessionId = first.id
        }
        viewingStepIndex = nil
        scrollToMessageId = nil
        if didDistill {
            refreshMemorySnapshot()
        }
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
        self.archivedPersonalMemories = memoryStore.archivedItems()
        self.episodicDigests = memoryStore.episodicDigests()
        self.memoryCrystals = crystalService.allCrystals(includeDormant: true)
        self.activeFocusSeeds = crystalService.activeSeeds()
        self.crystalContourCount = crystalService.contourCount()
    }

    public var shouldUseCLIBatchMemoryConsolidation: Bool {
        guard isLongTermMemoryEnabled else { return false }
        guard routeSelection(for: .backgroundMemory) != .disabled else { return false }
        guard resolvedSettingsSnapshot(for: .backgroundMemory) == nil else { return false }
        return currentSettingsSnapshot.provider == .localCLI
    }

    public var isRunningCLIBatchConsolidation: Bool {
        activeCLIBatchConsolidationTask != nil
    }

    public func cancelPendingCLIBatchConsolidation(preserveInFlightTurns: Bool = true) {
        cliIdleConsolidationTimerTask?.cancel()
        cliIdleConsolidationTimerTask = nil

        if let activeTask = activeCLIBatchConsolidationTask {
            activeTask.cancel()
            activeCLIBatchConsolidationTask = nil
            if preserveInFlightTurns, !inFlightCLIBatchTurns.isEmpty {
                pendingCLIBatchTurns.insert(contentsOf: inFlightCLIBatchTurns, at: 0)
                inFlightCLIBatchTurns.removeAll()
            }
        }
    }

    private func drainUnconsolidatedChapterTurns(from chapterMessages: [AIChatMessage]) -> [(user: String, assistant: String)] {
        if !pendingCLIBatchTurns.isEmpty {
            let drained = pendingCLIBatchTurns
            pendingCLIBatchTurns.removeAll()
            return drained
        }

        var pairs: [(user: String, assistant: String)] = []
        var currentUser: String?
        for msg in chapterMessages where !msg.isChapterBoundary && !msg.isError {
            switch msg.role {
            case .user:
                currentUser = msg.content
            case .assistant:
                if let u = currentUser, msg.memoryReceipt == nil {
                    let trimmedU = u.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedA = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedU.isEmpty, !trimmedA.isEmpty {
                        pairs.append((user: trimmedU, assistant: trimmedA))
                    }
                }
                currentUser = nil
            case .system:
                break
            }
        }
        return pairs
    }

    private func scheduleCLIIdleBatchConsolidation(
        sessionId: String,
        activeAppBundleId: String?
    ) {
        cliIdleConsolidationTimerTask?.cancel()
        cliIdleConsolidationTimerTask = nil
        guard shouldUseCLIBatchMemoryConsolidation,
              pendingCLIBatchTurns.count >= Self.cliBatchMinTurnThreshold else {
            return
        }

        let delay = max(0.01, cliBatchIdleDelay)
        cliIdleConsolidationTimerTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(Int((delay * 1000.0).rounded())))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.isStreaming,
                  self.shouldUseCLIBatchMemoryConsolidation,
                  self.pendingCLIBatchTurns.count >= Self.cliBatchMinTurnThreshold else {
                return
            }
            self.cliIdleConsolidationTimerTask = nil
            let turnsToConsolidate = self.pendingCLIBatchTurns
            self.pendingCLIBatchTurns.removeAll()
            self.triggerCLIBatchConsolidation(
                turns: turnsToConsolidate,
                sessionId: sessionId,
                activeAppBundleId: activeAppBundleId,
                now: Date()
            )
        }
    }

    public func triggerCLIBatchConsolidation(
        turns: [(user: String, assistant: String)],
        sessionId: String?,
        activeAppBundleId: String?,
        now: Date = Date()
    ) {
        guard !turns.isEmpty, shouldUseCLIBatchMemoryConsolidation else { return }
        if let sid = sessionId, sessions.first(where: { $0.id == sid })?.isIncognito == true {
            return
        }
        cliIdleConsolidationTimerTask?.cancel()
        cliIdleConsolidationTimerTask = nil
        activeCLIBatchConsolidationTask?.cancel()

        let cliSnapshot = currentSettingsSnapshot
        let consolidator = memoryConsolidator
        let allowSubprocess = allowCLIBatchSubprocessInTests
        inFlightCLIBatchTurns = turns

        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let receipt = await consolidator.consolidateBatch(
                turns: turns,
                cliSnapshot: cliSnapshot,
                isLongTermMemoryEnabled: self.isLongTermMemoryEnabled,
                namespace: PersonalMemoryNamespace.global,
                sourceSessionId: sessionId,
                activeAppBundleId: activeAppBundleId,
                allowSubprocessInTests: allowSubprocess,
                now: now
            )
            guard !Task.isCancelled else { return }
            self.inFlightCLIBatchTurns.removeAll()
            self.activeCLIBatchConsolidationTask = nil
            if receipt != nil {
                self.refreshMemorySnapshot()
            }
        }
        activeCLIBatchConsolidationTask = task
    }

    public func waitForPendingMemoryConsolidation() async {
        await lastMemoryConsolidationTask?.value
        await activeCLIBatchConsolidationTask?.value
        await lastEpisodicDistillationTask?.value
    }

    public func undoMemoryReceipt(for messageId: UUID) {
        if let wfIdx = workflowMessages.firstIndex(where: { $0.id == messageId }),
           var receipt = workflowMessages[wfIdx].memoryReceipt,
           !receipt.isReverted {
            memoryStore.revert(receipt)
            receipt.isReverted = true
            workflowMessages[wfIdx].memoryReceipt = receipt
            refreshMemorySnapshot()
            return
        }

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
        namespace: String = PersonalMemoryNamespace.global,
        memoryType: PersonalMemoryType? = nil,
        isPinned: Bool = false,
        durability: PersonalMemoryDurability = .permanent,
        expiresInDays: Int? = nil,
        now: Date = Date()
    ) -> PersonalMemoryItem? {
        let resolvedExpiresAt: Date? = {
            guard durability == .temporary else { return nil }
            let days = max(1, expiresInDays ?? 30)
            return now.addingTimeInterval(Double(days) * 86_400.0)
        }()
        let added = memoryStore.addManual(
            category: category,
            content: content,
            namespace: namespace,
            memoryType: memoryType,
            isPinned: isPinned,
            durability: durability,
            expiresAt: resolvedExpiresAt,
            now: now
        )
        refreshMemorySnapshot()
        return added
    }

    public func updatePersonalMemory(
        id: String,
        content: String,
        category: PersonalMemoryCategory? = nil,
        durability: PersonalMemoryDurability? = nil,
        expiresInDays: Int? = nil,
        now: Date = Date()
    ) {
        let resolvedExpiresAt: Date? = {
            if let durability {
                guard durability == .temporary else { return nil }
                let days = max(1, expiresInDays ?? 30)
                return now.addingTimeInterval(Double(days) * 86_400.0)
            }
            if let days = expiresInDays {
                return now.addingTimeInterval(Double(max(1, days)) * 86_400.0)
            }
            return nil
        }()
        _ = memoryStore.updateContent(
            id: id,
            content: content,
            category: category,
            durability: durability,
            expiresAt: resolvedExpiresAt,
            now: now
        )
        refreshMemorySnapshot()
    }

    public func togglePinPersonalMemory(id: String) {
        _ = memoryStore.togglePin(id: id)
        refreshMemorySnapshot()
    }

    public func deletePersonalMemory(id: String) {
        _ = memoryStore.archiveMemory(id: id, reason: "user_delete")
        refreshMemorySnapshot()
    }

    public func restoreArchivedMemory(archiveId: String) {
        if memoryStore.restoreArchivedMemory(archiveId: archiveId) != nil {
            refreshMemorySnapshot()
            emitToast("ai.memory.archive.restoredToast".localized, icon: "arrow.uturn.backward.circle", store: nil)
        }
    }

    @discardableResult
    public func purgeExpiredArchivedMemories(retentionDays: Int = 30) -> Int {
        let purged = memoryStore.purgeExpiredArchives(retentionDays: retentionDays)
        if purged > 0 {
            refreshMemorySnapshot()
        }
        return purged
    }

    @discardableResult
    public func purgeArchivedMemory(archiveId: String) -> Bool {
        let deleted = memoryStore.purgeArchivedMemory(archiveId: archiveId)
        if deleted {
            refreshMemorySnapshot()
        }
        return deleted
    }

    @discardableResult
    public func purgeAllArchivedMemories() -> Int {
        let purged = memoryStore.purgeAllArchivedMemories()
        if purged > 0 {
            refreshMemorySnapshot()
        }
        return purged
    }

    // MARK: - Sleep-Time Memory Consolidation Actions

    private var resolvedBackgroundMemorySettings: AISettingsSnapshot? {
        let allowLLM = !PurahPluginFileStorage.isRunningTests || aiService.hasHTTPDataTransport
        guard allowLLM else { return nil }
        return resolvedSettingsSnapshot(for: .backgroundMemory)
    }

    public func previewMemorySleep(now: Date = Date()) async {
        guard !isSleepPreviewRunning else { return }
        isSleepPreviewRunning = true
        defer { isSleepPreviewRunning = false }

        let storeRef = memoryStore
        let settings = resolvedBackgroundMemorySettings
        let assistant: AIAssistantService? = (settings != nil) ? aiService : nil

        let report = await Task.detached(priority: .utility) {
            await MemorySleepService.preview(
                store: storeRef,
                settings: settings,
                assistant: assistant,
                now: now
            )
        }.value

        self.pendingSleepPreviewReport = report
    }

    @discardableResult
    public func applyMemorySleep(now: Date = Date()) async -> MemorySleepReport {
        isSleepPreviewRunning = true
        defer { isSleepPreviewRunning = false }

        let storeRef = memoryStore
        let settings = resolvedBackgroundMemorySettings
        let assistant: AIAssistantService? = (settings != nil) ? aiService : nil

        let report = await Task.detached(priority: .utility) {
            await MemorySleepService.run(
                store: storeRef,
                settings: settings,
                assistant: assistant,
                now: now
            )
        }.value

        self.pendingSleepPreviewReport = nil
        self.refreshMemorySnapshot()

        let archivedTotal = report.exactDuplicatesArchived
            + report.expiredTemporaryArchived
            + report.similarityMerged
            + report.llmArchivedCount
        let summary: String
        if archivedTotal == 0 && report.llmSynthesizedCount == 0 {
            summary = "ai.memory.sleep.cleanSummary".localized
        } else {
            summary = String(
                format: "ai.memory.sleep.appliedSummary".localized,
                archivedTotal,
                report.llmSynthesizedCount
            )
        }
        self.lastSleepRunSummary = summary
        emitToast(summary, icon: "moon.stars.fill", store: nil)
        return report
    }

    public func dismissSleepPreview() {
        pendingSleepPreviewReport = nil
    }

    // MARK: - Focus Seed & Candidate Nucleus Actions (User-Only Promotion Gate)

    public func recordCrystallizationForTurn(
        userMessage: String,
        sessionId: String,
        turnId: String,
        now: Date = Date()
    ) {
        guard isLongTermMemoryEnabled else { return }
        if sessions.first(where: { $0.id == sessionId })?.isIncognito == true {
            return
        }
        if sessionId == activeSessionId && isCurrentSessionIncognito {
            return
        }
        let prose = MemoryCrystalService.stripToUserProse(userMessage)
        guard !prose.isEmpty else { return }

        let occurrence = CrystalOccurrence(
            sessionId: sessionId,
            turnId: turnId,
            day: CrystalOccurrence.dayString(from: now)
        )
        let terms = MemoryCrystalService.extractDeterministicAppellations(from: prose)
        if !terms.isEmpty {
            _ = crystalService.recordTurnTerms(terms, occurrence: occurrence, now: now)
        }
        _ = crystalService.scanActiveSeeds(userText: prose, occurrence: occurrence, now: now)
        _ = crystalService.sweepIdleNuclei(now: now)
        refreshMemorySnapshot()
    }

    @discardableResult
    public func plantFocusSeed(
        name: String,
        summary: String = "",
        now: Date = Date()
    ) -> Bool {
        do {
            _ = try crystalService.plantSeed(name: name, summary: summary, now: now)
            refreshMemorySnapshot()
            return true
        } catch MemoryCrystalError.slotsFull {
            emitToast("ai.memory.crystals.slotsFullToast".localized, icon: "tray.full", store: nil)
            return false
        } catch MemoryCrystalError.invalidTerm {
            emitToast("ai.memory.crystals.invalidNameToast".localized, icon: "exclamationmark.circle", store: nil)
            return false
        } catch {
            return false
        }
    }

    public func toggleFocusSeedSlot(id: String, now: Date = Date()) {
        guard let crystal = crystalService.crystal(id: id) else { return }
        if crystal.slot != nil {
            _ = try? crystalService.setSeedSlot(id: id, slot: nil, now: now)
            refreshMemorySnapshot()
        } else {
            let occupied = Set(crystalService.activeSeeds().compactMap(\.slot))
            let maxSlots = crystalService.thresholds.maxSeedSlots
            guard let freeSlot = (1...maxSlots).first(where: { !occupied.contains($0) }) else {
                emitToast("ai.memory.crystals.slotsFullToast".localized, icon: "tray.full", store: nil)
                return
            }
            _ = try? crystalService.setSeedSlot(id: id, slot: freeSlot, now: now)
            refreshMemorySnapshot()
        }
    }

    @discardableResult
    public func promoteCrystalToFormal(
        id: String,
        summary: String? = nil,
        now: Date = Date()
    ) -> PersonalMemoryItem? {
        do {
            let result = try crystalService.promoteToFormal(
                id: id,
                editedSummary: summary,
                into: memoryStore,
                now: now
            )
            refreshMemorySnapshot()
            emitToast("ai.memory.crystals.promotedToast".localized, icon: "sparkles", store: nil)
            return result.memory
        } catch {
            return nil
        }
    }

    public func dismissCrystalCandidate(id: String) {
        crystalService.dismissCandidate(id: id)
        refreshMemorySnapshot()
    }

    public func deleteCrystal(id: String) {
        crystalService.deleteCrystal(id: id)
        refreshMemorySnapshot()
    }

    public func relatedCrystals(for id: String) -> [CrystalRelation] {
        crystalService.relatedCrystals(for: id)
    }

    public func deleteEpisodicDigest(id: String) {
        memoryStore.deleteEpisodicDigest(id: id)
        refreshMemorySnapshot()
    }

    public func clearAllPersonalMemories() {
        memoryStore.clearAll()
        refreshMemorySnapshot()
    }

    public func exportMemoriesMarkdown() -> String {
        memoryStore.exportMarkdown()
    }

    // MARK: - Personal Resonance ("Connecting the Dots")
    public func scheduleResonanceProbe(for query: String) {
        resonanceProbeTask?.cancel()
        resonanceProbeTask = nil

        guard !isCurrentSessionIncognito else {
            if !activeResonanceMatches.isEmpty {
                activeResonanceMatches = []
            }
            if !attachedResonanceMatches.isEmpty {
                attachedResonanceMatches = []
            }
            if isResonancePreviewExpanded {
                isResonancePreviewExpanded = false
            }
            return
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else {
            if !activeResonanceMatches.isEmpty {
                activeResonanceMatches = []
            }
            if attachedResonanceMatches.isEmpty && isResonancePreviewExpanded {
                isResonancePreviewExpanded = false
            }
            return
        }
        if let dismissed = dismissedResonanceQuery, trimmed == dismissed {
            if !activeResonanceMatches.isEmpty {
                activeResonanceMatches = []
            }
            return
        }

        resonanceProbeTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(420))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isCurrentSessionIncognito else { return }
            guard self.currentInputText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else {
                return
            }

            let candidates = self.gatherResonanceCandidates()
            let now = Date()
            let detachedProbe = Task.detached(priority: .utility) {
                PersonalResonanceEngine.findMatches(
                    query: trimmed,
                    candidates: candidates,
                    limit: 3,
                    minimumScore: 0.34,
                    now: now
                )
            }
            let matches = await withTaskCancellationHandler {
                await detachedProbe.value
            } onCancel: {
                detachedProbe.cancel()
            }

            guard !Task.isCancelled, !self.isCurrentSessionIncognito else { return }
            guard self.currentInputText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else {
                return
            }
            if self.activeResonanceMatches != matches {
                self.activeResonanceMatches = matches
            }
        }
    }

    public func refreshResonanceMatches(
        for query: String,
        extraCandidates: [PersonalResonanceCandidate] = [],
        now: Date = Date()
    ) {
        guard !isCurrentSessionIncognito else {
            if !activeResonanceMatches.isEmpty {
                activeResonanceMatches = []
            }
            if !attachedResonanceMatches.isEmpty {
                attachedResonanceMatches = []
            }
            if isResonancePreviewExpanded {
                isResonancePreviewExpanded = false
            }
            return
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else {
            if !activeResonanceMatches.isEmpty {
                activeResonanceMatches = []
            }
            if attachedResonanceMatches.isEmpty && isResonancePreviewExpanded {
                isResonancePreviewExpanded = false
            }
            return
        }
        if let dismissed = dismissedResonanceQuery, trimmed == dismissed {
            if !activeResonanceMatches.isEmpty {
                activeResonanceMatches = []
            }
            return
        }

        var candidates = gatherResonanceCandidates()
        if !extraCandidates.isEmpty {
            candidates.append(contentsOf: extraCandidates)
        }
        let matches = PersonalResonanceEngine.findMatches(
            query: trimmed,
            candidates: candidates,
            limit: 3,
            minimumScore: 0.34,
            now: now
        )
        if activeResonanceMatches != matches {
            activeResonanceMatches = matches
        }
    }

    public func toggleAttachResonance(_ match: PersonalResonanceMatch) {
        if attachedResonanceMatches.contains(where: { $0.id == match.id }) {
            attachedResonanceMatches.removeAll { $0.id == match.id }
        } else {
            attachedResonanceMatches.append(match)
        }
    }

    public func attachAllActiveResonance() {
        for match in activeResonanceMatches {
            if !attachedResonanceMatches.contains(where: { $0.id == match.id }) {
                attachedResonanceMatches.append(match)
            }
        }
    }

    public func detachAllResonance() {
        attachedResonanceMatches.removeAll()
    }

    public func dismissActiveResonance() {
        dismissedResonanceQuery = currentInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        resonanceProbeTask?.cancel()
        resonanceProbeTask = nil
        activeResonanceMatches = []
        attachedResonanceMatches = []
        isResonancePreviewExpanded = false
    }

    public func gatherResonanceCandidates() -> [PersonalResonanceCandidate] {
        var candidates: [PersonalResonanceCandidate] = []
        candidates.reserveCapacity(96)

        if isLongTermMemoryEnabled && !isCurrentSessionIncognito {
            let activeMemories = personalMemories
                .filter { $0.status == .active }
                .sorted { lhs, rhs in
                    if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
                    return lhs.updatedAt > rhs.updatedAt
                }
                .prefix(60)
            for item in activeMemories {
                candidates.append(
                    PersonalResonanceCandidate(
                        id: "mem:\(item.id)",
                        source: .memory,
                        title: item.category.displayName,
                        snippet: item.content,
                        timestamp: item.updatedAt,
                        isPinned: item.isPinned,
                        subtitle: item.namespace == PersonalMemoryNamespace.global ? nil : item.namespace
                    )
                )
            }

            let recentDigests = episodicDigests
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(30)
            for digest in recentDigests {
                candidates.append(
                    PersonalResonanceCandidate(
                        id: "ep:\(digest.id)",
                        source: .episodicDigest,
                        title: digest.title,
                        snippet: digest.summary,
                        timestamp: digest.updatedAt,
                        isPinned: false,
                        subtitle: "\(digest.turnCount)"
                    )
                )
            }
        }

        if let notesPlugin = resolveBuiltInPlugin("notes", as: QuickNotesPlugin.self) {
            let recentNotes = notesPlugin.state.documents
                .sorted { lhs, rhs in
                    if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite && !rhs.isFavorite }
                    return lhs.timestamp > rhs.timestamp
                }
                .prefix(40)
            for doc in recentNotes {
                let trimmedContent = doc.content.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedTitle = doc.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedContent.isEmpty || !trimmedTitle.isEmpty else { continue }
                let snippet = trimmedContent.isEmpty
                    ? trimmedTitle
                    : String(trimmedContent.prefix(320))
                candidates.append(
                    PersonalResonanceCandidate(
                        id: "note:\(doc.id)",
                        source: .note,
                        title: trimmedTitle.isEmpty ? "Untitled Note" : trimmedTitle,
                        snippet: snippet,
                        timestamp: doc.timestamp,
                        isPinned: doc.isFavorite,
                        subtitle: doc.tag.isEmpty ? nil : doc.tag
                    )
                )
            }
        }

        if let clipboardPlugin = resolveBuiltInPlugin("clipboard", as: ClipboardPlugin.self) {
            let textItems = clipboardPlugin.state.items.filter { item in
                if case .text(let s) = item.type {
                    return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                return false
            }
            let favorites = textItems.filter(\.isFavorite)
            let recentNonFav = textItems.filter { !$0.isFavorite }
            var seenClipIds = Set<String>()
            var addedClipboardCount = 0
            for item in favorites + recentNonFav where seenClipIds.insert(item.id).inserted {
                if addedClipboardCount >= 25 { break }
                guard case .text(let rawText) = item.type else { continue }
                let bounded = String(rawText.purahSafeUTF8Prefix(maxBytes: 1024))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bounded.isEmpty else { continue }
                let titleLine = bounded
                    .components(separatedBy: .newlines)
                    .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? bounded
                candidates.append(
                    PersonalResonanceCandidate(
                        id: "clip:\(item.id)",
                        source: .clipboard,
                        title: String(titleLine.prefix(64)),
                        snippet: String(bounded.prefix(320)),
                        timestamp: item.timestamp,
                        isPinned: item.isFavorite,
                        subtitle: nil
                    )
                )
                addedClipboardCount += 1
            }
        }

        if let shelfPlugin = resolveBuiltInPlugin("shelf", as: DropShelfPlugin.self) {
            let recentFiles = shelfPlugin.state.files
                .sorted { lhs, rhs in
                    if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite && !rhs.isFavorite }
                    return lhs.timestamp > rhs.timestamp
                }
                .prefix(25)
            for file in recentFiles {
                let originPath = file.originPath ?? file.filePath
                let folderName = originPath.map {
                    URL(fileURLWithPath: $0).deletingLastPathComponent().lastPathComponent
                }
                let cleanFolder = folderName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let snippet: String
                if let cleanFolder, !cleanFolder.isEmpty {
                    snippet = "\(file.name) (\(cleanFolder))"
                } else {
                    snippet = file.name
                }
                candidates.append(
                    PersonalResonanceCandidate(
                        id: "shelf:\(file.id)",
                        source: .shelf,
                        title: file.name,
                        snippet: snippet,
                        timestamp: file.timestamp,
                        isPinned: file.isFavorite,
                        subtitle: cleanFolder?.isEmpty == false ? cleanFolder : nil
                    )
                )
            }
        }

        if let provider = resonanceExternalCandidateProvider {
            candidates.append(contentsOf: provider())
        }

        return candidates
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

    private func resolveBuiltInPlugin<T: PurahPluginAICapabilityProvider>(
        _ podId: String,
        as type: T.Type
    ) -> T? {
        if let direct = pluginAIBridge.provider(for: podId) as? T {
            return direct
        }
        if pluginAIBridge === PurahPluginAIBridge.shared {
            return PluginRegistry.shared.plugin(for: podId) as? T
        }
        return nil
    }

    /// On-demand deep keyword search across all items in opted-in Purah workspace pods
    /// (Notes, Clipboard, Calendar, Todo, Shelf, Scripts, Terminal) and long-term
    /// Personal Memory, strictly gated by `contextPreferences` and `isLongTermMemoryEnabled`.
    public func searchWorkspace(
        query: String,
        source: String? = nil,
        limit: Int = 8,
        store: PurahWorkspaceStore? = nil
    ) -> String {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return "Missing required search query."
        }
        let clampedLimit = min(15, max(1, limit))
        let rawSource = source?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedSource: String = {
            guard let rawSource, !rawSource.isEmpty else { return "all" }
            if rawSource == "reminders" { return "todo" }
            return rawSource
        }()

        let validSources = Set(["all", "notes", "clipboard", "calendar", "todo", "shelf", "scripts", "terminal", "memory"])
        guard validSources.contains(normalizedSource) else {
            return "Unsupported workspace search source '\(normalizedSource)'."
        }

        let memorySearchAllowed = isLongTermMemoryEnabled && !isCurrentSessionIncognito
        if normalizedSource == "memory" {
            guard memorySearchAllowed else {
                return "Personal memory is not enabled."
            }
        } else if normalizedSource != "all" {
            guard contextPreferences.isPluginEnabled(normalizedSource) else {
                return "Workspace pod '\(normalizedSource)' is not enabled for AI context access."
            }
        } else {
            let hasAnyPod = ["notes", "clipboard", "calendar", "todo", "shelf", "scripts", "terminal"]
                .contains { contextPreferences.isPluginEnabled($0) }
            if !hasAnyPod && !memorySearchAllowed {
                return "No workspace pods or personal memory sources are enabled for search."
            }
        }

        let resolvedStore = store ?? boundStore
        let candidateSources: [String] = normalizedSource == "all"
            ? ["notes", "clipboard", "calendar", "todo", "shelf", "scripts", "terminal", "memory"]
            : [normalizedSource]

        var buckets: [(heading: String, lines: [String])] = []

        for src in candidateSources {
            switch src {
            case "notes":
                guard contextPreferences.isPluginEnabled("notes"),
                      let plugin = resolveBuiltInPlugin("notes", as: QuickNotesPlugin.self) else { continue }
                let matches = plugin.state.documents.compactMap { doc -> String? in
                    let titleHit = doc.title.localizedCaseInsensitiveContains(trimmedQuery)
                    let tagHit = !doc.tag.isEmpty && doc.tag.localizedCaseInsensitiveContains(trimmedQuery)
                    let contentHit = doc.content.localizedCaseInsensitiveContains(trimmedQuery)
                    guard titleHit || tagHit || contentHit else { return nil }
                    let tagSuffix = doc.tag.isEmpty ? "" : " [\(doc.tag)]"
                    let excerpt = Self.centeredSearchExcerpt(
                        in: doc.content,
                        matching: trimmedQuery,
                        maxChars: 400
                    )
                    if excerpt.isEmpty {
                        return "\(doc.title)\(tagSuffix)"
                    }
                    return "\(doc.title)\(tagSuffix): \(excerpt)"
                }
                if !matches.isEmpty {
                    buckets.append(("Notes [notes]", Array(matches.prefix(clampedLimit))))
                }

            case "clipboard":
                guard contextPreferences.isPluginEnabled("clipboard"),
                      let plugin = resolveBuiltInPlugin("clipboard", as: ClipboardPlugin.self) else { continue }
                let matches = plugin.state.items.compactMap { item -> String? in
                    let searchable: String
                    switch item.type {
                    case .text(let text):
                        searchable = text
                    case .color(let hex, _, _, _, _):
                        searchable = hex
                    case .image:
                        return nil
                    }
                    guard searchable.localizedCaseInsensitiveContains(trimmedQuery) else { return nil }
                    let stamp = item.timestamp.formatted(date: .abbreviated, time: .shortened)
                    let excerpt = Self.centeredSearchExcerpt(
                        in: searchable,
                        matching: trimmedQuery,
                        maxChars: 300
                    )
                    return "[\(stamp)] \(excerpt)"
                }
                if !matches.isEmpty {
                    buckets.append(("Clipboard [clipboard]", Array(matches.prefix(clampedLimit))))
                }

            case "calendar":
                guard contextPreferences.isPluginEnabled("calendar") else { continue }
                let events = resolveBuiltInPlugin("calendar", as: CalendarPlugin.self)?.state.events
                    ?? resolvedStore?._calendarEvents
                    ?? []
                let matches = events.compactMap { event -> String? in
                    let hit = event.title.localizedCaseInsensitiveContains(trimmedQuery)
                        || event.location.localizedCaseInsensitiveContains(trimmedQuery)
                        || event.calendarTitle.localizedCaseInsensitiveContains(trimmedQuery)
                        || (event.notes?.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                    guard hit else { return nil }
                    let when = event.startTime.formatted(date: .abbreviated, time: .shortened)
                    var line = "\(when) · \(event.title) (\(event.calendarTitle))"
                    if !event.location.isEmpty && event.location != "Apple Calendar" {
                        line += " @ \(event.location)"
                    }
                    if let notes = event.notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        line += " — \(Self.centeredSearchExcerpt(in: notes, matching: trimmedQuery, maxChars: 180))"
                    }
                    return line
                }
                if !matches.isEmpty {
                    buckets.append(("Calendar [calendar]", Array(matches.prefix(clampedLimit))))
                }

            case "todo":
                guard contextPreferences.isPluginEnabled("todo") else { continue }
                let todos = resolveBuiltInPlugin("todo", as: TodoPlugin.self)?.state.todos
                    ?? resolvedStore?._todos
                    ?? []
                let matches = todos.compactMap { todo -> String? in
                    let hit = todo.title.localizedCaseInsensitiveContains(trimmedQuery)
                        || todo.listTitle.localizedCaseInsensitiveContains(trimmedQuery)
                    guard hit else { return nil }
                    let status = todo.isCompleted ? "[done]" : "[open]"
                    var line = "\(status) \(todo.title) [\(todo.listTitle)]"
                    if let due = todo.dueDate {
                        line += " (due \(due.formatted(date: .abbreviated, time: .shortened)))"
                    }
                    return line
                }
                if !matches.isEmpty {
                    buckets.append(("Reminders [todo]", Array(matches.prefix(clampedLimit))))
                }

            case "shelf":
                guard contextPreferences.isPluginEnabled("shelf") else { continue }
                let files = resolveBuiltInPlugin("shelf", as: DropShelfPlugin.self)?.state.files
                    ?? resolvedStore?._shelfFiles
                    ?? []
                let readableTextExts: Set<String> = ["md", "markdown", "txt", "json", "csv", "log"]
                let matches = files.compactMap { item -> String? in
                    let nameHit = item.name.localizedCaseInsensitiveContains(trimmedQuery)
                        || item.fileExtension.localizedCaseInsensitiveContains(trimmedQuery)
                    let ext = item.fileExtension.lowercased()
                    var contentExcerpt: String? = nil

                    if readableTextExts.contains(ext),
                       let url = item.resolvedURL ?? item.filePath.map({ URL(fileURLWithPath: $0) }),
                       FileManager.default.fileExists(atPath: url.path) {
                        let byteSize = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? Int(item.effectiveByteCount)
                        if byteSize <= 128 * 1024,
                           let text = try? String(contentsOf: url, encoding: .utf8),
                           text.localizedCaseInsensitiveContains(trimmedQuery) {
                            contentExcerpt = Self.centeredSearchExcerpt(
                                in: text,
                                matching: trimmedQuery,
                                maxChars: 300
                            )
                        }
                    }

                    guard nameHit || contentExcerpt != nil else { return nil }
                    let star = item.isFavorite ? "[starred] " : ""
                    let size = item.sizeDescription.isEmpty ? "" : " (\(item.sizeDescription))"
                    if let contentExcerpt, !contentExcerpt.isEmpty {
                        return "\(star)\(item.name)\(size): \(contentExcerpt)"
                    }
                    return "\(star)\(item.name)\(size) [\(item.ingestMode.rawValue)]"
                }
                if !matches.isEmpty {
                    buckets.append(("Drop Shelf [shelf]", Array(matches.prefix(clampedLimit))))
                }

            case "scripts":
                guard contextPreferences.isPluginEnabled("scripts"),
                      let plugin = resolveBuiltInPlugin("scripts", as: ScriptRunwayPlugin.self) else { continue }
                let matches = plugin.state.actions.compactMap { action -> String? in
                    let hit = action.name.localizedCaseInsensitiveContains(trimmedQuery)
                        || action.description.localizedCaseInsensitiveContains(trimmedQuery)
                        || action.scriptContent.localizedCaseInsensitiveContains(trimmedQuery)
                    guard hit else { return nil }
                    let desc = action.description.isEmpty ? "" : " — \(action.description)"
                    let body = Self.centeredSearchExcerpt(
                        in: action.scriptContent,
                        matching: trimmedQuery,
                        maxChars: 220
                    )
                    return "\(action.name) [\(action.commandType.rawValue)]\(desc) | \(body)"
                }
                if !matches.isEmpty {
                    buckets.append(("Script Runway [scripts]", Array(matches.prefix(clampedLimit))))
                }

            case "terminal":
                guard contextPreferences.isPluginEnabled("terminal"),
                      let plugin = resolveBuiltInPlugin("terminal", as: TerminalPlugin.self) else { continue }
                var matches: [String] = []
                if let last = plugin.state.lastCommandCompletion,
                   last.command.localizedCaseInsensitiveContains(trimmedQuery) {
                    matches.append("Last command: `\(last.command)` (exit \(last.exitCode), \(last.formattedDuration))")
                }
                if let buffer = plugin.terminalManager.recentSanitizedBufferText(maxLines: 60, maxChars: 4_000) {
                    for line in buffer.components(separatedBy: .newlines) where line.localizedCaseInsensitiveContains(trimmedQuery) {
                        let cleaned = Self.centeredSearchExcerpt(in: line, matching: trimmedQuery, maxChars: 240)
                        if !cleaned.isEmpty {
                            matches.append("Buffer: \(cleaned)")
                        }
                    }
                }
                if !matches.isEmpty {
                    buckets.append(("Terminal [terminal]", Array(matches.prefix(clampedLimit))))
                }

            case "memory":
                guard memorySearchAllowed else { continue }
                let recalled = memoryStore.recallStructured(query: trimmedQuery, markRecalled: false)
                var seenIds = Set<String>()
                var lines: [String] = []

                let recalledItems = recalled.proceduralRules + recalled.semanticFacts + recalled.episodicItems
                for item in recalledItems {
                    guard seenIds.insert("mem:\(item.id)").inserted else { continue }
                    lines.append("[\(item.memoryType.rawValue)/\(item.category.rawValue)] \(item.content)")
                }
                for item in memoryStore.activeItems() {
                    guard !seenIds.contains("mem:\(item.id)") else { continue }
                    let hit = item.content.localizedCaseInsensitiveContains(trimmedQuery)
                        || item.keywords.contains(where: { $0.localizedCaseInsensitiveContains(trimmedQuery) })
                    if hit {
                        seenIds.insert("mem:\(item.id)")
                        lines.append("[\(item.memoryType.rawValue)/\(item.category.rawValue)] \(item.content)")
                    }
                }
                for digest in recalled.episodicDigests {
                    guard seenIds.insert("dig:\(digest.id)").inserted else { continue }
                    lines.append("[digest] \(digest.title): \(digest.summary)")
                }
                for digest in memoryStore.episodicDigests() {
                    guard !seenIds.contains("dig:\(digest.id)") else { continue }
                    let hit = digest.title.localizedCaseInsensitiveContains(trimmedQuery)
                        || digest.summary.localizedCaseInsensitiveContains(trimmedQuery)
                        || digest.keywords.contains(where: { $0.localizedCaseInsensitiveContains(trimmedQuery) })
                    if hit {
                        seenIds.insert("dig:\(digest.id)")
                        lines.append("[digest] \(digest.title): \(digest.summary)")
                    }
                }
                if !lines.isEmpty {
                    buckets.append(("Personal Memory [memory]", Array(lines.prefix(clampedLimit))))
                }

            default:
                break
            }
        }

        guard !buckets.isEmpty else {
            return "No matches found for \"\(trimmedQuery)\" across enabled workspace sources."
        }

        // Round-robin across matching sources so one large pod doesn't crowd out others,
        // while strictly honoring the global `limit`.
        var selectedByBucket = Array(repeating: [String](), count: buckets.count)
        var cursors = Array(repeating: 0, count: buckets.count)
        var totalSelected = 0

        while totalSelected < clampedLimit {
            var advanced = false
            for idx in buckets.indices {
                if totalSelected >= clampedLimit { break }
                let cursor = cursors[idx]
                if cursor < buckets[idx].lines.count {
                    selectedByBucket[idx].append(buckets[idx].lines[cursor])
                    cursors[idx] = cursor + 1
                    totalSelected += 1
                    advanced = true
                }
            }
            if !advanced { break }
        }

        var outputLines: [String] = ["Workspace search results for \"\(trimmedQuery)\" (\(totalSelected) match(es)):"]
        for idx in buckets.indices where !selectedByBucket[idx].isEmpty {
            outputLines.append("")
            outputLines.append(buckets[idx].heading)
            for itemLine in selectedByBucket[idx] {
                outputLines.append("- \(itemLine)")
            }
        }
        return outputLines.joined(separator: "\n")
    }

    private static func centeredSearchExcerpt(
        in text: String,
        matching query: String,
        maxChars: Int
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let limit = max(32, maxChars)

        let collapse: (Substring) -> String = { sub in
            sub.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }

        if let range = trimmed.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            let leadTarget = limit / 3
            let startIdx = trimmed.index(
                range.lowerBound,
                offsetBy: -leadTarget,
                limitedBy: trimmed.startIndex
            ) ?? trimmed.startIndex
            let endIdx = trimmed.index(
                startIdx,
                offsetBy: limit,
                limitedBy: trimmed.endIndex
            ) ?? trimmed.endIndex

            var snippet = collapse(trimmed[startIdx..<endIdx])
            if snippet.count > limit {
                snippet = String(snippet.prefix(limit))
            }
            let hasLeadingClip = startIdx > trimmed.startIndex
            let hasTrailingClip = endIdx < trimmed.endIndex
            return "\(hasLeadingClip ? "…" : "")\(snippet)\(hasTrailingClip ? "…" : "")"
        }

        let collapsed = collapse(trimmed[...])
        if collapsed.count <= limit {
            return collapsed
        }
        return String(collapsed.prefix(limit - 1)) + "…"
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

    /// True when the active HTTP/Ollama provider has a known fetched model catalog
    /// and the user's currently configured model is not present in it.
    public var isConfiguredModelUnavailable: Bool {
        switch selectedProvider {
        case .httpOpenAI, .httpAnthropic, .httpOllama:
            let available = fetchedModels[selectedProvider] ?? []
            guard !available.isEmpty else { return false }
            let configured: String = {
                switch selectedProvider {
                case .httpOpenAI:
                    return activeHTTPProfile(for: .openAICompatible).model
                case .httpAnthropic:
                    return activeHTTPProfile(for: .anthropic).model
                case .httpOllama:
                    return ollamaModel
                default:
                    return ""
                }
            }().trimmingCharacters(in: .whitespacesAndNewlines)
            return !configured.isEmpty && !available.contains(configured)
        case .appleIntelligence, .localCLI:
            return false
        }
    }

    private func persistFetchedModels() {
        var rawModels: [String: [String]] = [:]
        for (provider, models) in fetchedModels {
            rawModels[provider.rawValue] = models
        }
        storage.setCodable(rawModels, forKey: "fetchedModels")
    }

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
                    if openAIModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        openAIModel = models[0]
                    }
                case .httpOllama:
                    if ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ollamaModel = models[0]
                    }
                case .httpAnthropic:
                    if anthropicModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        anthropicModel = models[0]
                    }
                default:
                    break
                }
            }
            persistFetchedModels()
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
        screenCaptureErrorMessage = nil
        let freshL1 = perceptionService.captureLightContext(allowAXSelection: true)
        if let existing = liveScreenContext, existing.level == .visualL2 {
            if let freshL1 {
                liveScreenContext = AmbientScreenContext(
                    appName: freshL1.appName,
                    bundleIdentifier: freshL1.bundleIdentifier,
                    windowTitle: freshL1.windowTitle,
                    browserURL: freshL1.browserURL,
                    selectedText: freshL1.selectedText,
                    ocrText: existing.ocrText,
                    capturedImagePath: existing.capturedImagePath,
                    capturedAt: freshL1.capturedAt,
                    level: .visualL2
                )
            }
            return
        }
        liveScreenContext = freshL1
    }

    // MARK: - Quick-Ask Hotkey Preparation

    public func prepareQuickAsk(capturedContext: AmbientScreenContext?) {
        liveScreenContext = capturedContext
        isScreenContextAttached = true
        screenCaptureErrorMessage = nil
        if let sel = capturedContext?.selectedText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sel.isEmpty {
            capturedSelection = sel
            capturedSourceApp = capturedContext?.appName
        }
        if rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
            selectedRoleId = AIQuickActionType.ask.id
        }
        pendingQuickAskFocus = true
        focusRequestCounter &+= 1
    }

    // MARK: - Native Voice Dictation

    public var currentWhisperEndpoint: AIVoiceWhisperEndpoint? {
        let activeOpenAI = activeHTTPProfile(for: .openAICompatible)
        let activeKey = apiKey(for: activeOpenAI).trimmingCharacters(in: .whitespacesAndNewlines)
        let activeBase = activeOpenAI.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !activeBase.isEmpty && (!activeKey.isEmpty || AIProviderCapabilities.isLoopbackURL(activeBase)) {
            return AIVoiceWhisperEndpoint(baseURL: activeBase, apiKey: activeKey.isEmpty ? nil : activeKey)
        }
        for profile in httpProviderProfiles where profile.protocolKind == .openAICompatible {
            let key = apiKey(for: profile).trimmingCharacters(in: .whitespacesAndNewlines)
            let base = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty && (!key.isEmpty || AIProviderCapabilities.isLoopbackURL(base)) {
                return AIVoiceWhisperEndpoint(baseURL: base, apiKey: key.isEmpty ? nil : key)
            }
        }
        return nil
    }

    public func startVoiceDictation() async {
        let prior = currentInputText
        await voiceInputService.startRecording(priorInput: prior) { [weak self] updatedText in
            self?.currentInputText = updatedText
        }
    }

    @discardableResult
    public func finishVoiceDictation(autoSend: Bool = false) async -> String? {
        let finalized = await voiceInputService.stopAndFinalize(whisperEndpoint: currentWhisperEndpoint)
        guard let finalized else { return nil }
        currentInputText = finalized
        if autoSend && !finalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let askRole = rolePresets.first(where: { $0.id == AIQuickActionType.ask.id }) ?? selectedRole
            let policy = AIRoleCapabilityPolicy.resolve(for: askRole)
            currentInputText = ""
            stagedDropText = nil
            sendPrompt(finalized, role: askRole, includeHistory: policy.tier == .assistant)
        }
        return finalized
    }

    public func cancelVoiceDictation() async {
        let restored = await voiceInputService.cancel()
        currentInputText = restored
    }

    // MARK: - Personal Playbooks CRUD & Execution

    public func addPlaybook(_ playbook: AIPersonalPlaybook) {
        var resolved = playbook
        if playbooks.contains(where: { $0.id == resolved.id }) {
            resolved.id = "\(resolved.id)-\(UUID().uuidString.prefix(4).lowercased())"
        }
        playbooks.append(resolved)
        if resolved.pinToRail, isDecomposed {
            boundStore?.ensurePodFitsDecomposedChips(podId: "ai")
        }
        boundStore?.invalidateLayoutCache()
        boundStore?.onWindowsRebuildNeeded?()
    }

    public func updatePlaybook(_ playbook: AIPersonalPlaybook) {
        guard let idx = playbooks.firstIndex(where: { $0.id == playbook.id }) else { return }
        let wasPinned = playbooks[idx].pinToRail
        playbooks[idx] = playbook
        if !wasPinned && playbook.pinToRail && isDecomposed {
            boundStore?.ensurePodFitsDecomposedChips(podId: "ai")
        } else if wasPinned && !playbook.pinToRail {
            boundStore?.unpinItem(id: "ai-playbook-\(playbook.id)")
        }
        boundStore?.invalidateLayoutCache()
        boundStore?.onWindowsRebuildNeeded?()
    }

    public func deletePlaybook(id: String) {
        guard let target = playbooks.first(where: { $0.id == id }) else { return }
        if target.isBuiltIn {
            deletedBuiltInPlaybookIds.insert(id)
            storage.setCodable(Array(deletedBuiltInPlaybookIds).sorted(), forKey: "deletedBuiltInPlaybookIds")
        }
        playbooks.removeAll { $0.id == id }
        boundStore?.unpinItem(id: "ai-playbook-\(id)")
        boundStore?.invalidateLayoutCache()
        boundStore?.onWindowsRebuildNeeded?()
    }

    public func togglePlaybookPinToRail(id: String) {
        guard let idx = playbooks.firstIndex(where: { $0.id == id }) else { return }
        playbooks[idx].pinToRail.toggle()
        let isNowPinned = playbooks[idx].pinToRail
        if isNowPinned && isDecomposed {
            boundStore?.ensurePodFitsDecomposedChips(podId: "ai")
        } else if !isNowPinned {
            boundStore?.unpinItem(id: "ai-playbook-\(id)")
        }
        boundStore?.invalidateLayoutCache()
        boundStore?.onWindowsRebuildNeeded?()
    }

    @discardableResult
    public func savePromptAsPlaybook(
        title: String,
        prompt: String,
        icon: String = "bolt.heart.fill"
    ) -> AIPersonalPlaybook {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let slugBase = cleanTitle.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let id = (slugBase.isEmpty ? "playbook" : slugBase) + "-\(UUID().uuidString.prefix(4).lowercased())"
        let created = AIPersonalPlaybook(
            id: id,
            title: cleanTitle.isEmpty ? "Custom Playbook" : cleanTitle,
            subtitle: "",
            systemIcon: icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "bolt.heart.fill" : icon,
            promptTemplate: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            contextSources: contextPreferences.enabledSources,
            includeActivityTrail: includeBreadcrumbTrailInPrompt,
            preferredSlot: .mainAssistant,
            pinToRail: false,
            isBuiltIn: false
        )
        addPlaybook(created)
        return created
    }

    public func runPlaybook(
        _ playbook: AIPersonalPlaybook,
        customInput: String? = nil,
        store: PurahWorkspaceStore? = nil,
        fromSteppedChip: Bool = false,
        now: Date = Date()
    ) {
        let resolvedStore = store ?? boundStore
        if let resolvedStore, boundStore == nil {
            boundStore = resolvedStore
        }

        let askRole = rolePresets.first(where: { $0.id == AIQuickActionType.ask.id })
            ?? AIRolePreset.from(action: .ask)
        selectedRoleId = askRole.id
        activeRole = askRole
        activeQuickAction = .ask

        if playbook.id == "distill-active-page"
            || playbook.promptTemplate.contains("{selection}")
            || liveScreenContext == nil {
            let previousAutoSense = isAutoScreenPerceptionEnabled
            if !previousAutoSense && (playbook.id == "distill-active-page" || playbook.promptTemplate.contains("{selection}")) {
                if let captured = perceptionService.captureLightContext(allowAXSelection: true) {
                    liveScreenContext = captured
                    isScreenContextAttached = true
                }
            } else {
                refreshLightScreenContext(for: askRole)
            }
        }
        if liveScreenContext != nil {
            isScreenContextAttached = true
        }

        let inputValue = (customInput ?? currentInputText).trimmingCharacters(in: .whitespacesAndNewlines)
        let selectionValue = (liveScreenContext?.selectedText ?? capturedSelection ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var expanded = playbook.promptTemplate
        let hadInputPlaceholder = expanded.contains("{input}")
        expanded = expanded.replacingOccurrences(of: "{input}", with: inputValue)
        expanded = expanded.replacingOccurrences(of: "{selection}", with: selectionValue)
        if !hadInputPlaceholder && !inputValue.isEmpty {
            expanded = expanded.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + inputValue
        }
        expanded = expanded
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if customInput == nil {
            currentInputText = ""
            stagedDropText = nil
        }

        let steppedKey = (fromSteppedChip || playbook.pinToRail) ? "playbook-\(playbook.id)" : nil
        if let steppedKey {
            steppedOutputs[steppedKey] = ""
            steppedRawStreams[steppedKey] = ""
            steppedRunningRoleIds.insert(steppedKey)
        }

        sendPrompt(
            expanded.isEmpty ? playbook.resolvedTitle : expanded,
            quickAction: .ask,
            role: askRole,
            originalSelection: selectionValue.isEmpty ? nil : selectionValue,
            includeHistory: true,
            bypassFileCheck: false,
            contextSourcesOverride: playbook.contextSources,
            includeBreadcrumbTrailOverride: playbook.includeActivityTrail,
            executionSlotOverride: playbook.preferredSlot,
            steppedPlaybookKey: steppedKey,
            now: now
        )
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
        } catch let perceptionError as AmbientPerceptionError {
            screenCaptureErrorMessage = perceptionError.localizedMessage
        } catch {
            screenCaptureErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Prompt Execution & Streaming
    public func latestAssistantMessage(for roleId: String) -> AIChatMessage? {
        if let wf = workflowMessages.last(where: {
            $0.role == .assistant && ($0.roleId == roleId || $0.quickAction?.id == roleId)
        }) {
            return wf
        }
        return activeSession?.messages.last(where: {
            $0.role == .assistant && ($0.roleId == roleId || $0.quickAction?.id == roleId)
        })
    }

    public func latestUserMessage(for roleId: String) -> AIChatMessage? {
        if let wf = workflowMessages.last(where: {
            $0.role == .user && ($0.roleId == roleId || $0.quickAction?.id == roleId)
        }) {
            return wf
        }
        return activeSession?.messages.last(where: {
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
        skipFileEnrichment: Bool = false,
        contextSourcesOverride: Set<AIContextSnapshot.Source>? = nil,
        includeBreadcrumbTrailOverride: Bool? = nil,
        executionSlotOverride: AIExecutionSlot? = nil,
        steppedPlaybookKey: String? = nil,
        now: Date = Date()
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasVisualCapture = isScreenContextAttached && liveScreenContext?.level == .visualL2
        guard !trimmed.isEmpty || !stagedAttachments.isEmpty || activeSkill != nil || hasVisualCapture else { return }

        // Interactive local file access permission check (HTTP non-CLI only; CLI agents
        // handle local paths natively under Purah's AIPermissionBridge destructive guard).
        if !bypassFileCheck && !skipFileEnrichment && selectedProvider != .localCLI {
            let referencedPaths = AIAssistantService.extractReferencedLocalPaths(in: trimmed)
            let unapprovedPaths = referencedPaths.filter { !self.isPathAllowed($0) }
            if !unapprovedPaths.isEmpty {
                self.pendingPermissionRequest = PendingFilePermissionRequest(
                    paths: unapprovedPaths,
                    prompt: trimmed,
                    role: role,
                    originalSelection: originalSelection,
                    includeHistory: includeHistory,
                    activeSkill: activeSkill,
                    now: now
                )
                return
            }
        }

        let effectiveRole = role
        let effectiveAction = quickAction ?? (effectiveRole.flatMap { AIQuickActionType(rawValue: $0.id) })
        let effectiveRoleTitle = effectiveRole?.title ?? effectiveAction?.title
        let effectiveRoleId = effectiveRole?.id ?? effectiveAction?.id
        let rolePolicy = AIRoleCapabilityPolicy.resolve(for: effectiveRole, action: effectiveAction)
        let isWorkflowTransform = rolePolicy.tier == .transform

        if !isWorkflowTransform && isStreaming {
            let queued = QueuedMainPrompt(
                prompt: trimmed,
                attachments: stagedAttachments,
                activeSkill: activeSkill,
                role: effectiveRole,
                quickAction: effectiveAction,
                includeHistory: includeHistory,
                createdAt: now
            )
            stagedAttachments.removeAll()
            activeSkill = nil
            queuedUserPrompts.append(queued)
            return
        }

        cancelPendingCLIBatchConsolidation(preserveInFlightTurns: true)
        if isWorkflowTransform {
            stopStreaming()
        }
        viewingStepIndex = nil
        workflowViewingStepIndex = nil

        if sessions.isEmpty || !sessions.contains(where: { $0.id == activeSessionId }) {
            createNewSession()
        }

        guard let sessionIdx = sessions.firstIndex(where: { $0.id == activeSessionId }) else { return }
        let isSessionIncognito = sessions[sessionIdx].isIncognito
        let effectiveLongTermMemoryEnabled = isLongTermMemoryEnabled && !isSessionIncognito

        // After the session reset, which clears staged attachments.
        if !skipFileEnrichment {
            attachReferencedImages(in: trimmed)
        }

        let hasExternalSelection = !(originalSelection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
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

        if !isWorkflowTransform {
            _ = insertChapterBoundaryIfNeeded(now: now, deferCLIBatchToPostStream: true)
        }
        let activeSlot: AIExecutionSlot = executionSlotOverride ?? (rolePolicy.tier == .transform ? .fastWorkflow : .mainAssistant)
        let routedSettings = resolvedSettingsSnapshot(for: activeSlot) ?? currentSettingsSnapshot
        let capabilities = AIProviderCapabilities.resolve(
            provider: routedSettings.provider,
            cliExecutable: routedSettings.cli,
            model: routedSettings.model ?? "",
            baseURL: routedSettings.endpoint,
            discoveredContract: routedSettings.discoveredCLIContract
        )

        // Universal `/task` / `/subagent` offload (all providers) + automatic CLI heavy-task offload.
        let offloadClassification: AISubagentIntentClassifier.Classification? = {
            guard !isWorkflowTransform, customSystemPrompt == nil else { return nil }
            if let explicit = Self.explicitSubagentCommandClassification(for: trimmed) {
                return explicit
            }
            if routedSettings.provider == .localCLI {
                let classified = AISubagentIntentClassifier.classifyForCLIMainTurn(
                    prompt: trimmed,
                    hasAttachments: !stagedAttachments.isEmpty
                )
                return classified.shouldOffload ? classified : nil
            }
            return nil
        }()

        if let classification = offloadClassification, classification.shouldOffload {
            let userMessageContent: String
            if !trimmed.isEmpty {
                userMessageContent = trimmed
            } else if let skillTrigger = skillInvocationTrigger {
                userMessageContent = skillTrigger
            } else {
                userMessageContent = "Sent attachments"
            }
            let skillRecord: String? = trimmed.isEmpty ? skillBlocksForHistory : nil
            activeSkill = nil

            let userMsg = AIChatMessage(
                role: .user,
                content: userMessageContent,
                attachments: stagedAttachments,
                timestamp: now,
                quickAction: effectiveAction,
                originalSelection: resolvedOriginal,
                roleTitle: effectiveRoleTitle,
                roleId: effectiveRoleId,
                skillInvocation: skillRecord
            )
            stagedAttachments.removeAll()

            sessions[sessionIdx].messages.append(userMsg)
            if sessions[sessionIdx].title == "New Chat" || sessions[sessionIdx].title.isEmpty {
                let firstLine = trimmed.components(separatedBy: .newlines).first(where: { !$0.isEmpty }) ?? trimmed
                let titleCandidate = String(firstLine.prefix(24)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !titleCandidate.isEmpty {
                    sessions[sessionIdx].title = titleCandidate
                }
            }

            var offloadPrompt = classification.normalizedPrompt
            if !attachedResonanceMatches.isEmpty {
                if !isSessionIncognito {
                    let resonanceBlock = PersonalResonanceEngine.promptBlock(for: attachedResonanceMatches)
                    if !resonanceBlock.isEmpty {
                        offloadPrompt = resonanceBlock + "\n\n" + offloadPrompt
                    }
                }
                attachedResonanceMatches.removeAll()
                activeResonanceMatches.removeAll()
                isResonancePreviewExpanded = false
                dismissedResonanceQuery = nil
            }

            let job = subagentManager.enqueue(
                title: classification.title,
                prompt: offloadPrompt,
                attachments: userMsg.attachments,
                workingDirectory: nil,
                originSessionId: sessions[sessionIdx].id,
                originRoleId: effectiveRoleId,
                now: now
            )

            let handoffText = AITargetLanguage.isPrimarilyChinese(trimmed)
                ? "已将「\(job.title)」交给后台子任务处理，完成后会把结果发回这里，我们可以继续聊。"
                : "Handed off \"\(job.title)\" to a background subagent — I'll post the result here once it's ready. Feel free to keep chatting."

            let handoffMsg = AIChatMessage(
                role: .assistant,
                content: handoffText,
                timestamp: now,
                roleTitle: effectiveRoleTitle,
                roleId: effectiveRoleId,
                providerKind: routedSettings.provider
            )
            sessions[sessionIdx].messages.append(handoffMsg)
            sessions[sessionIdx].updatedAt = now
            sessions[sessionIdx].providerKind = routedSettings.provider
            sessions[sessionIdx].messageCount = sessions[sessionIdx].effectiveMessageCount
            persistSession(sessions[sessionIdx])
            return
        }

        let skillEnrichedPrompt: String
        let skillDirectories: [String]
        if skipFileEnrichment {
            skillEnrichedPrompt = trimmed
            skillDirectories = []
        } else {
            let (enriched, _) = AIAssistantService.enrichPromptWithLocalSkills(
                trimmed,
                skills: skillConfig,
                allowedPaths: allowedFilePaths,
                activeSkill: activeSkill,
                availableSkills: localSkills,
                skillDelivery: AIAssistantService.skillDelivery(for: routedSettings.provider, cli: routedSettings.cli)
            )
            skillEnrichedPrompt = enriched
            skillDirectories = AIAssistantService.skillDirectories(
                activeSkill: activeSkill,
                prompt: trimmed,
                availableSkills: localSkills
            )
        }
        activeSkill = nil

        let capturedActiveAppBundleId = isScreenContextAttached ? liveScreenContext?.bundleIdentifier : nil

        var dynamicContextParts: [String] = []
        if rolePolicy.allowsToolsAndActionDrafts {
            dynamicContextParts.append(AIActionDraftParser.clockContextLine(now: now))
            if let subagentSummary = subagentManager.runtimeContextSummaryBlock() {
                dynamicContextParts.append(subagentSummary)
            }
        }

        if effectiveLongTermMemoryEnabled && rolePolicy.readsLongTermMemory {
            let allowedNS = rolePolicy.allowedReadNamespaces(
                roleId: effectiveRoleId,
                activeAppBundleId: capturedActiveAppBundleId
            )
            let dynamicMemoryBlock = memoryStore.dynamicRecallBlock(
                query: trimmed,
                activeAppBundleId: capturedActiveAppBundleId,
                roleId: effectiveRoleId,
                allowedNamespaces: allowedNS,
                now: now
            )
            if !dynamicMemoryBlock.isEmpty {
                dynamicContextParts.append(dynamicMemoryBlock)
            }
        }

        if !attachedResonanceMatches.isEmpty {
            if !isSessionIncognito {
                let resonanceBlock = PersonalResonanceEngine.promptBlock(for: attachedResonanceMatches)
                if !resonanceBlock.isEmpty {
                    dynamicContextParts.append(resonanceBlock)
                }
            }
            attachedResonanceMatches.removeAll()
            activeResonanceMatches.removeAll()
            isResonancePreviewExpanded = false
            dismissedResonanceQuery = nil
        }

        let effectiveContextPreferences: AIContextPreferences = {
            guard let overrideSources = contextSourcesOverride else {
                return contextPreferences
            }
            var temp = contextPreferences
            for src in overrideSources {
                temp.setEnabled(true, for: src)
            }
            return temp
        }()

        if rolePolicy.attachesWorkspaceContext {
            let context = workspaceContextSnapshot(
                preferencesOverride: effectiveContextPreferences,
                now: now
            ).promptBlock()
            if !context.isEmpty {
                dynamicContextParts.append(context)
            }
        }

        if !isWorkflowTransform, let livingNote = currentPinnedLivingNote() {
            let escapedId = livingNote.id.replacingOccurrences(of: "\"", with: "&quot;")
            let escapedTitle = livingNote.title.replacingOccurrences(of: "\"", with: "&quot;")
            let livingNoteBlock = """
            <pinned_living_note id="\(escapedId)" title="\(escapedTitle)">
            \(livingNote.content.prefix(3_000))
            </pinned_living_note>
            """
            dynamicContextParts.append(livingNoteBlock)
        }

        let effectiveIncludeTrail = includeBreadcrumbTrailOverride ?? includeBreadcrumbTrailInPrompt
        if rolePolicy.attachesLightScreenContext && effectiveIncludeTrail {
            let trailBlock = perceptionService.breadcrumbStore.promptBlock(now: now)
            if !trailBlock.isEmpty {
                dynamicContextParts.append(trailBlock)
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
                dynamicContextParts.append(screenBlock)
            }
            if rolePolicy.allowsVisualCapture,
               effectiveContext.level == .visualL2 {
                attachedVisualForThisTurn = true
                let cliAcceptsNativeFile = routedSettings.provider == .localCLI
                    && routedSettings.discoveredCLIContract?.fileAttachmentFlag != nil
                if (capabilities.visualTransport == .inlineImage || cliAcceptsNativeFile),
                   let imagePath = effectiveContext.capturedImagePath,
                   !stagedAttachments.contains(where: { $0.filePath == imagePath }) {
                    if var attachment = aiService.makeAttachment(from: URL(fileURLWithPath: imagePath)) {
                        if let ocr = effectiveContext.ocrText?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !ocr.isEmpty {
                            attachment.textPreview = ocr
                        }
                        stagedAttachments.append(attachment)
                    } else if cliAcceptsNativeFile {
                        stagedAttachments.append(AIAttachmentItem(
                            name: (imagePath as NSString).lastPathComponent,
                            kind: .image,
                            filePath: imagePath,
                            textPreview: effectiveContext.ocrText,
                            byteSize: 0
                        ))
                    }
                }
            }
        }

        dynamicContextParts.append(skillEnrichedPrompt)
        let enrichedPrompt = dynamicContextParts
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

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

        if effectiveLongTermMemoryEnabled {
            if rolePolicy.readsLongTermMemory {
                let staticCoreBlock = memoryStore.staticCoreProfileBlock()
                if !staticCoreBlock.isEmpty {
                    effectivePromptOverride = [effectivePromptOverride, staticCoreBlock]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                }
            } else if rolePolicy.memoryReadScope == .proceduralRulesOnly {
                let proceduralBlock = memoryStore.recallPromptBlock(
                    query: trimmed,
                    roleId: effectiveRoleId,
                    allowedNamespaces: rolePolicy.allowedReadNamespaces(roleId: effectiveRoleId),
                    allowedTypes: rolePolicy.allowedReadTypes,
                    maxChars: 600
                )
                if !proceduralBlock.isEmpty {
                    effectivePromptOverride = [effectivePromptOverride, proceduralBlock]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                }
            }
        }

        if customSystemPrompt == nil, rolePolicy.allowsToolsAndActionDrafts {
            let declaredActions = pluginAIBridge.allDeclaredActions()
            if routedSettings.provider == .appleIntelligence {
                // Keep on-device Apple Intelligence lean: never inject heavy subagent
                // dispatch instructions, and only inject action-draft syntax when an
                // external plugin explicitly registered actions.
                if !declaredActions.isEmpty {
                    effectivePromptOverride = [
                        effectivePromptOverride,
                        AIActionDraftParser.staticInstructions(pluginActions: declaredActions)
                    ]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n\n")
                }
            } else {
                effectivePromptOverride = [
                    effectivePromptOverride,
                    AIActionDraftParser.staticInstructions(pluginActions: declaredActions),
                    AISubagentDispatchParser.staticInstructionsBlock
                ]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
            }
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
            timestamp: now,
            quickAction: effectiveAction,
            originalSelection: resolvedOriginal,
            systemPromptOverride: effectivePromptOverride,
            roleTitle: effectiveRoleTitle,
            roleId: effectiveRoleId,
            skillInvocation: skillRecord
        )
        stagedAttachments.removeAll()
        if attachedVisualForThisTurn, let existing = liveScreenContext {
            lastAttemptedVisualContext = existing
            liveScreenContext = existing.strippingVisualCapture()
        } else {
            lastAttemptedVisualContext = nil
        }

        let assistantMsgId = UUID()
        let assistantPlaceholder = AIChatMessage(
            id: assistantMsgId,
            role: .assistant,
            content: "",
            timestamp: now,
            quickAction: effectiveAction,
            originalSelection: resolvedOriginal,
            systemPromptOverride: effectivePromptOverride,
            roleTitle: effectiveRoleTitle,
            roleId: effectiveRoleId
        )

        if isWorkflowTransform {
            workflowMessages.append(userMsg)
            workflowMessages.append(assistantPlaceholder)
        } else {
            sessions[sessionIdx].messages.append(userMsg)
            sessions[sessionIdx].messages.append(assistantPlaceholder)
            sessions[sessionIdx].updatedAt = now
            sessions[sessionIdx].providerKind = routedSettings.provider

            if sessions[sessionIdx].title == "New Chat" || sessions[sessionIdx].title.isEmpty {
                let firstLine = trimmed.components(separatedBy: .newlines).first(where: { !$0.isEmpty }) ?? trimmed
                let titleCandidate = String(firstLine.prefix(24)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !titleCandidate.isEmpty {
                    sessions[sessionIdx].title = titleCandidate
                }
            }
        }

        isStreaming = true
        liveToolSteps = []
        liveRunningToolTitle = nil
        switch routedSettings.provider {
        case .localCLI:
            liveStatusText = String(format: "ai.status.startingCLI".localized, routedSettings.cli.displayName)
        case .appleIntelligence:
            liveStatusText = "ai.status.thinkingOnDevice".localized
        case .httpOpenAI, .httpAnthropic, .httpOllama:
            liveStatusText = "ai.status.connecting".localized
        }
        activeQuickAction = effectiveAction
        activeRole = effectiveRole
        pendingStreamPaint?.cancel()
        pendingStreamPaint = nil
        pendingStreamPaintTarget = nil
        accumulatedStreamRaw = ""
        streamGeneration &+= 1
        let generation = streamGeneration
        if let steppedPlaybookKey {
            activePlaybookSteppedKey = (key: steppedPlaybookKey, generation: generation)
        } else {
            activePlaybookSteppedKey = nil
        }

        let msgsToSend: [AIChatMessage]
        if isWorkflowTransform {
            if includeHistory {
                var wfHistory = Array(workflowMessages.dropLast())
                if let lastIdx = wfHistory.indices.last, wfHistory[lastIdx].role == .user {
                    wfHistory[lastIdx].content = enrichedPrompt
                }
                msgsToSend = wfHistory
            } else {
                var single = userMsg
                single.content = enrichedPrompt
                msgsToSend = [single]
            }
        } else if includeHistory || rolePolicy.tier == .assistant {
            var history = activeChapterMessages(in: Array(sessions[sessionIdx].messages.dropLast()))
            if let lastIdx = history.indices.last, history[lastIdx].role == .user {
                history[lastIdx].content = enrichedPrompt
            }
            let budgeted = AIContextBudget.fittingWithRollingSummary(
                history,
                existingSummary: sessions[sessionIdx].rollingSummary,
                previouslyConsolidatedCount: sessions[sessionIdx].lastConsolidatedMessageCount,
                systemPrompt: effectivePromptOverride,
                provider: routedSettings.provider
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

        if !isWorkflowTransform {
            sessions[sessionIdx].messageCount = sessions[sessionIdx].effectiveMessageCount
            repository.update(sessions[sessionIdx])
        }

        let targetSessionId = isWorkflowTransform ? Self.workflowBufferSentinelSessionId : activeSessionId
        let settings = routedSettings
        let fallbackHTTPSettings = quietBackgroundHTTPFallbackSnapshot
        let provider = settings.provider
        let shouldAttachToolSession = rolePolicy.allowsToolsAndActionDrafts && capabilities.supportsInAppToolLoop
        let capturedRole = effectiveRole
        let capturedUserTextForMemory = userMessageContent
        let capturedSkillConfig = skillConfig
        let capturedAllowedPaths = allowedFilePaths
        let capturedContextPrefs = effectiveContextPreferences
        let capturedLongTermMemory = effectiveLongTermMemoryEnabled
        let capturedMCPServers = mcpServers
        let capturedMCPClient = mcpClient
        let capturedMCPConfigPath = AIAssistantService.mcpConfigPath(servers: mcpServers)

        // The CLI's own record of this conversation. Tagged with its executable
        // identity so switching CLIs never passes a foreign session ID.
        let sessionIdBox = CLIStreamSessionIDBox()
        let toolStepsBox = ToolInvocationStepsBox()
        let didDispatchViaToolBox = SubagentDispatchFlagBox()
        let cliOwnerId = AIAssistantService.cliSessionOwnerId(
            executable: settings.cli,
            cliPath: settings.customCLIPath
        )
        let resumeCLISessionId = (provider == .localCLI && !isWorkflowTransform)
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
        let searchHandlerBlock: AIToolOrchestrator.WorkspaceSearchHandler = { [weak self] query, source, limit in
            await MainActor.run {
                self?.searchWorkspace(query: query, source: source, limit: limit)
                    ?? "Workspace search unavailable."
            }
        }
        let searchHandler: AIToolOrchestrator.WorkspaceSearchHandler? =
            (capturedContextPrefs.hasAnyEnabledSource || capturedLongTermMemory) ? searchHandlerBlock : nil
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

        let subagentBridge = AISubagentToolBridge(
            dispatchSubagent: { [weak self] title, prompt, workingDirectory in
                didDispatchViaToolBox.markDispatched()
                return await MainActor.run { [weak self] in
                    guard let self else { return "Subagent manager unavailable." }
                    let job = self.subagentManager.enqueue(
                        title: title,
                        prompt: prompt,
                        workingDirectory: workingDirectory,
                        originSessionId: targetSessionId,
                        originRoleId: effectiveRoleId
                    )
                    return "Dispatched background subagent [\(job.id)] \"\(job.title)\" (status: \(job.status.rawValue))."
                }
            },
            listSubagents: { [weak self] in
                await MainActor.run { [weak self] in
                    guard let self else { return "No active or recent background subagents." }
                    return self.subagentManager.runtimeContextSummaryBlock()
                        ?? "No active or recent background subagents."
                }
            },
            cancelSubagent: { [weak self] jobId in
                await MainActor.run { [weak self] in
                    guard let self else { return "Subagent manager unavailable." }
                    let cancelled = self.subagentManager.cancel(jobId: jobId)
                    return cancelled
                        ? "Cancelled background subagent [\(jobId)]."
                        : "No active background subagent found with id '\(jobId)'."
                }
            }
        )

        let dispatcherSession: AIToolExecutionSession? = (!isWorkflowTransform && shouldAttachToolSession)
            ? AIToolOrchestrator.buildMainAssistantDispatcherSession(
                role: capturedRole,
                action: effectiveAction,
                subagentBridge: subagentBridge,
                onStepStarted: stepStartedHandler,
                onStepCompleted: stepCompletedHandler
            )
            : nil

        let syncBaseToolSession: AIToolExecutionSession? = (shouldAttachToolSession && !hasEnabledMCP)
            ? AIToolOrchestrator.buildLocalSession(
                role: capturedRole,
                action: effectiveAction,
                skillConfig: capturedSkillConfig,
                allowedPaths: capturedAllowedPaths,
                contextPreferences: capturedContextPrefs,
                workspacePodReader: podReader,
                workspaceSearchHandler: searchHandler,
                onStepStarted: stepStartedHandler,
                onStepCompleted: stepCompletedHandler
            )
            : nil

        currentStreamingTask = Task { [weak self] in
            guard let self else { return }
            let baseToolSession: AIToolExecutionSession?
            if shouldAttachToolSession && hasEnabledMCP {
                await MainActor.run { [weak self] in
                    guard let self, generation == self.streamGeneration else { return }
                    self.liveStatusText = "ai.status.preparingTools".localized
                }
                baseToolSession = await AIToolOrchestrator.buildSession(
                    role: capturedRole,
                    action: effectiveAction,
                    skillConfig: capturedSkillConfig,
                    allowedPaths: capturedAllowedPaths,
                    contextPreferences: capturedContextPrefs,
                    mcpServers: capturedMCPServers,
                    mcpClient: capturedMCPClient,
                    workspacePodReader: podReader,
                    workspaceSearchHandler: searchHandler,
                    onStepStarted: stepStartedHandler,
                    onStepCompleted: stepCompletedHandler
                )
            } else {
                baseToolSession = syncBaseToolSession
            }
            let resolvedToolSession = Self.mergingToolSessions(dispatcherSession, baseToolSession)

            let request = AIExecutionRequest(
                messages: msgsToSend,
                settings: settings,
                systemPromptOverride: effectivePromptOverride,
                skillDirectories: skillDirectories,
                mcpConfigPath: capturedMCPConfigPath,
                resumeCLISessionId: resumeCLISessionId,
                toolSession: resolvedToolSession
            )

            var returnedStreamText = ""
            do {
                returnedStreamText = try await self.aiService.streamChat(
                    request,
                    onCLISessionId: { sessionIdBox.set($0) },
                    onServedModel: { [weak self] served in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            // Attribution only. A server that reports a different model
                            // than requested is telling us what answered, not asking us
                            // to change the configured model for subsequent requests.
                            self.recordServedModel(
                                served,
                                provider: provider,
                                forSession: targetSessionId,
                                assistantMsgId: assistantMsgId
                            )
                        }
                    },
                    onStatus: { [weak self] status in
                        Task { @MainActor [weak self] in
                            guard let self, generation == self.streamGeneration else { return }
                            self.liveStatusText = status
                        }
                    },
                    onToolStepStarted: stepStartedHandler,
                    onToolStepCompleted: stepCompletedHandler,
                    onChunk: { [weak self] chunk in
                        Task { @MainActor [weak self] in
                            self?.handleChunk(chunk, forSession: targetSessionId, assistantMsgId: assistantMsgId, generation: generation)
                        }
                    }
                )
            } catch {
                Task { @MainActor [weak self] in
                    self?.handleStreamingError(
                        error,
                        forSession: targetSessionId,
                        assistantMsgId: assistantMsgId,
                        provider: provider,
                        generation: generation
                    )
                }
            }

            let finalReturnedText = returnedStreamText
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
                    hasExternalSelection: hasExternalSelection,
                    isSessionIncognito: isSessionIncognito,
                    didDispatchSubagentViaTool: didDispatchViaToolBox.didDispatch,
                    streamedReturnText: finalReturnedText,
                    generation: generation
                )
            }
        }
    }

    private static func explicitSubagentCommandClassification(
        for trimmed: String
    ) -> AISubagentIntentClassifier.Classification? {
        let lower = trimmed.lowercased()
        for prefix in ["/task", "/subagent"] {
            guard lower.hasPrefix(prefix) else { continue }
            let afterPrefix = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
            guard afterPrefix < trimmed.endIndex, trimmed[afterPrefix].isWhitespace else { continue }
            let rest = String(trimmed[afterPrefix...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rest.isEmpty else { return nil }
            return AISubagentIntentClassifier.Classification(
                shouldOffload: true,
                title: AISubagentIntentClassifier.deriveTitle(from: rest),
                normalizedPrompt: rest
            )
        }
        return nil
    }

    private static func mergingToolSessions(
        _ primary: AIToolExecutionSession?,
        _ secondary: AIToolExecutionSession?
    ) -> AIToolExecutionSession? {
        switch (primary, secondary) {
        case (nil, nil):
            return nil
        case (let p?, nil):
            return p
        case (nil, let s?):
            return s
        case (let p?, let s?):
            let primaryNames = Set(p.tools.map(\.qualifiedName))
            let combinedTools = p.tools + s.tools.filter { !primaryNames.contains($0.qualifiedName) }
            return AIToolExecutionSession(
                maxRounds: max(p.maxRounds, s.maxRounds),
                tools: combinedTools,
                execute: { call in
                    if primaryNames.contains(call.qualifiedName) {
                        return await p.execute(call)
                    }
                    return await s.execute(call)
                },
                onStepStarted: p.onStepStarted ?? s.onStepStarted,
                onStepCompleted: p.onStepCompleted ?? s.onStepCompleted
            )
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
            var merged = step
            let existing = liveToolSteps[existingIdx]
            if merged.argumentsSummary.isEmpty {
                merged.argumentsSummary = existing.argumentsSummary
            }
            if merged.displayTitle.lowercased() == "tool", !existing.displayTitle.isEmpty {
                merged.displayTitle = existing.displayTitle
                merged.qualifiedName = existing.qualifiedName
            }
            liveToolSteps[existingIdx] = merged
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
        let displayContent = AISubagentDispatchParser.strippingSubagentBlocks(parsed.cleanText)
        if target.sessionId == Self.workflowBufferSentinelSessionId {
            if let aIdx = workflowMessages.firstIndex(where: { $0.id == target.assistantMsgId }) {
                workflowMessages[aIdx].content = parsed.cleanText
                workflowMessages[aIdx].reasoningContent = parsed.reasoning
                workflowMessages[aIdx].choices = parsed.choices
            }
            return
        }
        if let sIdx = sessions.firstIndex(where: { $0.id == target.sessionId }),
           let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == target.assistantMsgId }) {
            sessions[sIdx].messages[aIdx].content = displayContent
            sessions[sIdx].messages[aIdx].reasoningContent = parsed.reasoning
            sessions[sIdx].messages[aIdx].choices = parsed.choices
        }
        if let stepped = activePlaybookSteppedKey, stepped.generation == target.generation {
            steppedOutputs[stepped.key] = displayContent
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
        let trimmed = served.trimmingCharacters(in: .whitespacesAndNewlines)
        if sessionId == Self.workflowBufferSentinelSessionId {
            if let aIdx = workflowMessages.firstIndex(where: { $0.id == assistantMsgId }) {
                workflowMessages[aIdx].resolvedModel = trimmed.isEmpty ? nil : trimmed
                workflowMessages[aIdx].providerKind = provider
            }
            return
        }
        guard let sIdx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        guard let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) else { return }
        sessions[sIdx].messages[aIdx].resolvedModel = trimmed.isEmpty ? nil : trimmed
        sessions[sIdx].messages[aIdx].providerKind = provider
    }

    private func handleStreamingError(
        _ error: Error,
        forSession sessionId: String,
        assistantMsgId: UUID,
        provider: AIProviderKind? = nil,
        generation: Int
    ) {
        guard generation == streamGeneration else { return }
        liveRunningToolTitle = nil
        liveStatusText = nil
        if error is CancellationError {
            return
        }
        if case AIAssistantError.modelNotFound(_, let availableModels) = error,
           !availableModels.isEmpty {
            let targetProvider = provider ?? selectedProvider
            fetchedModels[targetProvider] = availableModels
            persistFetchedModels()
        }
        if let preservedVisual = lastAttemptedVisualContext {
            liveScreenContext = preservedVisual
            isScreenContextAttached = true
            lastAttemptedVisualContext = nil
        }
        let diagnosis = AINetworkDiagnosis.message(for: error)
        if let stepped = activePlaybookSteppedKey, stepped.generation == generation {
            steppedRunningRoleIds.remove(stepped.key)
            steppedOutputs[stepped.key] = diagnosis
            activePlaybookSteppedKey = nil
        }
        if sessionId == Self.workflowBufferSentinelSessionId {
            if let aIdx = workflowMessages.firstIndex(where: { $0.id == assistantMsgId }) {
                workflowMessages[aIdx].isError = true
                if workflowMessages[aIdx].content.isEmpty {
                    workflowMessages[aIdx].content = diagnosis
                } else {
                    workflowMessages[aIdx].content += "\n\n\(diagnosis)"
                }
            }
            return
        }
        if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
           let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) {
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
        hasExternalSelection: Bool = false,
        isSessionIncognito: Bool = false,
        didDispatchSubagentViaTool: Bool = false,
        streamedReturnText: String = "",
        generation: Int
    ) {
        // A cancelled turn still reaches here after the request that replaced
        // it has started; its completion must not clear the new one's state.
        guard generation == streamGeneration else { return }
        // The last chunk may still be waiting in the paint window; land it
        // before the turn closes or a fast final token never reaches the text.
        flushPendingStreamPaint()
        let rawTurnOutput = accumulatedStreamRaw.isEmpty ? streamedReturnText : accumulatedStreamRaw
        isStreaming = false
        liveRunningToolTitle = nil
        liveStatusText = nil
        liveToolSteps = []
        activeQuickAction = nil
        currentStreamingTask = nil
        if let stepped = activePlaybookSteppedKey, stepped.generation == generation {
            steppedRunningRoleIds.remove(stepped.key)
            let parsedFinal = AIThinkAndChoicesParser.parse(raw: rawTurnOutput)
            let cleanFinal = AISubagentDispatchParser.strippingSubagentBlocks(
                AIActionDraftParser.strippingActionBlock(from: parsedFinal.cleanText)
            )
            if !cleanFinal.isEmpty {
                steppedOutputs[stepped.key] = cleanFinal
            }
            activePlaybookSteppedKey = nil
        }

        let rolePolicy = AIRoleCapabilityPolicy.resolve(for: role, action: action)

        if sessionId == Self.workflowBufferSentinelSessionId {
            var wfCompletedWithError = false
            if let aIdx = workflowMessages.firstIndex(where: { $0.id == assistantMsgId }) {
                if !finalToolSteps.isEmpty {
                    workflowMessages[aIdx].toolSteps = finalToolSteps
                }
                wfCompletedWithError = workflowMessages[aIdx].isError
            }

            if !wfCompletedWithError,
               !hasExternalSelection,
               !isSessionIncognito,
               !isCurrentSessionIncognito,
               isLongTermMemoryEnabled,
               rolePolicy.participatesInScopedMemoryWrite,
               !userMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let receipt = memoryConsolidator.consolidateDeterministicTurn(
                    userMessage: userMessageText,
                    role: role,
                    action: action,
                    isLongTermMemoryEnabled: isLongTermMemoryEnabled,
                    hasUntrustedSelectionPassage: hasExternalSelection,
                    sourceSessionId: nil,
                    activeAppBundleId: activeAppBundleId
                ) {
                    if let aIdx = workflowMessages.firstIndex(where: { $0.id == assistantMsgId }) {
                        workflowMessages[aIdx].memoryReceipt = receipt
                    }
                    refreshMemorySnapshot()
                }
            }

            if let store = boundStore, store.activeDrawerPodId != "ai" {
                store.triggerAlert(id: "ai")
            }
            return
        }

        var completedAssistantText = ""
        var completedWithError = false

        if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }) {
            if let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) {
                if !finalToolSteps.isEmpty {
                    sessions[sIdx].messages[aIdx].toolSteps = finalToolSteps
                }
                completedWithError = sessions[sIdx].messages[aIdx].isError
                if !completedWithError && rolePolicy.allowsToolsAndActionDrafts {
                    let parseSource = rawTurnOutput.isEmpty
                        ? sessions[sIdx].messages[aIdx].content
                        : rawTurnOutput
                    let commands = AISubagentDispatchParser.extractAll(from: parseSource)
                    var dispatchedTitles: [String] = []
                    for command in commands {
                        switch command {
                        case .dispatch(let title, let prompt, let workingDirectory):
                            guard !didDispatchSubagentViaTool else { continue }
                            let job = subagentManager.enqueue(
                                title: title,
                                prompt: prompt,
                                workingDirectory: workingDirectory,
                                originSessionId: sessionId,
                                originRoleId: role?.id
                            )
                            dispatchedTitles.append(job.title)
                        case .cancel(let jobId):
                            _ = subagentManager.cancel(jobId: jobId)
                        }
                    }

                    let stripped = AISubagentDispatchParser.strippingSubagentBlocks(
                        sessions[sIdx].messages[aIdx].content
                    )
                    if stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let firstTitle = dispatchedTitles.first {
                        let fallbackHandoff = AITargetLanguage.isPrimarilyChinese(userMessageText)
                            ? "已将「\(firstTitle)」交给后台子任务处理，完成后会把结果发回这里。"
                            : "Dispatched \"\(firstTitle)\" to a background subagent — I'll post the result here when it finishes."
                        sessions[sIdx].messages[aIdx].content = fallbackHandoff
                    } else {
                        sessions[sIdx].messages[aIdx].content = stripped
                    }
                }
                completedAssistantText = sessions[sIdx].messages[aIdx].content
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

        let resolvedSessionIsIncognito = isSessionIncognito
            || (sessions.first(where: { $0.id == sessionId })?.isIncognito ?? false)
        let trimmedUserText = userMessageText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !completedWithError,
           !resolvedSessionIsIncognito,
           isLongTermMemoryEnabled,
           rolePolicy.participatesInScopedMemoryWrite,
           !trimmedUserText.isEmpty {
            recordCrystallizationForTurn(
                userMessage: userMessageText,
                sessionId: sessionId,
                turnId: assistantMsgId.uuidString
            )
            let mainSettings = settings ?? currentSettingsSnapshot
            let routedMemorySnapshot = resolvedSettingsSnapshot(for: .backgroundMemory)
            let useCLIBatchQueue = (rolePolicy.tier == .assistant && shouldUseCLIBatchMemoryConsolidation)

            if useCLIBatchQueue {
                if let receipt = memoryConsolidator.consolidateDeterministicTurn(
                    userMessage: userMessageText,
                    role: role,
                    action: action,
                    isLongTermMemoryEnabled: isLongTermMemoryEnabled,
                    hasUntrustedSelectionPassage: hasExternalSelection,
                    sourceSessionId: sessionId,
                    activeAppBundleId: activeAppBundleId
                ) {
                    if let sIdx = sessions.firstIndex(where: { $0.id == sessionId }),
                       let aIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == assistantMsgId }) {
                        sessions[sIdx].messages[aIdx].memoryReceipt = receipt
                        persistSession(sessions[sIdx])
                    }
                    refreshMemorySnapshot()
                } else if !completedAssistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pendingCLIBatchTurns.append((user: trimmedUserText, assistant: completedAssistantText))
                    if pendingCLIBatchTurns.count >= Self.cliBatchMinTurnThreshold {
                        scheduleCLIIdleBatchConsolidation(
                            sessionId: sessionId,
                            activeAppBundleId: activeAppBundleId
                        )
                    }
                }
            } else {
                let memorySettings = routedMemorySnapshot
                    ?? AISettingsSnapshot(provider: .localCLI, cli: mainSettings.cli)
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
                        settings: memorySettings,
                        fallbackSettings: nil,
                        hasUntrustedSelectionPassage: hasExternalSelection,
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
        }

        if let store = boundStore, store.activeDrawerPodId != "ai" {
            store.triggerAlert(id: "ai")
        }

        midStreamSwitchedFromProviderName = nil
        if !completedWithError {
            lastAttemptedVisualContext = nil
        }
        flushDeferredSubagentJobs()
        if !isStreaming && !queuedUserPrompts.isEmpty {
            let next = queuedUserPrompts.removeFirst()
            stagedAttachments = next.attachments
            activeSkill = next.activeSkill
            sendPrompt(
                next.prompt,
                quickAction: next.quickAction,
                role: next.role,
                includeHistory: next.includeHistory
            )
        }
    }

    public func stopStreaming() {
        streamGeneration &+= 1
        flushPendingStreamPaint()
        currentStreamingTask?.cancel()
        currentStreamingTask = nil
        isStreaming = false
        liveRunningToolTitle = nil
        liveStatusText = nil
        liveToolSteps = []
        activeQuickAction = nil
        midStreamSwitchedFromProviderName = nil
        if let stepped = activePlaybookSteppedKey {
            steppedRunningRoleIds.remove(stepped.key)
            activePlaybookSteppedKey = nil
        }
        flushDeferredSubagentJobs()
    }

    /// Re-runs the user prompt immediately preceding `assistantMessage` in the active timeline.
    public func retryAssistantMessage(_ assistantMessage: AIChatMessage) {
        guard !isStreaming else { return }
        guard let sessionIdx = sessions.firstIndex(where: { $0.id == activeSessionId }),
              let assistantIdx = sessions[sessionIdx].messages.firstIndex(where: { $0.id == assistantMessage.id }) else {
            return
        }
        guard let userIdx = sessions[sessionIdx].messages[..<assistantIdx].lastIndex(where: { $0.role == .user }) else {
            return
        }
        let priorUser = sessions[sessionIdx].messages[userIdx]
        let promptText = priorUser.content
        guard !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !priorUser.attachments.isEmpty else { return }

        // If retrying the latest assistant bubble, remove the failed/old turn so the
        // timeline replaces it cleanly instead of duplicating the user message.
        if assistantIdx == sessions[sessionIdx].messages.count - 1 {
            sessions[sessionIdx].messages.removeSubrange(userIdx...assistantIdx)
            persistSession(sessions[sessionIdx])
        }

        if !priorUser.attachments.isEmpty {
            stagedAttachments = priorUser.attachments
        }
        let targetRole = priorUser.roleId.flatMap { id in rolePresets.first(where: { $0.id == id }) }
        sendPrompt(promptText, role: targetRole, includeHistory: true, bypassFileCheck: true)
    }

    // MARK: - Stepped Chip Persistent Execution
    public func runSteppedTurn(role: AIRolePreset, input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let roleId = role.id
        let runID = UUID()
        steppedRunIds[roleId] = runID
        steppedInputs[roleId] = input
        steppedOutputs[roleId] = ""
        steppedRawStreams[roleId] = ""
        steppedRunningRoleIds.insert(roleId)
        steppedRunTasks[roleId]?.cancel()

        let rolePolicy = AIRoleCapabilityPolicy.resolve(for: role, action: nil)
        let now = Date()
        let (skillEnriched, _) = AIAssistantService.enrichPromptWithLocalSkills(
            trimmed,
            skills: skillConfig,
            allowedPaths: allowedFilePaths
        )
        var dynamicParts: [String] = []
        if rolePolicy.allowsToolsAndActionDrafts {
            dynamicParts.append(AIActionDraftParser.clockContextLine(now: now))
        }
        if isLongTermMemoryEnabled && !isCurrentSessionIncognito && rolePolicy.readsLongTermMemory {
            let allowedNS = rolePolicy.allowedReadNamespaces(roleId: role.id)
            let dynamicMem = memoryStore.dynamicRecallBlock(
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
            let ctx = workspaceContextSnapshot(now: now).promptBlock()
            if !ctx.isEmpty {
                dynamicParts.append(ctx)
            }
        }
        dynamicParts.append(skillEnriched)
        let enriched = dynamicParts.filter { !$0.isEmpty }.joined(separator: "\n\n")

        var systemPrompt = role.systemPrompt
        if role.id == "translate" {
            let effectiveTarget = translateTargetLanguage
            if effectiveTarget != .auto {
                let targetLangName = effectiveTarget.promptInstructionTargetName
                systemPrompt = """
                You are a professional translator. Translate the user's text into natural, fluent, idiomatic \(targetLangName).
                CRITICAL RULES:
                1. Your output MUST be in \(targetLangName) ONLY.
                2. Output ONLY the translation without any explanation, quotes, or conversational filler.
                """
            } else if AITargetLanguage.isPrimarilyChinese(trimmed) {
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
        if isLongTermMemoryEnabled && !isCurrentSessionIncognito && rolePolicy.readsLongTermMemory {
            let coreBlock = memoryStore.staticCoreProfileBlock()
            if !coreBlock.isEmpty {
                systemPrompt = [systemPrompt, coreBlock].filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
        }
        if rolePolicy.allowsToolsAndActionDrafts {
            let declaredActions = pluginAIBridge.allDeclaredActions()
            systemPrompt = [systemPrompt, AIActionDraftParser.staticInstructions(pluginActions: declaredActions)]
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
        }

        let userMsg = AIChatMessage(
            role: .user,
            content: enriched,
            timestamp: now,
            systemPromptOverride: systemPrompt,
            roleTitle: role.title,
            roleId: role.id
        )

        steppedRunTasks[roleId] = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.streamEphemeralTurn(
                    messages: [userMsg],
                    role: role,
                    systemPromptOverride: systemPrompt,
                    onChunk: { [weak self] chunk in
                        Task { @MainActor [weak self] in
                            guard let self, self.steppedRunIds[roleId] == runID else { return }
                            let raw = (self.steppedRawStreams[roleId] ?? "") + chunk
                            self.steppedRawStreams[roleId] = raw
                            self.steppedOutputs[roleId] = AIThinkAndChoicesParser.parse(raw: raw).cleanText
                        }
                    }
                )
            } catch {
                if !Task.isCancelled && self.steppedRunIds[roleId] == runID {
                    self.steppedOutputs[roleId] = AINetworkDiagnosis.message(for: error)
                }
            }
            guard self.steppedRunIds[roleId] == runID else { return }
            self.steppedRunningRoleIds.remove(roleId)
            self.steppedRunTasks[roleId] = nil
        }
    }

    public func stopSteppedTurn(roleId: String) {
        steppedRunTasks[roleId]?.cancel()
        steppedRunTasks[roleId] = nil
        steppedRunIds[roleId] = UUID()
        steppedRunningRoleIds.remove(roleId)
    }

    public func resetSteppedTurn(roleId: String) {
        stopSteppedTurn(roleId: roleId)
        steppedInputs[roleId] = ""
        steppedOutputs[roleId] = ""
        steppedRawStreams[roleId] = ""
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
        target: AIDropZoneTarget = .timelineComposer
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

    /// Stages a cross-pod handoff payload into the active composer or workbench without auto-sending.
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
        let dropTarget: AIDropZoneTarget = AIRoleCapabilityPolicy.resolve(for: selectedRole).tier == .transform
            ? .workbenchSource
            : .timelineComposer
        stageDrop(text: resolvedText, attachments: attachments, target: dropTarget)
        return true
    }

    private func stageDrop(text: String, attachments: [AIAttachmentItem], target: AIDropZoneTarget) {
        switch target {
        case .workbenchSource:
            self.stopStreaming()
            workflowMessages.removeAll()
            workflowViewingStepIndex = nil
            discardStagedAttachmentFiles(self.stagedAttachments)
            let accepted = Array(attachments.prefix(AIAttachmentBudget.maxAttachments))
            discardStagedAttachmentFiles(Array(attachments.dropFirst(accepted.count)))
            self.stagedAttachments = accepted
            self.currentInputText = text
            self.stagedDropText = text
            self.isEditingSource = false
            self.isRefiningOutput = false

        case .timelineComposer:
            if sessions.isEmpty || !sessions.contains(where: { $0.id == activeSessionId }) {
                createNewSession()
            }
            let deduplicated = attachments.filter { candidate in
                guard let path = candidate.filePath else { return true }
                return !self.stagedAttachments.contains(where: { $0.filePath == path })
            }
            let budgetSlots = max(AIAttachmentBudget.maxAttachments - self.stagedAttachments.count, 0)
            let accepted = Array(deduplicated.prefix(budgetSlots))
            discardStagedAttachmentFiles(Array(deduplicated.dropFirst(accepted.count)))
            self.stagedAttachments.append(contentsOf: accepted)

            let existing = self.currentInputText.trimmingCharacters(in: .whitespacesAndNewlines)
            self.currentInputText = existing.isEmpty ? text : "\(self.currentInputText) \(text)"
            self.stagedDropText = self.currentInputText
            self.isEditingSource = false
            self.isRefiningOutput = false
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
    /// Providers load on a background queue, so staging is funneled back through `stageDrop`.
    @discardableResult
    public func handleDroppedProviders(
        _ providers: [NSItemProvider],
        target: AIDropZoneTarget = .timelineComposer,
        onStaged: (@MainActor () -> Void)? = nil
    ) -> Bool {
        var handled = false

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
                    guard let fileURL = Self.resolveFileURL(from: item) else { return }
                    let filePath = fileURL.standardizedFileURL.path
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let attachment = AIAssistantService.shared.makeAttachment(from: fileURL)
                        self.allowPath(filePath)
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
            if message.isChapterBoundary {
                md += "---\n\n*New Topic (\(dateFormatter.string(from: message.timestamp)))*\n\n---\n\n"
                continue
            }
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

    // MARK: - Calm Edge Rituals (Wave 3)

    public func evaluateRituals(
        store: PurahWorkspaceStore?,
        now: Date = Date(),
        calendar: Calendar = .current,
        triggerRailGlowIfClosed: Bool = false
    ) {
        guard isCalmRitualsEnabled else {
            activeRitualBrief = nil
            return
        }

        let resolvedStore = store ?? boundStore
        if let resolvedStore {
            lastRitualStore = resolvedStore
        }
        let events: [CalendarEventItem] = resolvedStore?._calendarEvents
            ?? (PluginRegistry.shared.plugin(for: "calendar") as? CalendarPlugin)?.state.events
            ?? []
        let todos: [TodoItem] = resolvedStore?._todos
            ?? (PluginRegistry.shared.plugin(for: "todo") as? TodoPlugin)?.state.todos
            ?? []

        let todayTurns = countUserTurns(onSameDayAs: now, calendar: calendar)
        let candidates = gatherResonanceCandidates()
        let previousId = activeRitualBrief?.id

        let brief = AIRitualBriefService.evaluate(
            now: now,
            calendar: calendar,
            events: events,
            todos: todos,
            memories: personalMemories,
            resonanceCandidates: candidates,
            todayTurnCount: todayTurns,
            dismissedIds: Set(dismissedRitualIdOrder)
        )
        activeRitualBrief = brief

        if let brief,
           brief.id != previousId,
           triggerRailGlowIfClosed,
           let targetStore = resolvedStore,
           !targetStore.isQuietNow(at: now),
           targetStore.activeDrawerPodId != "ai",
           !targetStore.isItemPinned(id: "ai") {
            targetStore.triggerAlert(id: "ai")
        }
    }

    public func dismissActiveRitual(store: PurahWorkspaceStore? = nil) {
        guard let brief = activeRitualBrief else { return }
        dismissedRitualIdOrder.removeAll { $0 == brief.id }
        dismissedRitualIdOrder.append(brief.id)
        if dismissedRitualIdOrder.count > 60 {
            dismissedRitualIdOrder.removeFirst(dismissedRitualIdOrder.count - 60)
        }
        storage.setCodable(dismissedRitualIdOrder, forKey: "dismissedRitualIds")
        activeRitualBrief = nil
        (store ?? boundStore ?? lastRitualStore)?.clearPluginAlert(id: "ai")
    }

    public func openActiveRitualInThread(store: PurahWorkspaceStore?) {
        guard let brief = activeRitualBrief else { return }
        let prompt = brief.synthesisPrompt
        dismissActiveRitual()
        if selectedRole.isTransform {
            if rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
                selectedRoleId = AIQuickActionType.ask.id
            } else if let firstAssistant = rolePresets.first(where: { !$0.isTransform }) {
                selectedRoleId = firstAssistant.id
            }
        }
        sendPrompt(prompt, role: selectedRole, includeHistory: true)
        if let resolvedStore = store ?? boundStore, resolvedStore.activeDrawerPodId != "ai" {
            resolvedStore.activateDrawer(podId: "ai")
        }
    }

    public func saveActiveRitualToNotes(store: PurahWorkspaceStore?) {
        guard let brief = activeRitualBrief else { return }
        if let notesPlugin = resolveBuiltInPlugin("notes", as: QuickNotesPlugin.self) {
            _ = notesPlugin.state.createNote(
                title: "\(brief.title) · \(brief.subtitle)",
                content: brief.markdownNoteBody
            )
        }
        let resolvedStore = store ?? boundStore
        let toastText = "ai.ritual.savedToNotesToast".localized
        if let onToast = resolvedStore?.onToast {
            onToast(toastText, "note.text")
        } else {
            resolvedStore?.onCapacityWarningToast?(toastText)
        }
        dismissActiveRitual()
    }

    private func countUserTurns(onSameDayAs now: Date, calendar: Calendar) -> Int {
        var count = 0
        for session in sessions {
            let messages: [AIChatMessage]
            if !session.messages.isEmpty {
                messages = session.messages
            } else if calendar.isDate(session.updatedAt, inSameDayAs: now) {
                messages = transcriptStore.loadMessages(sessionId: session.id) ?? []
            } else {
                continue
            }
            for msg in messages where !msg.isChapterBoundary && msg.role == .user {
                if calendar.isDate(msg.timestamp, inSameDayAs: now) {
                    count += 1
                }
            }
        }
        return count
    }

    // MARK: - Zero-Prompt Drop & Paste Triage (Wave 3)

    public var hasOnlyAutoAttachmentPlaceholdersInInput: Bool {
        var remaining = currentInputText
        for attachment in stagedAttachments {
            let lastComponent = (attachment.name as NSString).lastPathComponent
            let tokensToStrip = [
                "[\(lastComponent)]",
                "[\(attachment.name)]",
                attachment.filePath ?? "",
                attachment.name
            ]
            for token in tokensToStrip where !token.isEmpty {
                remaining = remaining.replacingOccurrences(of: token, with: "")
            }
        }
        return remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func removeAttachment(id: UUID) {
        stagedAttachments.removeAll { $0.id == id }
    }

    public func clearAttachments() {
        discardStagedAttachmentFiles(stagedAttachments)
        stagedAttachments.removeAll()
    }

    public func seedAttachmentOCR(_ text: String, for attachmentId: UUID, now: Date = Date()) {
        attachmentOCRCache[attachmentId] = text
        refreshDropTriage(runOCR: false, now: now)
    }

    public func refreshDropTriage(
        runOCR: Bool = !PurahPluginFileStorage.isRunningTests,
        now: Date = Date()
    ) {
        let activeIds = Set(stagedAttachments.map(\.id))
        attachmentOCRCache = attachmentOCRCache.filter { activeIds.contains($0.key) }

        guard !stagedAttachments.isEmpty else {
            triageOCRTask?.cancel()
            triageOCRTask = nil
            triageSuggestions = []
            return
        }

        let initial = AIDropTriageClassifier.classify(
            attachments: stagedAttachments,
            ocrSnippets: attachmentOCRCache,
            now: now
        )
        triageSuggestions = initial.suggestions

        guard runOCR else { return }

        let pendingImages: [(id: UUID, path: String)] = stagedAttachments.compactMap { att in
            guard att.kind == .image,
                  let path = att.filePath,
                  !path.isEmpty,
                  attachmentOCRCache[att.id] == nil else {
                return nil
            }
            return (att.id, path)
        }
        guard !pendingImages.isEmpty else { return }

        triageOCRTask?.cancel()
        let service = aiService
        triageOCRTask = Task { @MainActor [weak self] in
            var extracted: [UUID: String] = [:]
            for target in pendingImages {
                if Task.isCancelled { return }
                let ocrText = await Task.detached(priority: .utility) {
                    service.recognizeTextFromFile(atPath: target.path, maxChars: 2_000)
                }.value
                if Task.isCancelled { return }
                if let ocrText, !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    extracted[target.id] = ocrText
                }
            }
            guard let self, !Task.isCancelled, !extracted.isEmpty else { return }
            let currentIds = Set(self.stagedAttachments.map(\.id))
            var updatedAny = false
            for (id, text) in extracted where currentIds.contains(id) {
                self.attachmentOCRCache[id] = text
                updatedAny = true
            }
            guard updatedAny else { return }
            let upgraded = AIDropTriageClassifier.classify(
                attachments: self.stagedAttachments,
                ocrSnippets: self.attachmentOCRCache,
                now: now
            )
            self.triageSuggestions = upgraded.suggestions
        }
    }

    public func executeTriageSuggestion(
        _ suggestion: AIDropTriageSuggestion,
        store: PurahWorkspaceStore? = nil
    ) {
        let resolvedStore = store ?? boundStore
        switch suggestion.effect {
        case .stashToShelf:
            guard !stagedAttachments.isEmpty else { return }
            let count = stagedAttachments.count
            let urls = stagedAttachments.compactMap { att -> URL? in
                guard let path = att.filePath, !path.isEmpty else { return nil }
                return URL(fileURLWithPath: path)
            }
            if let shelfPlugin = resolveBuiltInPlugin("shelf", as: DropShelfPlugin.self), !urls.isEmpty {
                _ = shelfPlugin.state.ingest(urls: urls, mode: .link)
                resolvedStore?._shelfFiles = shelfPlugin.state.files
            }
            if hasOnlyAutoAttachmentPlaceholdersInInput {
                currentInputText = ""
                stagedDropText = nil
            }
            stagedAttachments.removeAll()
            let toastMsg = String(format: "ai.triage.stashedToast".localized, count)
            if let onToast = resolvedStore?.onToast {
                onToast(toastMsg, "tray.and.arrow.down.fill")
            } else {
                resolvedStore?.onCapacityWarningToast?(toastMsg)
            }

        case .sendPrompt(let prompt):
            if hasOnlyAutoAttachmentPlaceholdersInInput {
                currentInputText = ""
                stagedDropText = nil
            }
            if selectedRole.isTransform {
                if rolePresets.contains(where: { $0.id == AIQuickActionType.ask.id }) {
                    selectedRoleId = AIQuickActionType.ask.id
                } else if let firstAssistant = rolePresets.first(where: { !$0.isTransform }) {
                    selectedRoleId = firstAssistant.id
                }
            }
            sendPrompt(prompt, role: selectedRole, includeHistory: true)
        }
    }

    // MARK: - Living Artifacts & Co-Edited Notes (Wave 4)

    public func resolveNotesPlugin() -> QuickNotesPlugin? {
        resolveBuiltInPlugin("notes", as: QuickNotesPlugin.self)
    }

    public func currentPinnedLivingNote() -> NoteDocument? {
        guard let noteId = activeSession?.pinnedNoteId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !noteId.isEmpty,
              let notesPlugin = resolveNotesPlugin() else {
            return nil
        }
        return notesPlugin.state.documents.first(where: { $0.id == noteId })
    }

    public func bindSessionToLivingNote(noteId: String?) {
        let normalized = noteId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedId = (normalized?.isEmpty == false) ? normalized : nil
        guard let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) ?? (sessions.isEmpty ? nil : 0) else {
            return
        }
        sessions[idx].pinnedNoteId = resolvedId
        sessions[idx].updatedAt = Date()
        persistSession(sessions[idx])
    }

    @discardableResult
    public func pinTurnAsLivingNote(
        content: String,
        suggestedTitle: String? = nil,
        store: PurahWorkspaceStore? = nil
    ) -> NoteDocument? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let notesPlugin = resolveNotesPlugin() else {
            return nil
        }
        let resolvedStore = store ?? boundStore
        let sessionIdx = sessions.firstIndex(where: { $0.id == activeSessionId }) ?? (sessions.isEmpty ? nil : 0)

        if let existing = currentPinnedLivingNote() {
            notesPlugin.state.updateNoteContent(id: existing.id, content: trimmed)
            notesPlugin.state.selectedNoteId = existing.id
            notesPlugin.state.save()
            let updated = notesPlugin.state.documents.first(where: { $0.id == existing.id }) ?? existing
            let toastMsg = "ai.livingNote.updatedToast".localized
            if let onToast = resolvedStore?.onToast {
                onToast(toastMsg, "pin.fill")
            } else {
                resolvedStore?.onCapacityWarningToast?(toastMsg)
            }
            return updated
        }

        let created = notesPlugin.state.createNote(title: suggestedTitle, content: trimmed)
        if let sessionIdx {
            sessions[sessionIdx].pinnedNoteId = created.id
            sessions[sessionIdx].updatedAt = Date()
            persistSession(sessions[sessionIdx])
        }
        let toastMsg = "ai.livingNote.pinnedToast".localized
        if let onToast = resolvedStore?.onToast {
            onToast(toastMsg, "pin.fill")
        } else {
            resolvedStore?.onCapacityWarningToast?(toastMsg)
        }
        return created
    }

    public func originalNoteContent(for draft: AIActionDraft) -> String? {
        guard draft.kind == .noteUpdate, let notesPlugin = resolveNotesPlugin() else {
            return nil
        }
        if let targetId = draft.targetId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !targetId.isEmpty,
           let doc = notesPlugin.state.documents.first(where: { $0.id == targetId }) {
            return doc.content
        }
        if let pinned = currentPinnedLivingNote() {
            return pinned.content
        }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty,
           let doc = notesPlugin.state.documents.first(where: {
               $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame
           }) ?? notesPlugin.state.documents.first(where: {
               $0.title.localizedCaseInsensitiveContains(title)
           }) {
            return doc.content
        }
        return nil
    }

    // MARK: - Composite Action Plans & Batch Execution (Wave 4)

    /// Safety invariant for batch `"Run All"`: `.shell` drafts and any `.pluginAction`
    /// flagged destructive by `AIDestructiveActionPolicy` are always excluded from
    /// batch execution so they require deliberate individual confirmation.
    public func isSafeForBatchExecution(_ draft: AIActionDraft) -> Bool {
        switch draft.kind {
        case .shell:
            return false
        case .pluginAction:
            let podId = (draft.podId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let actionId = (draft.actionId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let toolName = "\(podId).\(actionId)"
            let commandParam = draft.parameters["command"] ?? draft.parameters["cmd"]
            let pathParam = draft.parameters["path"] ?? draft.parameters["filePath"] ?? draft.parameters["targetPath"]

            if let commandParam, !commandParam.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let shellEval = AIDestructiveActionPolicy.evaluate(toolName: "bash", command: commandParam, path: pathParam)
                if shellEval.isDestructive {
                    return false
                }
            }
            let eval = AIDestructiveActionPolicy.evaluate(toolName: toolName, command: commandParam, path: pathParam)
            if eval.isDestructive {
                return false
            }
            if let policyEval = AIDestructiveActionPolicy.requiresApproval(
                toolName: toolName,
                command: commandParam,
                path: pathParam,
                mode: executionPermissionMode
            ), policyEval.isDestructive {
                return false
            }
            return true
        case .event, .task, .note, .noteUpdate, .clipboard:
            return true
        }
    }

    public struct ActionDraftOutcome: Sendable, Equatable {
        public let error: String?
        public let toastMessage: String?
        public let toastIcon: String?
        public let isDeferredAsync: Bool

        public init(
            error: String? = nil,
            toastMessage: String? = nil,
            toastIcon: String? = nil,
            isDeferredAsync: Bool = false
        ) {
            self.error = error
            self.toastMessage = toastMessage
            self.toastIcon = toastIcon
            self.isDeferredAsync = isDeferredAsync
        }
    }

    public struct ActionPlanBatchResult: Sendable, Equatable {
        public let executedCount: Int
        public let skippedIndices: [Int]
        public let errors: [Int: String]
    }

    public func executeActionDraft(
        _ draft: AIActionDraft,
        container: String?,
        messageID: UUID,
        draftIndex: Int = 0,
        totalCount: Int = 1,
        store: PurahWorkspaceStore? = nil,
        calendarService: SystemCalendarSyncService = .shared,
        remindersService: SystemRemindersSyncService = .shared,
        pasteboard: NSPasteboard = .general
    ) -> ActionDraftOutcome {
        let resolvedStore = store ?? boundStore
        var successToast = "ai.draft.saved".localized
        var successIcon = "checkmark.circle.fill"

        do {
            switch draft.kind {
            case .event:
                guard let start = draft.start else {
                    return ActionDraftOutcome(error: AIActionWriteError.noWritableContainer(nil).localizedDescription)
                }
                try calendarService.createEvent(
                    title: draft.title,
                    start: start,
                    end: draft.resolvedEnd,
                    allDay: draft.allDay,
                    notes: draft.notes,
                    calendarTitle: container
                )
            case .task:
                try remindersService.createReminder(
                    title: draft.title,
                    dueDate: draft.start,
                    notes: draft.notes,
                    listTitle: container
                )
            case .note:
                guard let notesPlugin = resolveNotesPlugin() else {
                    return ActionDraftOutcome(error: "ai.draft.error.notesUnavailable".localized)
                }
                _ = notesPlugin.state.createNote(
                    title: draft.title,
                    content: draft.notes ?? ""
                )
            case .noteUpdate:
                guard let notesPlugin = resolveNotesPlugin() else {
                    return ActionDraftOutcome(error: "ai.draft.error.notesUnavailable".localized)
                }
                let newBody = draft.notes ?? ""
                let docs = notesPlugin.state.documents
                let targetDoc: NoteDocument? = {
                    if let targetId = draft.targetId?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !targetId.isEmpty,
                       let byId = docs.first(where: { $0.id == targetId }) {
                        return byId
                    }
                    if let pinned = currentPinnedLivingNote() {
                        return pinned
                    }
                    let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty {
                        return docs.first(where: {
                            $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame
                        }) ?? docs.first(where: {
                            $0.title.localizedCaseInsensitiveContains(title)
                        })
                    }
                    return nil
                }()
                guard let doc = targetDoc else {
                    return ActionDraftOutcome(error: "ai.draft.error.noteNotFound".localized)
                }
                notesPlugin.state.updateNoteContent(id: doc.id, content: newBody)
                notesPlugin.state.save()
                successToast = "ai.draft.updatedToast".localized
                successIcon = "pin.fill"
            case .clipboard:
                let payload = (draft.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? draft.notes!
                    : draft.title
                pasteboard.clearContents()
                pasteboard.setString(payload, forType: .string)
                successToast = "ai.toast.copied".localized
            case .shell:
                let cmd = (draft.command ?? draft.notes ?? draft.title).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cmd.isEmpty else {
                    return ActionDraftOutcome(error: "ai.draft.error.pluginActionFailed".localized)
                }
                let draftKey = Self.actionDraftKey(messageId: messageID, index: draftIndex)
                guard !runningActionDraftKeys.contains(draftKey) else {
                    return ActionDraftOutcome(isDeferredAsync: true)
                }
                runningActionDraftKeys.insert(draftKey)
                let capturedDraft = draft
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.runningActionDraftKeys.remove(draftKey) }
                    let evaluation = AIDestructiveActionPolicy.requiresApproval(
                        toolName: "bash",
                        command: cmd,
                        mode: self.executionPermissionMode
                    )
                    if let eval = evaluation {
                        let decision = await AIPermissionBridge.shared.requestInProcessApproval(
                            toolName: "shell_draft",
                            commandPreview: cmd,
                            context: eval.reason,
                            isDestructive: eval.isDestructive,
                            sessionApprovalKey: eval.approvalKey,
                            sourceLabel: capturedDraft.title
                        )
                        if decision == .deny {
                            self.emitToast("ai.permission.denied".localized, icon: "xmark.shield", store: resolvedStore)
                            return
                        }
                        if decision == .alwaysAllow {
                            AIPermissionBridge.shared.approveForSession(eval.approvalKey)
                        }
                    }
                    let outcome = await AIToolOrchestrator.executeShellDraft(command: cmd)
                    let summary = outcome.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    if outcome.succeeded {
                        self.emitToast(
                            summary.isEmpty ? "ai.draft.done".localized : String(summary.prefix(80)),
                            icon: "terminal",
                            store: resolvedStore
                        )
                        self.markActionDraftSaved(messageId: messageID, index: draftIndex, totalCount: totalCount)
                    } else {
                        self.emitToast(
                            summary.isEmpty ? "ai.draft.error.pluginActionFailed".localized : String(summary.prefix(80)),
                            icon: "exclamationmark.triangle.fill",
                            store: resolvedStore
                        )
                    }
                }
                return ActionDraftOutcome(isDeferredAsync: true)
            case .pluginAction:
                guard let podId = draft.podId, let actionId = draft.actionId,
                      let effectiveStore = resolvedStore else {
                    return ActionDraftOutcome(error: AIActionDraftParser.Failure.missingPluginActionTarget.localizedDescription)
                }
                let result = pluginAIBridge.executeAction(
                    podId: podId,
                    actionId: actionId,
                    parameters: draft.parameters,
                    store: effectiveStore
                )
                guard result.succeeded else {
                    return ActionDraftOutcome(
                        error: result.message.isEmpty ? "ai.draft.error.pluginActionFailed".localized : result.message
                    )
                }
                successToast = result.message.isEmpty ? "ai.draft.done".localized : result.message
            }
        } catch {
            return ActionDraftOutcome(error: error.localizedDescription)
        }

        markActionDraftSaved(messageId: messageID, index: draftIndex, totalCount: totalCount)
        return ActionDraftOutcome(error: nil, toastMessage: successToast, toastIcon: successIcon)
    }

    @discardableResult
    public func executeActionPlan(
        drafts: [AIActionDraft],
        messageID: UUID,
        store: PurahWorkspaceStore? = nil,
        calendarService: SystemCalendarSyncService = .shared,
        remindersService: SystemRemindersSyncService = .shared,
        pasteboard: NSPasteboard = .general
    ) -> ActionPlanBatchResult {
        let resolvedStore = store ?? boundStore
        var executedCount = 0
        var skippedIndices: [Int] = []
        var errors: [Int: String] = [:]

        for (index, draft) in drafts.enumerated() {
            if isActionDraftSaved(messageId: messageID, index: index, totalCount: drafts.count) {
                continue
            }
            guard isSafeForBatchExecution(draft) else {
                skippedIndices.append(index)
                continue
            }
            let outcome = executeActionDraft(
                draft,
                container: draft.container,
                messageID: messageID,
                draftIndex: index,
                totalCount: drafts.count,
                store: resolvedStore,
                calendarService: calendarService,
                remindersService: remindersService,
                pasteboard: pasteboard
            )
            if let error = outcome.error {
                errors[index] = error
            } else if !outcome.isDeferredAsync {
                executedCount += 1
            }
        }

        if executedCount > 0 {
            let summaryToast = String(format: "ai.plan.completedToast".localized, executedCount)
            emitToast(summaryToast, icon: "checkmark.circle.fill", store: resolvedStore)
        } else if let firstError = errors.values.first {
            emitToast(firstError, icon: "exclamationmark.triangle.fill", store: resolvedStore)
        }

        return ActionPlanBatchResult(
            executedCount: executedCount,
            skippedIndices: skippedIndices,
            errors: errors
        )
    }

    private func emitToast(_ message: String, icon: String?, store: PurahWorkspaceStore?) {
        let target = store ?? boundStore
        if let onToast = target?.onToast {
            onToast(message, icon)
        } else {
            target?.onCapacityWarningToast?(message)
        }
    }
}
