import Foundation

/// Three capability tiers that govern what context, visual perception, tools,
/// and memory a given AI role participates in.
public enum AIRoleTier: String, Codable, Equatable, Sendable {
    case assistant
    case interpreter
    case transform
}

/// Scoped namespace & tri-partite memory read visibility per role tier.
public enum AIMemoryReadScope: String, Codable, Equatable, Sendable {
    /// Cross-namespace aggregate read (`nil` filter) across `global`, `role:*`, and `app:*`.
    case allNamespaces
    /// Reads `global` + `role:<id>` + `app:<bundleId>` across all CoALA memory types.
    case roleAndAppScoped
    /// Fast-reads compact `.procedural` rules only from `global` + `role:<id>`.
    case proceduralRulesOnly
    /// Memory reading disabled.
    case none
}

/// Scoped namespace & untrusted-passage write policy per role tier.
public enum AIMemoryWritePolicy: String, Codable, Equatable, Sendable {
    /// Writes `.semantic` + `.procedural` into `global` (or `app:<bundleId>` when app-specific).
    case assistantFull
    /// Writes explicit directives + durable user stack/style `.procedural` signals into `role:<id>`,
    /// never summarizing third-party input documents as user biography.
    case interpreterRoleScoped
    /// Writes ONLY explicit `.procedural` terminology/style directives into `role:<id>`,
    /// never invoking background LLM extraction on translated/polished passages.
    case transformExplicitProceduralOnly
    /// Memory writing disabled.
    case none
}

/// Typed capability policy resolved once per role.
public struct AIRoleCapabilityPolicy: Equatable, Sendable {
    public let tier: AIRoleTier
    public let attachesWorkspaceContext: Bool
    public let attachesLightScreenContext: Bool
    public let allowsVisualCapture: Bool
    public let allowsToolsAndActionDrafts: Bool
    public let readsLongTermMemory: Bool
    public let writesLongTermMemory: Bool
    public let memoryReadScope: AIMemoryReadScope
    public let memoryWritePolicy: AIMemoryWritePolicy

    public init(
        tier: AIRoleTier,
        attachesWorkspaceContext: Bool,
        attachesLightScreenContext: Bool,
        allowsVisualCapture: Bool,
        allowsToolsAndActionDrafts: Bool,
        readsLongTermMemory: Bool,
        writesLongTermMemory: Bool,
        memoryReadScope: AIMemoryReadScope? = nil,
        memoryWritePolicy: AIMemoryWritePolicy? = nil
    ) {
        self.tier = tier
        self.attachesWorkspaceContext = attachesWorkspaceContext
        self.attachesLightScreenContext = attachesLightScreenContext
        self.allowsVisualCapture = allowsVisualCapture
        self.allowsToolsAndActionDrafts = allowsToolsAndActionDrafts
        self.readsLongTermMemory = readsLongTermMemory
        self.writesLongTermMemory = writesLongTermMemory
        self.memoryReadScope = memoryReadScope ?? Self.defaultReadScope(for: tier)
        self.memoryWritePolicy = memoryWritePolicy ?? Self.defaultWritePolicy(for: tier)
    }

    private static func defaultReadScope(for tier: AIRoleTier) -> AIMemoryReadScope {
        switch tier {
        case .assistant: return .allNamespaces
        case .interpreter: return .roleAndAppScoped
        case .transform: return .proceduralRulesOnly
        }
    }

    private static func defaultWritePolicy(for tier: AIRoleTier) -> AIMemoryWritePolicy {
        switch tier {
        case .assistant: return .assistantFull
        case .interpreter: return .interpreterRoleScoped
        case .transform: return .transformExplicitProceduralOnly
        }
    }

    public var participatesInScopedMemoryRead: Bool {
        memoryReadScope != .none
    }

    public var participatesInScopedMemoryWrite: Bool {
        memoryWritePolicy != .none
    }

    public var allowedReadTypes: Set<PersonalMemoryType>? {
        switch memoryReadScope {
        case .allNamespaces, .roleAndAppScoped:
            return nil
        case .proceduralRulesOnly:
            return [.procedural]
        case .none:
            return []
        }
    }

