// Sources/PurahCore/Services/AIAssistantAvailability.swift
import Foundation
import CryptoKit
import Observation

/// Whether the assistant behind `??` can actually answer right now.
///
/// The footer badge exists because "the AI is set up" and "the AI works" are
/// different claims, and only one of them can be checked for each provider.
/// Apple Intelligence reports its own state; a local CLI is a file on disk;
/// an HTTP endpoint can only be confirmed as *configured* without spending a
/// request to prove it. Once a real HTTP request succeeds or fails in this
/// session, `AIHTTPReachabilityTracker` promotes the state to `.ready` or
/// `.unreachable` for that exact provider, endpoint, and key.
public enum AIAssistantAvailabilityState: Sendable, Equatable {
    /// Verified usable: the on-device model is available, the CLI exists, or
    /// an HTTP target succeeded in this session.
    case ready
    /// Configured but unverified: an HTTP endpoint with credentials/loopback
    /// that has not yet been contacted in this session.
    case configuredUnverified
    /// Configured HTTP target whose most recent non-cancelled request failed.
    case unreachable
    /// Known unusable: model unavailable, CLI missing, or nothing configured.
    case unavailable
}

/// Session-scoped in-memory reachability cache for configured HTTP AI targets.
///
/// Keyed by normalized `(provider, endpoint, sha256(apiKey))` so switching
/// profiles, editing a base URL, or pasting a new API key never inherits stale
/// reachability from a different target.
@Observable
@MainActor
public final class AIHTTPReachabilityTracker {
    public static let shared = AIHTTPReachabilityTracker()

    public enum Status: Sendable, Equatable {
        case reachable
        case failed(String)
    }

    public private(set) var revision: UInt64 = 0
    private var statuses: [String: Status] = [:]

    public init() {}

