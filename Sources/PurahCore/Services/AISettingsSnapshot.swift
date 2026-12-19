// Sources/PurahCore/Services/AISettingsSnapshot.swift
import Foundation

/// Loads, migrates, and selects named HTTP AI provider profiles (`[AIHTTPProviderProfile]`)
/// with 100% backward compatibility with the legacy single OpenAI-compatible and Anthropic keys.
public enum AIHTTPProviderProfileStore {
    public static let profilesKey = "httpProviderProfiles"
    public static let activeOpenAIProfileIdKey = "activeOpenAIProfileId"
    public static let activeAnthropicProfileIdKey = "activeAnthropicProfileId"

    /// Returns stored profiles, or seamlessly synthesizes default OpenAI & Anthropic
    /// profiles from legacy single-provider settings when migrating an existing install.
    @MainActor
    public static func loadProfiles(from storage: any PurahPluginStorage) -> [AIHTTPProviderProfile] {
        if let stored = storage.codable(forKey: profilesKey, as: [AIHTTPProviderProfile].self),
           !stored.isEmpty {
            var profiles = stored
            if !profiles.contains(where: { $0.protocolKind == .openAICompatible }) {
                profiles.insert(migratedDefaultOpenAI(from: storage), at: 0)
            }
            if !profiles.contains(where: { $0.protocolKind == .anthropic }) {
                profiles.append(migratedDefaultAnthropic(from: storage))
            }
            return profiles
        }
        return [
            migratedDefaultOpenAI(from: storage),
            migratedDefaultAnthropic(from: storage)
        ]
    }

    /// Returns stored profiles ONLY if the multi-profile key has already been written.
    /// Useful when legacy single-key callers (e.g. `FakeStorage` tests) have never migrated.
    @MainActor
    public static func storedProfilesIfPresent(in storage: any PurahPluginStorage) -> [AIHTTPProviderProfile]? {
        guard let stored = storage.codable(forKey: profilesKey, as: [AIHTTPProviderProfile].self),
              !stored.isEmpty else {
            return nil
        }
        return stored
    }

    @MainActor
    public static func saveProfiles(_ profiles: [AIHTTPProviderProfile], to storage: any PurahPluginStorage) {
        storage.setCodable(profiles, forKey: profilesKey)
    }

    @MainActor
    public static func activeProfileId(
        for protocolKind: AIHTTPProviderProtocol,
        in storage: any PurahPluginStorage
    ) -> String? {
        let key = protocolKind == .openAICompatible ? activeOpenAIProfileIdKey : activeAnthropicProfileIdKey
        let raw = storage.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    @MainActor
    public static func setActiveProfileId(
        _ id: String,
        for protocolKind: AIHTTPProviderProtocol,
        in storage: any PurahPluginStorage
    ) {
        let key = protocolKind == .openAICompatible ? activeOpenAIProfileIdKey : activeAnthropicProfileIdKey
        storage.set(id, forKey: key)
    }

    @MainActor
    public static func activeProfile(
        for protocolKind: AIHTTPProviderProtocol,
        in profiles: [AIHTTPProviderProfile],
        selectedId: String?
    ) -> AIHTTPProviderProfile? {
        let matching = profiles.filter { $0.protocolKind == protocolKind }
        if let selectedId, let chosen = matching.first(where: { $0.id == selectedId }) {
            return chosen
        }
        return matching.first
    }

    @MainActor
    private static func migratedDefaultOpenAI(from storage: any PurahPluginStorage) -> AIHTTPProviderProfile {
        let baseURL = storage.string(forKey: "openAIBaseURL") ?? "https://api.openai.com/v1"
        let model = storage.string(forKey: "openAIModel") ?? "gpt-4o-mini"
        return AIHTTPProviderProfile.defaultOpenAI(baseURL: baseURL, model: model)
    }

    @MainActor
    private static func migratedDefaultAnthropic(from storage: any PurahPluginStorage) -> AIHTTPProviderProfile {
        let baseURL = storage.string(forKey: "anthropicBaseURL") ?? "https://api.anthropic.com/v1"
        let model = storage.string(forKey: "anthropicModel") ?? "claude-3-7-sonnet-latest"
        return AIHTTPProviderProfile.defaultAnthropic(baseURL: baseURL, model: model)
    }
}

/// The AI Assistant's settings, read once, in one place.
///
/// `??`, the script drafter and the drawer all have to agree about which
/// provider is in use and where its credentials live. Three copies of that
/// switch would eventually disagree, and the symptom — "the drawer says
/// Claude, the terminal answers as OpenAI" — is invisible until it costs
/// someone an API bill.
public struct AISettingsSnapshot: Sendable, Equatable {
    public let provider: AIProviderKind
    public let cli: AICLIExecutable
    public let customCLIPath: String?
    public let customCLIArguments: String?
    public let customCLIArgumentsAreInferred: Bool
    public let discoveredCLIContract: CLIDiscoveredContract?
    public let apiKey: String?
    public let endpoint: String?
    public let model: String?
    public let maxTokens: Int?
    public let profileId: String?
    public let profileName: String?
    public let executionPermissionMode: AIExecutionPermissionMode

