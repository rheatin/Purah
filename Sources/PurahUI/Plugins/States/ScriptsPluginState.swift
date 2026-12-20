// Sources/PurahUI/Plugins/States/ScriptsPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import PurahCore

@Observable
@MainActor
public final class ScriptsPluginState: Sendable {
    public var isDecomposed: Bool
    public var maxRailActions: Int
    public var enabledActionIds: [String]
    public var actions: [ScriptActionItem]
    public var lastOutput: String?
    public var liveStreamingOutput: String = ""
    public private(set) var runningActionIds: Set<String> = []
    public var lastExecutedActionId: String?
    public var highlightedActionId: String?
    /// Ephemeral in-drawer filter state (never persisted to storage).
    public var searchQuery: String = ""
    public var isFilterExpanded: Bool = false
    public var filterFocusTrigger: Int = 0
    public let storage: any PurahPluginStorage
    public let runwayService: ScriptRunwayService

    @ObservationIgnored private weak var boundStore: PurahWorkspaceStore?

    public var isRunning: Bool {
        !runningActionIds.isEmpty || runwayService.isRunning
    }

    public func isRunning(actionId: String) -> Bool {
        runningActionIds.contains(actionId) || runwayService.isRunning(actionId: actionId)
    }

    public func runHistory(for actionId: String) -> [ScriptRunRecord] {
        runwayService.runHistory(for: actionId)
    }

    public func latestRunRecord(for actionId: String) -> ScriptRunRecord? {
        runwayService.latestRunRecord(for: actionId)
    }

    public var enabledActions: [ScriptActionItem] {
        if enabledActionIds.isEmpty {
            return actions
        }
        return actions.filter { enabledActionIds.contains($0.id) }
    }

