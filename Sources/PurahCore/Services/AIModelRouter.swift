import Foundation

/// Execution lanes routed independently across Purah's AI surfaces.
public enum AIExecutionSlot: String, Codable, CaseIterable, Sendable, Identifiable, CodingKeyRepresentable {
    case mainAssistant
    case fastWorkflow
    case backgroundMemory

    public var id: String { rawValue }

    public var systemIcon: String {
        switch self {
        case .mainAssistant: return "sparkles"
        case .fastWorkflow: return "bolt.fill"
        case .backgroundMemory: return "brain.head.profile"
        }
    }
}

/// User-selected routing policy for one `AIExecutionSlot`.
public enum AISlotRouteSelection: Codable, Equatable, Sendable {
    case followMain
    case httpProfile(profileId: String, modelOverride: String?)
    case localCLI
    case appleIntelligence
    case disabled

    private enum CodingKeys: String, CodingKey {
        case kind
        case profileId
        case modelOverride
    }

    private enum KindTag: String, Codable {
        case followMain
        case httpProfile
        case localCLI
        case appleIntelligence
        case disabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decodeIfPresent(KindTag.self, forKey: .kind) ?? .followMain
        switch kind {
        case .followMain:
            self = .followMain
        case .httpProfile:
            let profileId = try container.decode(String.self, forKey: .profileId)
            let override = try container.decodeIfPresent(String.self, forKey: .modelOverride)
            self = .httpProfile(profileId: profileId, modelOverride: override)
        case .localCLI:
            self = .localCLI
        case .appleIntelligence:
            self = .appleIntelligence
        case .disabled:
            self = .disabled
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .followMain:
            try container.encode(KindTag.followMain, forKey: .kind)
        case .httpProfile(let profileId, let modelOverride):
            try container.encode(KindTag.httpProfile, forKey: .kind)
            try container.encode(profileId, forKey: .profileId)
            try container.encodeIfPresent(modelOverride, forKey: .modelOverride)
        case .localCLI:
            try container.encode(KindTag.localCLI, forKey: .kind)
        case .appleIntelligence:
            try container.encode(KindTag.appleIntelligence, forKey: .kind)
        case .disabled:
            try container.encode(KindTag.disabled, forKey: .kind)
        }
    }
}

/// Persists `[AIExecutionSlot: AISlotRouteSelection]` inside plugin storage.
public enum AIModelRouterStore {
    public static let storageKey = "modelSlotRoutes"

    public static func load(from storage: any PurahPluginStorage) -> [AIExecutionSlot: AISlotRouteSelection] {
        guard let raw = storage.codable(forKey: storageKey, as: [String: AISlotRouteSelection].self) else {
            return [:]
        }
        var mapped: [AIExecutionSlot: AISlotRouteSelection] = [:]
        for (key, value) in raw {
            if let slot = AIExecutionSlot(rawValue: key) {
                mapped[slot] = value
            }
        }
        return mapped
    }

    public static func save(_ routes: [AIExecutionSlot: AISlotRouteSelection], to storage: any PurahPluginStorage) {
        var compact: [String: AISlotRouteSelection] = [:]
        for (slot, selection) in routes where selection != .followMain {
            compact[slot.rawValue] = selection
        }
        storage.setCodable(compact.isEmpty ? nil : compact, forKey: storageKey)
    }
}

/// Pure three-slot execution router resolving `AISettingsSnapshot` per workload tier.
public enum AIModelRouter {

    public static func resolveSnapshot(
        for slot: AIExecutionSlot,
        main: AISettingsSnapshot,
        routes: [AIExecutionSlot: AISlotRouteSelection],
        profiles: [AIHTTPProviderProfile],
        storage: any PurahPluginStorage,
        secretStore: (any SecretStore)? = nil,
        isAppleIntelligenceAvailable: Bool
    ) -> AISettingsSnapshot? {
        let resolvedSecrets: any SecretStore = secretStore
            ?? (PurahPluginFileStorage.isRunningTests ? InMemorySecretStore() : FileSecretStore())

        switch slot {
        case .mainAssistant:
            return main

        case .fastWorkflow:
            let selection = routes[.fastWorkflow] ?? .followMain
            switch selection {
            case .followMain, .disabled:
                return main
            case .httpProfile(let profileId, let modelOverride):
                if let profile = profiles.first(where: { $0.id == profileId }),
                   let snapshot = makeHTTPSnapshot(
                    from: profile,
                    modelOverride: modelOverride,
                    maxTokensOverride: nil,
                    main: main,
                    secretStore: resolvedSecrets
                   ) {
                    return snapshot
                }
                return main
            case .localCLI:
                if let snapshot = makeLocalCLISnapshot(from: storage, main: main) {
                    return snapshot
                }
                return main
            case .appleIntelligence:
                guard isAppleIntelligenceAvailable else { return main }
                return AISettingsSnapshot(provider: .appleIntelligence, cli: main.cli)
            }

        case .backgroundMemory:
            let selection = routes[.backgroundMemory] ?? .followMain
            switch selection {
            case .disabled:
                return nil

            case .localCLI:
                return nil

            case .appleIntelligence:
                if isAppleIntelligenceAvailable {
                    return AISettingsSnapshot(provider: .appleIntelligence, cli: main.cli)
                }
                return firstUsableHTTPSnapshot(
                    in: profiles,
                    main: main,
                    secretStore: resolvedSecrets
                )

            case .httpProfile(let profileId, let modelOverride):
                if let profile = profiles.first(where: { $0.id == profileId }),
                   let snapshot = makeHTTPSnapshot(
                    from: profile,
                    modelOverride: modelOverride,
                    maxTokensOverride: 512,
                    main: main,
                    secretStore: resolvedSecrets
                   ) {
                    return snapshot
                }
                return resolveBackgroundFollowMain(
                    main: main,
                    profiles: profiles,
                    secretStore: resolvedSecrets,
                    isAppleIntelligenceAvailable: isAppleIntelligenceAvailable
                )

            case .followMain:
                return resolveBackgroundFollowMain(
                    main: main,
                    profiles: profiles,
                    secretStore: resolvedSecrets,
                    isAppleIntelligenceAvailable: isAppleIntelligenceAvailable
                )
            }
        }
    }