    public func allowedReadNamespaces(
        roleId: String?,
        activeAppBundleId: String? = nil
    ) -> Set<String>? {
        switch memoryReadScope {
        case .allNamespaces:
            return nil
        case .roleAndAppScoped:
            var namespaces: Set<String> = [PersonalMemoryNamespace.global]
            if let roleId, !roleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                namespaces.insert(PersonalMemoryNamespace.role(roleId))
            }
            if let activeAppBundleId, !activeAppBundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                namespaces.insert(PersonalMemoryNamespace.app(activeAppBundleId))
            }
            return namespaces
        case .proceduralRulesOnly:
            var namespaces: Set<String> = [PersonalMemoryNamespace.global]
            if let roleId, !roleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                namespaces.insert(PersonalMemoryNamespace.role(roleId))
            }
            return namespaces
        case .none:
            return []
        }
    }

    public func targetWriteNamespace(
        roleId: String?,
        activeAppBundleId: String? = nil,
        isAppSpecific: Bool = false
    ) -> String {
        switch memoryWritePolicy {
        case .assistantFull:
            if isAppSpecific,
               let bundleId = activeAppBundleId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !bundleId.isEmpty {
                return PersonalMemoryNamespace.app(bundleId)
            }
            return PersonalMemoryNamespace.global
        case .interpreterRoleScoped, .transformExplicitProceduralOnly:
            if let roleId, !roleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return PersonalMemoryNamespace.role(roleId)
            }
            return PersonalMemoryNamespace.global
        case .none:
            return PersonalMemoryNamespace.global
        }
    }

    public static let assistant = AIRoleCapabilityPolicy(
        tier: .assistant,
        attachesWorkspaceContext: true,
        attachesLightScreenContext: true,
        allowsVisualCapture: true,
        allowsToolsAndActionDrafts: true,
        readsLongTermMemory: true,
        writesLongTermMemory: true,
        memoryReadScope: .allNamespaces,
        memoryWritePolicy: .assistantFull
    )

    public static let interpreter = AIRoleCapabilityPolicy(
        tier: .interpreter,
        attachesWorkspaceContext: true,
        attachesLightScreenContext: true,
        allowsVisualCapture: true,
        allowsToolsAndActionDrafts: false,
        readsLongTermMemory: true,
        writesLongTermMemory: false,
        memoryReadScope: .roleAndAppScoped,
        memoryWritePolicy: .interpreterRoleScoped
    )

    public static let transform = AIRoleCapabilityPolicy(
        tier: .transform,
        attachesWorkspaceContext: false,
        attachesLightScreenContext: false,
        allowsVisualCapture: false,
        allowsToolsAndActionDrafts: false,
        readsLongTermMemory: false,
        writesLongTermMemory: false,
        memoryReadScope: .proceduralRulesOnly,
        memoryWritePolicy: .transformExplicitProceduralOnly
    )

    /// Resolves the capability policy for a role preset.
    ///
    /// - `transform` (`role.isTransform == true`: translate, polish, grammar, or
    ///   any custom transform role): selection-only ultra-fast path, all flags false.
    /// - `interpreter` (`explain`, `summarize`): workspace + light screen context +
    ///   visual capture + read-only memory (`writesLongTermMemory == false`,
    ///   `allowsToolsAndActionDrafts == false`).
    /// - `assistant` (`ask`, `nil`, and custom non-transform roles): all capabilities on.
    public static func resolve(for role: AIRolePreset?) -> AIRoleCapabilityPolicy {
        guard let role else { return .assistant }
        if role.isTransform {
            return .transform
        }
        switch role.id {
        case AIQuickActionType.explainCode.id, AIQuickActionType.summarize.id:
            return .interpreter
        default:
            return .assistant
        }
    }

    public static func resolve(
        for role: AIRolePreset?,
        action: AIQuickActionType?
    ) -> AIRoleCapabilityPolicy {
        if let role {
            return resolve(for: role)
        }
        if let action {
            return resolve(for: AIRolePreset.from(action: action))
        }
        return .assistant
    }
}