    public init(
        provider: AIProviderKind,
        cli: AICLIExecutable,
        customCLIPath: String? = nil,
        customCLIArguments: String? = nil,
        customCLIArgumentsAreInferred: Bool = false,
        discoveredCLIContract: CLIDiscoveredContract? = nil,
        apiKey: String? = nil,
        endpoint: String? = nil,
        model: String? = nil,
        maxTokens: Int? = nil,
        profileId: String? = nil,
        profileName: String? = nil,
        executionPermissionMode: AIExecutionPermissionMode = .smartAuto
    ) {
        self.provider = provider
        self.cli = cli
        self.customCLIPath = customCLIPath
        self.customCLIArguments = customCLIArguments
        self.customCLIArgumentsAreInferred = customCLIArgumentsAreInferred
        self.discoveredCLIContract = discoveredCLIContract
        self.apiKey = apiKey
        self.endpoint = endpoint
        self.model = model
        self.maxTokens = maxTokens
        self.profileId = profileId
        self.profileName = profileName
        self.executionPermissionMode = executionPermissionMode
    }

    /// Single provider-to-(apiKey, endpoint, model, maxTokens) routing table shared by
    /// disk snapshots (`load`), `AIAssistantPluginState`, `AIAssistantPlugin`,
    /// and stepped drawer turns.
    public static func resolve(
        provider: AIProviderKind,
        cli: AICLIExecutable,
        customCLIPath: String? = nil,
        customCLIArguments: String? = nil,
        customCLIArgumentsAreInferred: Bool = false,
        discoveredCLIContract: CLIDiscoveredContract? = nil,
        openAIAPIKey: String? = nil,
        anthropicAPIKey: String? = nil,
        openAIBaseURL: String? = nil,
        anthropicBaseURL: String? = nil,
        ollamaBaseURL: String? = nil,
        openAIModel: String? = nil,
        anthropicModel: String? = nil,
        ollamaModel: String? = nil,
        cliModel: String? = nil,
        maxTokens: Int? = nil,
        profileId: String? = nil,
        profileName: String? = nil,
        executionPermissionMode: AIExecutionPermissionMode = .smartAuto
    ) -> AISettingsSnapshot {
        let apiKey: String? = {
            switch provider {
            case .httpOpenAI: return openAIAPIKey
            case .httpAnthropic: return anthropicAPIKey
            default: return nil
            }
        }()
        let endpoint: String? = {
            switch provider {
            case .httpOpenAI: return openAIBaseURL
            case .httpAnthropic:
                let trimmed = anthropicBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (trimmed?.isEmpty == false) ? trimmed : nil
            case .httpOllama: return ollamaBaseURL
            default: return nil
            }
        }()
        let model: String? = {
            switch provider {
            case .httpOpenAI: return openAIModel
            case .httpAnthropic: return anthropicModel
            case .httpOllama: return ollamaModel
            case .localCLI:
                let trimmed = cliModel?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (trimmed?.isEmpty == false) ? trimmed : nil
            default: return nil
            }
        }()
        let resolvedMaxTokens: Int? = {
            switch provider {
            case .httpOpenAI, .httpAnthropic: return maxTokens
            default: return nil
            }
        }()
        let resolvedProfileId: String? = {
            switch provider {
            case .httpOpenAI, .httpAnthropic: return profileId
            default: return nil
            }
        }()
        let resolvedProfileName: String? = {
            switch provider {
            case .httpOpenAI, .httpAnthropic: return profileName
            default: return nil
            }
        }()

        return AISettingsSnapshot(
            provider: provider,
            cli: cli,
            customCLIPath: customCLIPath,
            customCLIArguments: customCLIArguments,
            customCLIArgumentsAreInferred: customCLIArgumentsAreInferred,
            discoveredCLIContract: discoveredCLIContract,
            apiKey: apiKey,
            endpoint: endpoint,
            model: model,
            maxTokens: resolvedMaxTokens,
            profileId: resolvedProfileId,
            profileName: resolvedProfileName,
            executionPermissionMode: executionPermissionMode
        )
    }