    private static func resolveBackgroundFollowMain(
        main: AISettingsSnapshot,
        profiles: [AIHTTPProviderProfile],
        secretStore: any SecretStore,
        isAppleIntelligenceAvailable: Bool
    ) -> AISettingsSnapshot? {
        if main.provider != .localCLI {
            return main
        }
        if isAppleIntelligenceAvailable {
            return AISettingsSnapshot(provider: .appleIntelligence, cli: main.cli)
        }
        if let httpFallback = firstUsableHTTPSnapshot(
            in: profiles,
            main: main,
            secretStore: secretStore
        ) {
            return httpFallback
        }
        return nil
    }

    private static func firstUsableHTTPSnapshot(
        in profiles: [AIHTTPProviderProfile],
        main: AISettingsSnapshot,
        secretStore: any SecretStore
    ) -> AISettingsSnapshot? {
        for profile in profiles {
            if let snapshot = makeHTTPSnapshot(
                from: profile,
                modelOverride: nil,
                maxTokensOverride: 512,
                main: main,
                secretStore: secretStore
            ) {
                return snapshot
            }
        }
        return nil
    }

    private static func makeHTTPSnapshot(
        from profile: AIHTTPProviderProfile,
        modelOverride: String?,
        maxTokensOverride: Int?,
        main: AISettingsSnapshot,
        secretStore: any SecretStore
    ) -> AISettingsSnapshot? {
        let trimmedBase = profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if profile.protocolKind == .openAICompatible && trimmedBase.isEmpty {
            return nil
        }

        let storedKey = (secretStore.secret(forKey: profile.secretKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let inheritedKey: String = {
            if !storedKey.isEmpty { return storedKey }
            if main.profileId == profile.id,
               let mainKey = main.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines),
               !mainKey.isEmpty {
                return mainKey
            }
            return ""
        }()

        let provider = profile.protocolKind.providerKind
        if AIAssistantService.requiresAPIKey(provider: provider, endpoint: trimmedBase) && inheritedKey.isEmpty {
            return nil
        }

        let cleanOverride = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModel = (cleanOverride?.isEmpty == false) ? cleanOverride! : profile.model

        return AISettingsSnapshot(
            provider: provider,
            cli: main.cli,
            apiKey: inheritedKey.isEmpty ? nil : inheritedKey,
            endpoint: trimmedBase.isEmpty ? nil : trimmedBase,
            model: resolvedModel,
            maxTokens: maxTokensOverride ?? profile.maxTokens,
            profileId: profile.id,
            profileName: profile.name
        )
    }

    private static func makeLocalCLISnapshot(
        from storage: any PurahPluginStorage,
        main: AISettingsSnapshot
    ) -> AISettingsSnapshot? {
        if main.provider == .localCLI {
            if AIAssistantService.resolveCLIPathStatic(for: main.cli, customPath: main.customCLIPath) != nil {
                return main
            }
        }
        let storedCLI = storage.string(forKey: "selectedCLI")
        let cli = storedCLI != nil ? AICLIExecutable.resolved(fromStored: storedCLI) : main.cli
        let harness = CLIHarnessStore.harness(for: cli, in: storage)
        let candidatePath = harness.path.isEmpty ? main.customCLIPath : harness.path
        guard AIAssistantService.resolveCLIPathStatic(for: cli, customPath: candidatePath) != nil else {
            return nil
        }
        let cliModelRaw = storage.string(forKey: "cliModel")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cliModel = (cliModelRaw?.isEmpty == false) ? cliModelRaw : nil
        return AISettingsSnapshot(
            provider: .localCLI,
            cli: cli,
            customCLIPath: candidatePath,
            customCLIArguments: harness.arguments,
            customCLIArgumentsAreInferred: harness.argumentsAreInferred,
            discoveredCLIContract: harness.discoveredContract,
            model: cliModel
        )
    }
}