    public func filteredActions(query: String? = nil) -> [ScriptActionItem] {
        let q = (query ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return actions }
        return actions.filter { action in
            action.name.localizedCaseInsensitiveContains(q)
                || action.description.localizedCaseInsensitiveContains(q)
                || action.scriptContent.localizedCaseInsensitiveContains(q)
                || (action.workingDirectory?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    public func clearSearch() {
        searchQuery = ""
        isFilterExpanded = false
    }

    public var scriptsEnabledActionIds: [String] {
        get { enabledActionIds }
        set { enabledActionIds = newValue }
    }

    public var scriptsEnabledActions: [ScriptActionItem] {
        enabledActions
    }

    public init(
        storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "scripts"),
        runwayService: ScriptRunwayService = .shared
    ) {
        self.storage = storage
        self.runwayService = runwayService
        if storage.string(forKey: "isDecomposed") != nil {
            self.isDecomposed = storage.bool(forKey: "isDecomposed")
        } else {
            self.isDecomposed = false
        }
        self.enabledActionIds = storage.codable(forKey: "enabledActionIds", as: [String].self) ?? []
        let savedSlotLimit = storage.int(forKey: "maxRailActions")
        self.maxRailActions = (savedSlotLimit > 0) ? savedSlotLimit : 12
        self.actions = storage.codable(forKey: "actions", as: [ScriptActionItem].self) ?? runwayService.actions
        self.lastOutput = nil
        self.lastExecutedActionId = nil
    }

    public func setMaxRailActions(_ count: Int) {
        maxRailActions = count
        storage.set(count, forKey: "maxRailActions")
    }

    public func load() {
        if storage.string(forKey: "isDecomposed") != nil {
            self.isDecomposed = storage.bool(forKey: "isDecomposed")
        } else {
            self.isDecomposed = false
        }
        if let ids = storage.codable(forKey: "enabledActionIds", as: [String].self) {
            self.enabledActionIds = ids
        }
        if let savedActions = storage.codable(forKey: "actions", as: [ScriptActionItem].self) {
            self.actions = savedActions
        }
    }

    public func save() {
        storage.set(isDecomposed, forKey: "isDecomposed")
        storage.setCodable(enabledActionIds, forKey: "enabledActionIds")
        storage.setCodable(actions, forKey: "actions")
    }

    public func action(for id: String) -> ScriptActionItem? {
        actions.first(where: { $0.id == id })
    }

    public func addAction(_ action: ScriptActionItem) {
        actions.append(action)
        if !enabledActionIds.isEmpty {
            enabledActionIds.append(action.id)
        }
        save()
        runwayService.addAction(action)
        boundStore?._scriptsEnabledActionIds = enabledActionIds
    }

    public func removeAction(id: String) {
        actions.removeAll { $0.id == id }
        enabledActionIds.removeAll { $0 == id }
        if highlightedActionId == id { highlightedActionId = nil }
        save()
        runwayService.removeAction(id: id)
        boundStore?._scriptsEnabledActionIds = enabledActionIds
    }

    public func updateAction(_ action: ScriptActionItem) {
        if let idx = actions.firstIndex(where: { $0.id == action.id }) {
            actions[idx] = action
            save()
        }
        runwayService.updateAction(action)
    }

    public func resetToDefaults() {
        runwayService.resetToDefaults()
        actions = runwayService.actions
        enabledActionIds = actions.map(\.id)
        save()
        boundStore?._scriptsEnabledActionIds = enabledActionIds
    }

    public func stopRunningScript(actionId: String? = nil) {
        runwayService.stopRunningScript(actionId: actionId)
        if let actionId {
            runningActionIds.remove(actionId)
            if lastExecutedActionId == actionId {
                lastOutput = "Stopped by user"
                liveStreamingOutput = "Stopped by user"
            }
        } else {
            runningActionIds.removeAll()
            lastOutput = "Stopped by user"
            liveStreamingOutput = "Stopped by user"
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
    }

    public func executeAction(_ action: ScriptActionItem, store: PurahWorkspaceStore? = nil) async -> (success: Bool, message: String) {
        runningActionIds.insert(action.id)
        lastExecutedActionId = action.id
        liveStreamingOutput = ""
        defer {
            runningActionIds.remove(action.id)
        }
        let result = await runwayService.executeAction(action) { [weak self] chunkTail in
            guard let self = self else { return }
            if self.lastExecutedActionId == action.id {
                self.liveStreamingOutput = chunkTail
                self.lastOutput = chunkTail
            }
        }
        if lastExecutedActionId == action.id {
            lastOutput = result.message
            liveStreamingOutput = result.message
        }
        return result
    }

    /// Creates a saved draft shell script from an inbound cross-pod Handoff payload.
    /// Never auto-executes received commands; the user explicitly runs or edits it.
    @discardableResult
    public func ingestHandoffScript(from payload: PurahHandoffPayload) -> ScriptActionItem? {
        let scriptText: String
        let derivedTitle: String
        var workingDir: String? = nil

        switch payload.kind {
        case .file:
            guard let paths = payload.filePaths, !paths.isEmpty else { return nil }
            if paths.count == 1 {
                let firstPath = paths[0]
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: firstPath, isDirectory: &isDir), isDir.boolValue {
                    workingDir = firstPath
                    scriptText = "ls -la"
                    derivedTitle = URL(fileURLWithPath: firstPath).lastPathComponent
                } else {
                    let ext = URL(fileURLWithPath: firstPath).pathExtension.lowercased()
                    let escaped = "'\(firstPath.replacingOccurrences(of: "'", with: "'\\''"))'"
                    if ["sh", "zsh", "bash"].contains(ext) {
                        scriptText = "/bin/zsh \(escaped)"
                    } else if ext == "py" {
                        scriptText = "python3 \(escaped)"
                    } else {
                        scriptText = "open \(escaped)"
                    }
                    derivedTitle = URL(fileURLWithPath: firstPath).lastPathComponent
                }
            } else {
                let escapedList = paths.map { "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }.joined(separator: " ")
                scriptText = "ls -la \(escapedList)"
                derivedTitle = "Inspect \(paths.count) Files"
            }
        case .text, .url:
            guard let raw = payload.displayText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            scriptText = Self.extractShellCommand(from: raw)
            let firstLine = scriptText
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) ?? scriptText
            derivedTitle = String(firstLine.prefix(32))
        case .image, .color:
            return nil
        }

        let cleanTitle: String = {
            if let explicit = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                return String(explicit.prefix(40))
            }
            return derivedTitle.isEmpty ? "Handoff Script" : derivedTitle
        }()

        let item = ScriptActionItem(
            id: UUID().uuidString,
            name: cleanTitle,
            systemIcon: "terminal",
            commandType: .shell,
            scriptContent: scriptText,
            description: "runway.handoffDraftDesc".localized,
            showNotification: true,
            workingDirectory: workingDir
        )
        addAction(item)
        highlightedActionId = item.id
        return item
    }

    /// Extracts a fenced code block (if present in e.g. an AI reply) or returns the raw text.
    public nonisolated static func extractShellCommand(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let fenceStart = trimmed.range(of: "```") else { return trimmed }
        let afterOpen = trimmed[fenceStart.upperBound...]
        guard let firstNewline = afterOpen.firstIndex(of: "\n") else { return trimmed }
        let bodyStart = afterOpen.index(after: firstNewline)
        guard let fenceEnd = trimmed.range(of: "```", range: bodyStart..<trimmed.endIndex) else {
            return trimmed
        }
        let extracted = trimmed[bodyStart..<fenceEnd.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return extracted.isEmpty ? trimmed : extracted
    }

    public func mount(store: PurahWorkspaceStore) {
        self.boundStore = store
        self.isDecomposed = store._isScriptsDecomposed
        if !store._scriptsEnabledActionIds.isEmpty {
            self.enabledActionIds = store._scriptsEnabledActionIds
        }
        if actions.isEmpty {
            actions = runwayService.actions
        }
    }

    public func unmount(store: PurahWorkspaceStore) {
        save()
        if boundStore === store {
            boundStore = nil
        }
    }
}
