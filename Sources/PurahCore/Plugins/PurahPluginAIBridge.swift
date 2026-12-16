// Sources/PurahCore/Plugins/PurahPluginAIBridge.swift
import Foundation

// MARK: - Open Plugin <-> AI Bridge Models

/// Read-only workspace context published by any Purah pod (built-in, C-ABI `.dylib`, or JS)
/// so the Personal Assistant AI can understand what is currently happening across the user's pods.
public struct PurahAIContextContribution: Codable, Equatable, Sendable, Identifiable {
    public var id: String { podId }

    public var podId: String
    public var displayTitle: String
    public var summary: String
    public var items: [String]
    public var updatedAt: Date

    public init(
        podId: String,
        displayTitle: String,
        summary: String = "",
        items: [String] = [],
        updatedAt: Date = Date()
    ) {
        self.podId = podId
        self.displayTitle = displayTitle
        self.summary = summary
        self.items = items
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case podId, displayTitle, summary, items, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.podId = try container.decodeIfPresent(String.self, forKey: .podId) ?? ""
        self.displayTitle = try container.decodeIfPresent(String.self, forKey: .displayTitle) ?? ""
        self.summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.items = try container.decodeIfPresent([String].self, forKey: .items) ?? []
        if let date = try? container.decodeIfPresent(Date.self, forKey: .updatedAt) {
            self.updatedAt = date
        } else if let iso = try? container.decodeIfPresent(String.self, forKey: .updatedAt),
                  let parsed = ISO8601DateFormatter().date(from: iso) {
            self.updatedAt = parsed
        } else {
            self.updatedAt = Date()
        }
    }

    public var isEmpty: Bool {
        summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && items.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Returns a copy with `podId` and `displayTitle` filled in when an external plugin omitted them.
    public func normalized(podId fallbackPodId: String, displayTitle fallbackTitle: String) -> PurahAIContextContribution {
        let resolvedPodId = podId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackPodId : podId
        let resolvedTitle = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackTitle : displayTitle
        return PurahAIContextContribution(
            podId: resolvedPodId,
            displayTitle: resolvedTitle,
            summary: summary,
            items: items,
            updatedAt: updatedAt
        )
    }
}

/// Structured parameter specification for a plugin-declared AI assistant action.
public struct PurahAIActionParameter: Codable, Equatable, Sendable, Hashable {
    public var name: String
    public var type: String
    public var description: String
    public var required: Bool

    public init(
        name: String,
        type: String = "string",
        description: String = "",
        required: Bool = false
    ) {
        self.name = name
        self.type = type
        self.description = description
        self.required = required
    }

    private enum CodingKeys: String, CodingKey {
        case name, type, description, required
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.type = try container.decodeIfPresent(String.self, forKey: .type) ?? "string"
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
    }
}

/// Declares an assistant action a pod (built-in, C-ABI `.dylib`, or JS) can execute when approved by the user.
public struct PurahAIActionDescriptor: Codable, Equatable, Sendable, Identifiable, Hashable {
    public var id: String { "\(podId).\(actionId)" }

    public var actionId: String
    public var podId: String
    public var title: String
    public var description: String
    public var parameters: [PurahAIActionParameter]
    public var parametersHint: String
    public var requiresApproval: Bool

    public init(
        actionId: String,
        podId: String,
        title: String,
        description: String,
        parameters: [PurahAIActionParameter] = [],
        parametersHint: String = "",
        requiresApproval: Bool = true
    ) {
        self.actionId = actionId
        self.podId = podId
        self.title = title
        self.description = description
        self.parameters = parameters
        self.parametersHint = parametersHint
        self.requiresApproval = requiresApproval
    }

    private enum CodingKeys: String, CodingKey {
        case actionId, podId, title, description, parameters, parametersHint, requiresApproval
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.actionId = try container.decode(String.self, forKey: .actionId)
        self.podId = try container.decodeIfPresent(String.self, forKey: .podId) ?? ""
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? self.actionId
        self.description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.parameters = try container.decodeIfPresent([PurahAIActionParameter].self, forKey: .parameters) ?? []
        self.parametersHint = try container.decodeIfPresent(String.self, forKey: .parametersHint) ?? ""
        self.requiresApproval = try container.decodeIfPresent(Bool.self, forKey: .requiresApproval) ?? true
    }