    public static func targetKey(
        provider: AIProviderKind,
        endpoint: String?,
        apiKey: String?
    ) -> String {
        var normalizedEndpoint = (endpoint ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        while normalizedEndpoint.hasSuffix("/") {
            normalizedEndpoint.removeLast()
        }
        if normalizedEndpoint.isEmpty {
            switch provider {
            case .httpOpenAI:
                normalizedEndpoint = "https://api.openai.com/v1"
            case .httpAnthropic:
                normalizedEndpoint = "https://api.anthropic.com"
            case .httpOllama:
                normalizedEndpoint = "http://localhost:11434"
            case .appleIntelligence, .localCLI:
                normalizedEndpoint = ""
            }
        }

        let trimmedKey = (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let keyHash: String
        if trimmedKey.isEmpty {
            keyHash = "none"
        } else {
            let digest = SHA256.hash(data: Data(trimmedKey.utf8))
            keyHash = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        return "\(provider.rawValue)|\(normalizedEndpoint)|\(keyHash)"
    }

    public func status(
        provider: AIProviderKind,
        endpoint: String?,
        apiKey: String?
    ) -> Status? {
        statuses[Self.targetKey(provider: provider, endpoint: endpoint, apiKey: apiKey)]
    }

    public func recordSuccess(
        provider: AIProviderKind,
        endpoint: String?,
        apiKey: String?
    ) {
        let key = Self.targetKey(provider: provider, endpoint: endpoint, apiKey: apiKey)
        guard statuses[key] != .reachable else { return }
        statuses[key] = .reachable
        revision &+= 1
    }

    public func recordFailure(
        provider: AIProviderKind,
        endpoint: String?,
        apiKey: String?,
        reason: String
    ) {
        let key = Self.targetKey(provider: provider, endpoint: endpoint, apiKey: apiKey)
        let newStatus = Status.failed(reason)
        guard statuses[key] != newStatus else { return }
        statuses[key] = newStatus
        revision &+= 1
    }

    public func notifySettingsChanged() {
        revision &+= 1
    }

    public func reset() {
        statuses.removeAll()
        revision &+= 1
    }
}

public struct AIAssistantAvailability: Sendable, Equatable {
    public let provider: AIProviderKind
    public let state: AIAssistantAvailabilityState
    /// The model name, the resolved CLI path, or the reason it is unavailable.
    public let detail: String?

    public init(provider: AIProviderKind, state: AIAssistantAvailabilityState, detail: String? = nil) {
        self.provider = provider
        self.state = state
        self.detail = detail
    }

    /// Reads the same settings the AI Assistant drawer reads, so the two can
    /// never disagree about which provider is in use.
    @MainActor
    public static func current(
        storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "ai"),
        secretStore: any SecretStore = FileSecretStore(),
        reachability: AIHTTPReachabilityTracker = .shared
    ) -> AIAssistantAvailability {
        let provider = AIProviderKind(rawValue: storage.string(forKey: "selectedProvider") ?? "")
            ?? .appleIntelligence

        switch provider {
        case .appleIntelligence:
            let status = AIAssistantService.shared.checkAppleIntelligenceStatus()
            guard status.isAvailable else {
                return AIAssistantAvailability(provider: provider, state: .unavailable, detail: status.reason)
            }
            return AIAssistantAvailability(provider: provider, state: .ready)

        case .localCLI:
            let cli = AICLIExecutable.resolved(fromStored: storage.string(forKey: "selectedCLI"))
            let harness = CLIHarnessStore.harness(for: cli, in: storage)
            let path = AIAssistantService.shared.resolveCLIPath(
                for: cli,
                customPath: harness.path
            )
            guard let path else {
                return AIAssistantAvailability(
                    provider: provider,
                    state: .unavailable,
                    detail: cli == .custom ? harness.path : cli.executableName
                )
            }
            return AIAssistantAvailability(
                provider: provider,
                state: .ready,
                detail: (path as NSString).lastPathComponent
            )

        case .httpOpenAI:
            if let profiles = AIHTTPProviderProfileStore.storedProfilesIfPresent(in: storage),
               let active = AIHTTPProviderProfileStore.activeProfile(
                for: .openAICompatible,
                in: profiles,
                selectedId: AIHTTPProviderProfileStore.activeProfileId(for: .openAICompatible, in: storage)
               ) {
                return Self.http(
                    provider,
                    endpoint: active.baseURL,
                    model: active.model,
                    secretKey: active.secretKey,
                    secretStore: secretStore,
                    reachability: reachability
                )
            }
            return Self.http(
                provider,
                endpoint: storage.string(forKey: "openAIBaseURL"),
                model: storage.string(forKey: "openAIModel"),
                secretKey: "ai.openAIAPIKey",
                secretStore: secretStore,
                reachability: reachability
            )

        case .httpAnthropic:
            if let profiles = AIHTTPProviderProfileStore.storedProfilesIfPresent(in: storage),
               let active = AIHTTPProviderProfileStore.activeProfile(
                for: .anthropic,
                in: profiles,
                selectedId: AIHTTPProviderProfileStore.activeProfileId(for: .anthropic, in: storage)
               ) {
                let apiKey = secretStore.secret(forKey: active.secretKey)
                let hasKey = !(apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                guard hasKey else {
                    return AIAssistantAvailability(
                        provider: provider,
                        state: .unavailable,
                        detail: active.model
                    )
                }
                return Self.resolvedHTTP(
                    provider,
                    endpoint: active.baseURL,
                    apiKey: apiKey,
                    model: active.model,
                    reachability: reachability
                )
            }
            // The endpoint is fixed for default Anthropic, so the key is the only thing
            // that can be missing.
            let apiKey = secretStore.secret(forKey: "ai.anthropicAPIKey")
            let hasKey = !(apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard hasKey else {
                return AIAssistantAvailability(
                    provider: provider,
                    state: .unavailable,
                    detail: storage.string(forKey: "anthropicModel")
                )
            }
            return Self.resolvedHTTP(
                provider,
                endpoint: storage.string(forKey: "anthropicBaseURL"),
                apiKey: apiKey,
                model: storage.string(forKey: "anthropicModel"),
                reachability: reachability
            )

        case .httpOllama:
            // A local server has no key to check: if the base URL is set, the
            // only thing left to verify is whether it is running, and that is
            // a request.
            let endpoint = storage.string(forKey: "ollamaBaseURL")
            let configured = !(endpoint ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard configured else {
                return AIAssistantAvailability(
                    provider: provider,
                    state: .unavailable,
                    detail: nil
                )
            }
            return Self.resolvedHTTP(
                provider,
                endpoint: endpoint,
                apiKey: nil,
                model: storage.string(forKey: "ollamaModel"),
                reachability: reachability
            )
        }
    }

    @MainActor
    private static func http(
        _ provider: AIProviderKind,
        endpoint: String?,
        model: String?,
        secretKey: String,
        secretStore: any SecretStore,
        reachability: AIHTTPReachabilityTracker
    ) -> AIAssistantAvailability {
        let hasEndpoint = !(endpoint ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let apiKey = secretStore.secret(forKey: secretKey)
        let hasKey = !(apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isLoopback = provider == .httpOpenAI && AIProviderCapabilities.isLoopbackURL(endpoint)
        guard hasEndpoint, (hasKey || isLoopback) else {
            return AIAssistantAvailability(provider: provider, state: .unavailable, detail: model)
        }
        return Self.resolvedHTTP(
            provider,
            endpoint: endpoint,
            apiKey: apiKey,
            model: model,
            reachability: reachability
        )
    }

    @MainActor
    private static func resolvedHTTP(
        _ provider: AIProviderKind,
        endpoint: String?,
        apiKey: String?,
        model: String?,
        reachability: AIHTTPReachabilityTracker
    ) -> AIAssistantAvailability {
        switch reachability.status(provider: provider, endpoint: endpoint, apiKey: apiKey) {
        case .reachable:
            return AIAssistantAvailability(provider: provider, state: .ready, detail: model)
        case .failed(let reason):
            let trimmedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail: String?
            if let trimmedModel, !trimmedModel.isEmpty, !trimmedReason.isEmpty {
                detail = "\(trimmedModel) · \(trimmedReason)"
            } else if !trimmedReason.isEmpty {
                detail = trimmedReason
            } else {
                detail = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
            }
            return AIAssistantAvailability(provider: provider, state: .unreachable, detail: detail)
        case nil:
            return AIAssistantAvailability(provider: provider, state: .configuredUnverified, detail: model)
        }
    }
}

private extension AppleIntelligenceStatus {
    var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}