/// How an L2 visual window capture is transported to the active AI provider.
public enum AIVisualPerceptionTransport: String, Codable, Equatable, Sendable {
    /// Image bytes are attached inline alongside the message (vision HTTP models, Ollama).
    case inlineImage
    /// Temporary image path + on-device Vision OCR text are injected for CLI agents.
    case filePathAndOCR
    /// Text-only providers receive on-device Vision OCR text without a local path or image bytes.
    case ocrOnly
}

/// Typed matrix of what the currently configured AI provider and model support.
public struct AIProviderCapabilities: Equatable, Sendable {
    public let supportsVision: Bool
    public let supportsNativeMCP: Bool
    public let supportsInAppToolLoop: Bool
    public let supportsBackgroundMemoryExtraction: Bool
    public let isLocalPrivacySafe: Bool
    public let visualTransport: AIVisualPerceptionTransport

    public init(
        supportsVision: Bool,
        supportsNativeMCP: Bool,
        supportsInAppToolLoop: Bool,
        supportsBackgroundMemoryExtraction: Bool,
        isLocalPrivacySafe: Bool,
        visualTransport: AIVisualPerceptionTransport
    ) {
        self.supportsVision = supportsVision
        self.supportsNativeMCP = supportsNativeMCP
        self.supportsInAppToolLoop = supportsInAppToolLoop
        self.supportsBackgroundMemoryExtraction = supportsBackgroundMemoryExtraction
        self.isLocalPrivacySafe = isLocalPrivacySafe
        self.visualTransport = visualTransport
    }

    public static func resolve(
        provider: AIProviderKind,
        cliExecutable: AICLIExecutable = .claude,
        model: String = "",
        baseURL: String? = nil,
        discoveredContract: CLIDiscoveredContract? = nil
    ) -> AIProviderCapabilities {
        switch provider {
        case .httpOpenAI, .httpAnthropic:
            return AIProviderCapabilities(
                supportsVision: true,
                supportsNativeMCP: true,
                supportsInAppToolLoop: true,
                supportsBackgroundMemoryExtraction: true,
                isLocalPrivacySafe: isLoopbackURL(baseURL),
                visualTransport: .inlineImage
            )

        case .httpOllama:
            let trimmed = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let effectiveURL = trimmed.isEmpty ? "http://127.0.0.1:11434" : trimmed
            return AIProviderCapabilities(
                supportsVision: true,
                supportsNativeMCP: true,
                supportsInAppToolLoop: true,
                supportsBackgroundMemoryExtraction: true,
                isLocalPrivacySafe: isLoopbackURL(effectiveURL),
                visualTransport: .inlineImage
            )

        case .localCLI:
            return AIProviderCapabilities(
                supportsVision: false,
                supportsNativeMCP: cliExecutable == .claude || discoveredContract?.mcpConfigFlag != nil,
                supportsInAppToolLoop: false,
                supportsBackgroundMemoryExtraction: false,
                isLocalPrivacySafe: false,
                visualTransport: .filePathAndOCR
            )

        case .appleIntelligence:
            return AIProviderCapabilities(
                supportsVision: false,
                supportsNativeMCP: false,
                supportsInAppToolLoop: false,
                supportsBackgroundMemoryExtraction: true,
                isLocalPrivacySafe: true,
                visualTransport: .ocrOnly
            )
        }
    }

    /// True only when `rawURL` resolves to a loopback address on this Mac
    /// (`localhost`, `127.0.0.0/8`, or IPv6 `::1`).
    public static func isLoopbackURL(_ rawURL: String?) -> Bool {
        guard let rawURL else { return false }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let parsed: URL?
        if trimmed.contains("://") {
            parsed = URL(string: trimmed)
        } else {
            parsed = URL(string: "http://\(trimmed)")
        }
        guard let url = parsed, let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return false
        }

        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "localhost." || host == "::1" || host == "0:0:0:0:0:0:0:1" {
            return true
        }
        if host.hasPrefix("127.") {
            let octets = host.split(separator: ".", omittingEmptySubsequences: false)
            guard octets.count == 4 else { return false }
            return octets.allSatisfy { part in
                guard let value = Int(part), (0...255).contains(value) else { return false }
                return true
            }
        }
        return false
    }
}