    @MainActor
    public static func load(
        storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "ai"),
        secretStore: any SecretStore = FileSecretStore()
    ) -> AISettingsSnapshot {
        let provider = AIProviderKind(rawValue: storage.string(forKey: "selectedProvider") ?? "")
            ?? .appleIntelligence
        let cli = AICLIExecutable.resolved(fromStored: storage.string(forKey: "selectedCLI"))
        let harness = CLIHarnessStore.harness(for: cli, in: storage)
        let executionPermissionMode = AIExecutionPermissionMode(
            rawValue: storage.string(forKey: "executionPermissionMode") ?? ""
        ) ?? .smartAuto

        if let profiles = AIHTTPProviderProfileStore.storedProfilesIfPresent(in: storage) {
            if provider == .httpOpenAI,
               let active = AIHTTPProviderProfileStore.activeProfile(
                for: .openAICompatible,
                in: profiles,
                selectedId: AIHTTPProviderProfileStore.activeProfileId(for: .openAICompatible, in: storage)
               ) {
                return resolve(
                    provider: provider,
                    cli: cli,
                    customCLIPath: harness.path,
                    customCLIArguments: harness.arguments,
                    customCLIArgumentsAreInferred: harness.argumentsAreInferred,
                    discoveredCLIContract: harness.discoveredContract,
                    openAIAPIKey: secretStore.secret(forKey: active.secretKey),
                    openAIBaseURL: active.baseURL,
                    openAIModel: active.model,
                    maxTokens: active.maxTokens,
                    profileId: active.id,
                    profileName: active.name,
                    executionPermissionMode: executionPermissionMode
                )
            }
            if provider == .httpAnthropic,
               let active = AIHTTPProviderProfileStore.activeProfile(
                for: .anthropic,
                in: profiles,
                selectedId: AIHTTPProviderProfileStore.activeProfileId(for: .anthropic, in: storage)
               ) {
                return resolve(
                    provider: provider,
                    cli: cli,
                    customCLIPath: harness.path,
                    customCLIArguments: harness.arguments,
                    customCLIArgumentsAreInferred: harness.argumentsAreInferred,
                    discoveredCLIContract: harness.discoveredContract,
                    anthropicAPIKey: secretStore.secret(forKey: active.secretKey),
                    anthropicBaseURL: active.baseURL,
                    anthropicModel: active.model,
                    maxTokens: active.maxTokens,
                    profileId: active.id,
                    profileName: active.name,
                    executionPermissionMode: executionPermissionMode
                )
            }
        }

        return resolve(
            provider: provider,
            cli: cli,
            customCLIPath: harness.path,
            customCLIArguments: harness.arguments,
            customCLIArgumentsAreInferred: harness.argumentsAreInferred,
            discoveredCLIContract: harness.discoveredContract,
            openAIAPIKey: secretStore.secret(forKey: "ai.openAIAPIKey"),
            anthropicAPIKey: secretStore.secret(forKey: "ai.anthropicAPIKey"),
            openAIBaseURL: storage.string(forKey: "openAIBaseURL"),
            anthropicBaseURL: storage.string(forKey: "anthropicBaseURL"),
            ollamaBaseURL: storage.string(forKey: "ollamaBaseURL"),
            openAIModel: storage.string(forKey: "openAIModel"),
            anthropicModel: storage.string(forKey: "anthropicModel"),
            ollamaModel: storage.string(forKey: "ollamaModel"),
            cliModel: storage.string(forKey: "cliModel"),
            executionPermissionMode: executionPermissionMode
        )
    }
}

/// Complete, immutable execution request crossing the `AIAssistantService` seam.
public struct AIExecutionRequest: Sendable {
    public let messages: [AIChatMessage]
    public let settings: AISettingsSnapshot
    public let targetLanguage: String
    public let systemPromptOverride: String?
    public let skillDirectories: [String]
    public let mcpConfigPath: String?
    public let resumeCLISessionId: String?
    public let toolSession: AIToolExecutionSession?
    public let workingDirectory: String?

    public init(
        messages: [AIChatMessage],
        settings: AISettingsSnapshot,
        targetLanguage: String = "Auto (Chinese <-> English)",
        systemPromptOverride: String? = nil,
        skillDirectories: [String] = [],
        mcpConfigPath: String? = nil,
        resumeCLISessionId: String? = nil,
        toolSession: AIToolExecutionSession? = nil,
        workingDirectory: String? = nil
    ) {
        self.messages = messages
        self.settings = settings
        self.targetLanguage = targetLanguage
        self.systemPromptOverride = systemPromptOverride
        self.skillDirectories = skillDirectories
        self.mcpConfigPath = mcpConfigPath
        self.resumeCLISessionId = resumeCLISessionId
        self.toolSession = toolSession
        self.workingDirectory = workingDirectory
    }
}