    /// Human-readable parameter hint for the AI system prompt, preferring explicit
    /// `parametersHint` and falling back to structured `parameters`.
    public var resolvedParametersHint: String {
        let trimmed = parametersHint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        guard !parameters.isEmpty else { return "{}" }
        return parameters.map { param in
            let req = param.required ? "required" : "optional"
            if param.description.isEmpty {
                return "\(param.name): \(param.type) (\(req))"
            }
            return "\(param.name): \(param.type) (\(req) — \(param.description))"
        }.joined(separator: ", ")
    }

    /// Returns a copy with `podId` stamped when an external plugin omitted it.
    public func normalized(podId fallbackPodId: String) -> PurahAIActionDescriptor {
        let resolvedPodId = podId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallbackPodId : podId
        return PurahAIActionDescriptor(
            actionId: actionId,
            podId: resolvedPodId,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? actionId : title,
            description: description,
            parameters: parameters,
            parametersHint: parametersHint,
            requiresApproval: requiresApproval
        )
    }
}

/// Outcome of executing a user-approved plugin AI action.
public struct PurahAIActionExecutionResult: Codable, Equatable, Sendable {
    public var succeeded: Bool
    public var message: String

    public init(succeeded: Bool, message: String) {
        self.succeeded = succeeded
        self.message = message
    }

    public static func success(_ message: String) -> PurahAIActionExecutionResult {
        PurahAIActionExecutionResult(succeeded: true, message: message)
    }

    public static func failure(_ message: String) -> PurahAIActionExecutionResult {
        PurahAIActionExecutionResult(succeeded: false, message: message)
    }

    private enum CodingKeys: String, CodingKey {
        case succeeded, message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.succeeded = try container.decodeIfPresent(Bool.self, forKey: .succeeded) ?? false
        self.message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
    }
}

// MARK: - Provider Protocol

/// Uniform AI capability surface implemented by every Purah pod (built-in Swift,
/// external C-ABI `.dylib`, and external JavaScript plugins).
@MainActor
public protocol PurahPluginAICapabilityProvider: Sendable {
    var podId: String { get }
    var aiDisplayName: String { get }
    var aiSystemIcon: String { get }

    func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution?
    func declaredAIActions() -> [PurahAIActionDescriptor]
    func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult
}

public extension PurahPluginAICapabilityProvider {
    var aiDisplayName: String { podId }
    var aiSystemIcon: String { "puzzlepiece.extension" }

    func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? { nil }
    func declaredAIActions() -> [PurahAIActionDescriptor] { [] }
    func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        .failure("Action '\(actionId)' is not supported by pod '\(podId)'.")
    }
}

// MARK: - Host Plugin <-> AI Capability Bridge Registry

/// Aggregates AI context contributions and declared assistant actions from EVERY
/// mounted pod — built-in, external C-ABI `.dylib`, and external JS plugins alike.
///
/// The host never hardcodes context or actions exclusively for built-in pods:
/// built-in pods and third-party plugins register into this exact same registry.
@MainActor
public final class PurahPluginAIBridge: Sendable {
    public static let shared = PurahPluginAIBridge()

    /// Maximum parameters accepted for one action execution to guard against oversized payloads.
    public static let maximumActionParameters = 32
    public static let maximumParameterValueBytes = 64 * 1024

    private var providers: [String: any PurahPluginAICapabilityProvider] = [:]

    public init() {}

    public func register(_ provider: any PurahPluginAICapabilityProvider) {
        let id = provider.podId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        providers[id] = provider
    }

    public func unregister(podId: String) {
        providers.removeValue(forKey: podId)
    }

    public func removeAll() {
        providers.removeAll()
    }

    public var registeredPodIds: [String] {
        providers.keys.sorted()
    }

    public func provider(for podId: String) -> (any PurahPluginAICapabilityProvider)? {
        providers[podId]
    }

    /// Returns metadata for every registered pod that isn't covered by the 5 built-in
    /// `AIContextSnapshot.Source` switches, so AI settings can present opt-in toggles
    /// for external C-ABI and JS plugins as well.
    public func dynamicContextPods(excluding excludedPodIds: Set<String> = []) -> [(podId: String, displayName: String, systemIcon: String)] {
        providers.keys.sorted().compactMap { podId in
            guard !excludedPodIds.contains(podId), podId != "ai", let provider = providers[podId] else {
                return nil
            }
            return (podId: podId, displayName: provider.aiDisplayName, systemIcon: provider.aiSystemIcon)
        }
    }

    /// Collects context contributions strictly from pods allowed by `enabledPodIds`.
    /// When `enabledPodIds` is `nil`, queries every registered pod (excluding `"ai"`).
    /// Disabled pods are never queried so their data never leaves the pod.
    public func collectContext(
        store: PurahWorkspaceStore,
        enabledPodIds: Set<String>? = nil
    ) -> [PurahAIContextContribution] {
        var results: [PurahAIContextContribution] = []
        for podId in providers.keys.sorted() {
            guard podId != "ai" else { continue }
            if let enabledPodIds, !enabledPodIds.contains(podId) {
                continue
            }
            guard let provider = providers[podId],
                  let raw = provider.provideAIContext(store: store) else {
                continue
            }
            let normalized = raw.normalized(podId: podId, displayTitle: provider.aiDisplayName)
            guard !normalized.isEmpty else { continue }
            results.append(normalized)
        }
        return results
    }

    /// Queries one specific registered pod for its live AI context contribution.
    public func contextContribution(
        for podId: String,
        store: PurahWorkspaceStore
    ) -> PurahAIContextContribution? {
        guard let provider = providers[podId],
              let raw = provider.provideAIContext(store: store) else {
            return nil
        }
        let normalized = raw.normalized(podId: podId, displayTitle: provider.aiDisplayName)
        return normalized.isEmpty ? nil : normalized
    }

    /// Aggregates declared AI actions across every registered pod (or a filtered subset).
    public func allDeclaredActions(forPodIds podIds: Set<String>? = nil) -> [PurahAIActionDescriptor] {
        var actions: [PurahAIActionDescriptor] = []
        for podId in providers.keys.sorted() {
            if let podIds, !podIds.contains(podId) { continue }
            guard let provider = providers[podId] else { continue }
            let declared = provider.declaredAIActions()
                .map { $0.normalized(podId: podId) }
                .filter { !$0.actionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            actions.append(contentsOf: declared)
        }
        return actions
    }

    public func declaredActions(for podId: String) -> [PurahAIActionDescriptor] {
        guard let provider = providers[podId] else { return [] }
        return provider.declaredAIActions()
            .map { $0.normalized(podId: podId) }
            .filter { !$0.actionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public func actionDescriptor(podId: String, actionId: String) -> PurahAIActionDescriptor? {
        declaredActions(for: podId).first(where: { $0.actionId == actionId })
    }

    /// Routes a user-approved action execution request to the owning pod (built-in, C-ABI, or JS).
    public func executeAction(
        podId: String,
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        let trimmedPod = podId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAction = actionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPod.isEmpty, !trimmedAction.isEmpty else {
            return .failure("Plugin action is missing a target pod or action identifier.")
        }
        guard parameters.count <= Self.maximumActionParameters else {
            return .failure("Too many parameters supplied for '\(trimmedPod).\(trimmedAction)'.")
        }
        for (key, value) in parameters where value.utf8.count > Self.maximumParameterValueBytes {
            return .failure("Parameter '\(key)' exceeds the maximum allowed size.")
        }
        guard let provider = providers[trimmedPod] else {
            return .failure("Pod '\(trimmedPod)' is not mounted or available.")
        }
        let declared = provider.declaredAIActions().map { $0.normalized(podId: trimmedPod) }
        if !declared.isEmpty, !declared.contains(where: { $0.actionId == trimmedAction }) {
            return .failure("Action '\(trimmedAction)' is not declared by pod '\(trimmedPod)'.")
        }
        return provider.executeAIAction(actionId: trimmedAction, parameters: parameters, store: store)
    }
}
