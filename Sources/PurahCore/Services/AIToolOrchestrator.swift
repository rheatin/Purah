import Foundation

/// Immutable record of one tool call executed inside Purah's bounded HTTP tool loop,
/// rendered live during streaming and persisted onto the final assistant `AIChatMessage`.
public struct AIToolInvocationStep: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var qualifiedName: String
    public var displayTitle: String
    public var sourceLabel: String
    public var argumentsSummary: String
    public var resultPreview: String
    public var isError: Bool
    public var durationMs: Int

    public init(
        id: String = UUID().uuidString,
        qualifiedName: String,
        displayTitle: String,
        sourceLabel: String,
        argumentsSummary: String = "",
        resultPreview: String = "",
        isError: Bool = false,
        durationMs: Int = 0
    ) {
        self.id = id
        self.qualifiedName = qualifiedName
        self.displayTitle = displayTitle
        self.sourceLabel = sourceLabel
        self.argumentsSummary = argumentsSummary
        self.resultPreview = resultPreview
        self.isError = isError
        self.durationMs = durationMs
    }

    private enum CodingKeys: String, CodingKey {
        case id, qualifiedName, displayTitle, sourceLabel
        case argumentsSummary, resultPreview, isError, durationMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.qualifiedName = try container.decodeIfPresent(String.self, forKey: .qualifiedName) ?? ""
        self.displayTitle = try container.decodeIfPresent(String.self, forKey: .displayTitle) ?? self.qualifiedName
        self.sourceLabel = try container.decodeIfPresent(String.self, forKey: .sourceLabel) ?? "Workspace"
        self.argumentsSummary = try container.decodeIfPresent(String.self, forKey: .argumentsSummary) ?? ""
        self.resultPreview = try container.decodeIfPresent(String.self, forKey: .resultPreview) ?? ""
        self.isError = try container.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        self.durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs) ?? 0
    }
}

/// Provider-neutral tool schema converted to OpenAI/Ollama or Anthropic wire format at request time.
public struct AIToolSchema: Codable, Equatable, Sendable, Identifiable {
    public var id: String { qualifiedName }

    public let qualifiedName: String
    public let displayTitle: String
    public let sourceLabel: String
    public let description: String
    public let inputSchemaJSON: String
    public let isReadOnly: Bool

    public init(
        qualifiedName: String,
        displayTitle: String,
        sourceLabel: String,
        description: String,
        inputSchemaJSON: String,
        isReadOnly: Bool = true
    ) {
        self.qualifiedName = qualifiedName
        self.displayTitle = displayTitle
        self.sourceLabel = sourceLabel
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
        self.isReadOnly = isReadOnly
    }

    public func parsedInputSchemaObject() -> [String: Any] {
        if let data = inputSchemaJSON.data(using: .utf8),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return PurahMCPClient.normalizeObjectSchema(raw)
        }
        return [
            "type": "object",
            "properties": [String: Any]()
        ]
    }

    public func toOpenAIToolObject() -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": qualifiedName,
                "description": description,
                "parameters": parsedInputSchemaObject()
            ] as [String: Any]
        ]
    }

    public func toAnthropicToolObject() -> [String: Any] {
        [
            "name": qualifiedName,
            "description": description,
            "input_schema": parsedInputSchemaObject()
        ]
    }
}

public struct AIToolCallRequest: Equatable, Sendable {
    public let callId: String
    public let qualifiedName: String
    public let argumentsJSON: String

    public init(callId: String, qualifiedName: String, argumentsJSON: String) {
        self.callId = callId
        self.qualifiedName = qualifiedName
        self.argumentsJSON = argumentsJSON
    }
}

public struct AIToolCallOutcome: Equatable, Sendable {
    public let callId: String
    public let content: String
    public let isError: Bool
    public let step: AIToolInvocationStep

    public init(
        callId: String,
        content: String,
        isError: Bool,
        step: AIToolInvocationStep
    ) {
        self.callId = callId
        self.content = content
        self.isError = isError
        self.step = step
    }
}

/// Active tool-calling session injected into `AIAssistantService` for multi-round HTTP execution.
public struct AIToolExecutionSession: Sendable {
    public static let defaultMaxRounds: Int = 4
    public static let subagentDefaultMaxRounds: Int = 12

    public let maxRounds: Int
    public let tools: [AIToolSchema]
    public let execute: @Sendable (AIToolCallRequest) async -> AIToolCallOutcome
    public let onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)?
    public let onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)?

    public init(
        maxRounds: Int = AIToolExecutionSession.defaultMaxRounds,
        tools: [AIToolSchema],
        execute: @escaping @Sendable (AIToolCallRequest) async -> AIToolCallOutcome,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)? = nil
    ) {
        self.maxRounds = max(1, maxRounds)
        self.tools = tools
        self.execute = execute
        self.onStepStarted = onStepStarted
        self.onStepCompleted = onStepCompleted
    }
}

/// Non-blocking bridge connecting the Main Assistant's lightweight dispatcher tool calls
/// to `AISubagentManager`.
public struct AISubagentToolBridge: Sendable {
    public let dispatchSubagent: @Sendable (_ title: String, _ prompt: String, _ workingDirectory: String?) async -> String
    public let listSubagents: @Sendable () async -> String
    public let cancelSubagent: @Sendable (_ jobId: String) async -> String

    public init(
        dispatchSubagent: @escaping @Sendable (_ title: String, _ prompt: String, _ workingDirectory: String?) async -> String,
        listSubagents: @escaping @Sendable () async -> String,
        cancelSubagent: @escaping @Sendable (_ jobId: String) async -> String
    ) {
        self.dispatchSubagent = dispatchSubagent
        self.listSubagents = listSubagents
        self.cancelSubagent = cancelSubagent
    }
}

/// Assembles Purah's read-only workspace tools and enabled MCP tools when permitted by
/// `AIRoleCapabilityPolicy`, while keeping mutating Pod actions strictly behind `AIActionDraft`
/// user-approval cards. When `allowLocalExecutionTools` is `true` (OpenAI Compatible background
/// subagent mode), also registers local read/write/edit/search/shell tools gated by
/// `AIDestructiveActionPolicy` and `AIPermissionBridge`.
public enum AIToolOrchestrator {
    public static let workspacePodToolName = "purah_read_workspace_pod"
    public static let searchWorkspaceToolName = "purah_search_workspace"
    public static let readFileToolName = "purah_read_file"
    public static let listDirectoryToolName = "purah_list_directory"
    public static let runShellToolName = "purah_run_shell"
    public static let writeFileToolName = "purah_write_file"
    public static let editFileToolName = "purah_edit_file"
    public static let searchFilesToolName = "purah_search_files"

    public static let dispatchSubagentToolName = "purah_dispatch_subagent"
    public static let listSubagentsToolName = "purah_list_subagents"
    public static let cancelSubagentToolName = "purah_cancel_subagent"

    public static let maxFileReadChars = 16_000
    public static let maxShellOutputChars = 16_000
    public static let maxDirectoryEntries = 60

    public typealias WorkspacePodReader = @Sendable (String) async -> PurahAIContextContribution?
    public typealias WorkspaceSearchHandler = @Sendable (_ query: String, _ source: String?, _ limit: Int) async -> String

    private struct RegisteredTool: Sendable {
        let schema: AIToolSchema
        let run: @Sendable (String) async -> (text: String, isError: Bool)
    }

    private final class LockedDataBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private let maxBytes: Int
        private var data = Data()
        private var didTruncate = false

        init(maxBytes: Int = 256 * 1024) {
            self.maxBytes = max(1, maxBytes)
        }

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            guard data.count < maxBytes else {
                didTruncate = true
                return
            }
            let remaining = maxBytes - data.count
            if chunk.count <= remaining {
                data.append(chunk)
            } else {
                data.append(chunk.prefix(remaining))
                didTruncate = true
            }
        }

        func value() -> (data: Data, truncated: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (data, didTruncate)
        }
    }

    private final class LockedFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false

        func set(_ newValue: Bool) {
            lock.lock()
            flag = newValue
            lock.unlock()
        }

        var value: Bool {
            lock.lock()
            defer { lock.unlock() }
            return flag
        }
    }

    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var finished = false
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func set(_ process: Process) {
            lock.lock()
            self.process = process
            self.finished = false
            let alreadyCancelled = cancelled
            lock.unlock()
            if alreadyCancelled {
                // The caller gave up before the process was even registered.
                terminateWithEscalation()
            }
        }

        func markFinished() {
            lock.lock()
            self.finished = true
            self.process = nil
            lock.unlock()
        }

        /// Called from the task's cancellation handler: stop the process tree
        /// now rather than waiting for the command's own timeout.
        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
            terminateWithEscalation()
        }

        func terminateWithEscalation() {
            lock.lock()
            let proc = process
            let isDone = finished
            lock.unlock()
            guard !isDone, let proc, proc.isRunning else { return }
            let pid = proc.processIdentifier
            // The shell is not the command: `zsh -c "npm run dev"` forks, and a
            // SIGTERM to zsh leaves the server running with the pipes open.
            // Children first, then the shell itself.
            let descendants = Self.descendantPIDs(of: pid)
            for child in descendants.reversed() {
                kill(child, SIGTERM)
            }
            proc.terminate()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
                self?.forceKillIfRunning(expectedPID: pid, descendants: descendants)
            }
        }

        private func forceKillIfRunning(expectedPID: pid_t, descendants: [pid_t]) {
            lock.lock()
            let proc = process
            let isDone = finished
            lock.unlock()
            guard !isDone, expectedPID > 0 else { return }
            // Anything that ignored SIGTERM — including children the shell
            // spawned after the snapshot — is collected again before SIGKILL.
            for child in Self.descendantPIDs(of: expectedPID).reversed() {
                kill(child, SIGKILL)
            }
            for child in descendants where child != expectedPID {
                kill(child, SIGKILL)
            }
            if let proc, proc.isRunning, proc.processIdentifier == expectedPID {
                kill(expectedPID, SIGKILL)
            }
        }

        /// Every process spawned under `pid`, depth-first, parents before their
        /// own children (callers reverse the list to kill leaves first).
        static func descendantPIDs(of pid: pid_t) -> [pid_t] {
            var result: [pid_t] = []
            var pending: [pid_t] = [pid]
            while let parent = pending.popLast() {
                var buffer = [pid_t](repeating: 0, count: 256)
                let count = buffer.withUnsafeMutableBytes { raw in
                    proc_listchildpids(parent, raw.baseAddress, Int32(raw.count))
                }
                guard count > 0 else { continue }
                for child in buffer.prefix(Int(count)) where child > 0 && child != parent {
                    result.append(child)
                    pending.append(child)
                }
            }
            return result
        }
    }

    /// Assembles a fast, non-blocking Main Assistant dispatcher session exposing ONLY the 3
    /// subagent control tools (`purah_dispatch_subagent`, `purah_list_subagents`,
    /// `purah_cancel_subagent`) so the Main Assistant delegates heavy work in `<5ms` without
    /// blocking on workspace file or MCP loops. Returns `nil` when `AIRoleCapabilityPolicy`
    /// disallows tools (e.g. `.transform` or `.interpreter` roles).
    public static func buildMainAssistantDispatcherSession(
        role: AIRolePreset?,
        action: AIQuickActionType? = nil,
        subagentBridge: AISubagentToolBridge,
        maxRounds: Int = 3,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)? = nil
    ) -> AIToolExecutionSession? {
        let policy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        guard policy.allowsToolsAndActionDrafts else {
            return nil
        }

        let dispatchSchemaJSON = #"{"type":"object","properties":{"title":{"type":"string","description":"Short human-readable title for the background task (<= 42 chars)."},"prompt":{"type":"string","description":"Complete, self-contained instructions for the background subagent worker."},"workingDirectory":{"type":"string","description":"Optional absolute or ~/ working directory path for the background worker."}},"required":["title","prompt"]}"#
        let dispatchSchema = AIToolSchema(
            qualifiedName: dispatchSubagentToolName,
            displayTitle: "Dispatch Subagent",
            sourceLabel: "Subagent",
            description: "Dispatch a multi-step, codebase, file, research, or workspace task to an isolated background subagent worker and return immediately with the queued/running job ID.",
            inputSchemaJSON: dispatchSchemaJSON,
            isReadOnly: false
        )

        let listSchemaJSON = #"{"type":"object","properties":{}}"#
        let listSchema = AIToolSchema(
            qualifiedName: listSubagentsToolName,
            displayTitle: "List Subagents",
            sourceLabel: "Subagent",
            description: "List active and recently finished background subagent jobs along with their IDs, statuses, and summaries.",
            inputSchemaJSON: listSchemaJSON,
            isReadOnly: true
        )

        let cancelSchemaJSON = #"{"type":"object","properties":{"jobId":{"type":"string","description":"Background subagent job ID to cancel (e.g. sub_a1b2c3)."}},"required":["jobId"]}"#
        let cancelSchema = AIToolSchema(
            qualifiedName: cancelSubagentToolName,
            displayTitle: "Cancel Subagent",
            sourceLabel: "Subagent",
            description: "Cancel a queued or running background subagent job by its job ID.",
            inputSchemaJSON: cancelSchemaJSON,
            isReadOnly: false
        )

        let registered: [RegisteredTool] = [
            RegisteredTool(schema: dispatchSchema) { rawArgsJSON in
                let args = parseArgumentsDictionary(rawArgsJSON)
                let prompt = ((args["prompt"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !prompt.isEmpty else {
                    return ("Missing required 'prompt' argument.", true)
                }
                let rawTitle = ((args["title"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = rawTitle.isEmpty
                    ? AISubagentIntentClassifier.deriveTitle(from: prompt)
                    : rawTitle
                let rawWorkDir = ((args["workingDirectory"] as? String) ?? (args["working_directory"] as? String))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let workDir = (rawWorkDir?.isEmpty == false) ? rawWorkDir : nil
                let response = await subagentBridge.dispatchSubagent(title, prompt, workDir)
                return (response, false)
            },
            RegisteredTool(schema: listSchema) { _ in
                let response = await subagentBridge.listSubagents()
                return (response, false)
            },
            RegisteredTool(schema: cancelSchema) { rawArgsJSON in
                let args = parseArgumentsDictionary(rawArgsJSON)
                let jobId = ((args["jobId"] as? String) ?? (args["job_id"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !jobId.isEmpty else {
                    return ("Missing required 'jobId' argument.", true)
                }
                let response = await subagentBridge.cancelSubagent(jobId)
                return (response, false)
            }
        ]

        return makeExecutionSession(
            registered: registered,
            maxRounds: maxRounds,
            onStepStarted: onStepStarted,
            onStepCompleted: onStepCompleted
        )
    }

    /// Synchronous fast-path builder when zero MCP servers need async discovery.
    public static func buildLocalSession(
        role: AIRolePreset?,
        action: AIQuickActionType? = nil,
        skillConfig: AIBuiltInSkillConfig = AIBuiltInSkillConfig(),
        allowedPaths: Set<String>? = [],
        contextPreferences: AIContextPreferences = AIContextPreferences(),
        workspacePodReader: WorkspacePodReader? = nil,
        workspaceSearchHandler: WorkspaceSearchHandler? = nil,
        maxRounds: Int = AIToolExecutionSession.defaultMaxRounds,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        allowLocalExecutionTools: Bool = false,
        permissionMode: AIExecutionPermissionMode = .smartAuto,
        workingDirectory: String? = nil,
        permissionBridge: AIPermissionBridge = .shared,
        sourceLabel: String? = nil
    ) -> AIToolExecutionSession? {
        assembleSession(
            role: role,
            action: action,
            skillConfig: skillConfig,
            allowedPaths: allowedPaths,
            contextPreferences: contextPreferences,
            discoveredMCPTools: [],
            mcpClient: .shared,
            workspacePodReader: workspacePodReader,
            workspaceSearchHandler: workspaceSearchHandler,
            maxRounds: maxRounds,
            onStepStarted: onStepStarted,
            onStepCompleted: onStepCompleted,
            allowLocalExecutionTools: allowLocalExecutionTools,
            permissionMode: permissionMode,
            workingDirectory: workingDirectory,
            permissionBridge: permissionBridge,
            sourceLabel: sourceLabel
        )
    }

    /// Assembles a bounded `AIToolExecutionSession` when `role` allows tools and at least one
    /// workspace or MCP tool is enabled. Returns `nil` for `.transform` / `.interpreter` roles
    /// or when zero tools are enabled.
    public static func buildSession(
        role: AIRolePreset?,
        action: AIQuickActionType? = nil,
        skillConfig: AIBuiltInSkillConfig = AIBuiltInSkillConfig(),
        allowedPaths: Set<String>? = [],
        contextPreferences: AIContextPreferences = AIContextPreferences(),
        mcpServers: [AIMCPServerConfig] = [],
        mcpClient: PurahMCPClient = .shared,
        workspacePodReader: WorkspacePodReader? = nil,
        workspaceSearchHandler: WorkspaceSearchHandler? = nil,
        maxRounds: Int = AIToolExecutionSession.defaultMaxRounds,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        allowLocalExecutionTools: Bool = false,
        permissionMode: AIExecutionPermissionMode = .smartAuto,
        workingDirectory: String? = nil,
        permissionBridge: AIPermissionBridge = .shared,
        sourceLabel: String? = nil
    ) async -> AIToolExecutionSession? {
        let policy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        guard policy.allowsToolsAndActionDrafts else {
            return nil
        }

        var discoveredMCP: [(AIMCPServerConfig, PurahMCPToolDefinition)] = []
        for server in mcpServers where server.isEnabled {
            let cmd = server.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { continue }
            do {
                let discovered = try await mcpClient.listTools(for: server)
                for mcpTool in discovered {
                    discoveredMCP.append((server, mcpTool))
                }
            } catch {
                DiagnosticLogger.shared.warn(
                    "AI",
                    "Failed to discover MCP tools from '\(server.name)': \(error.localizedDescription)"
                )
            }
        }

        return assembleSession(
            role: role,
            action: action,
            skillConfig: skillConfig,
            allowedPaths: allowedPaths,
            contextPreferences: contextPreferences,
            discoveredMCPTools: discoveredMCP,
            mcpClient: mcpClient,
            workspacePodReader: workspacePodReader,
            workspaceSearchHandler: workspaceSearchHandler,
            maxRounds: maxRounds,
            onStepStarted: onStepStarted,
            onStepCompleted: onStepCompleted,
            allowLocalExecutionTools: allowLocalExecutionTools,
            permissionMode: permissionMode,
            workingDirectory: workingDirectory,
            permissionBridge: permissionBridge,
            sourceLabel: sourceLabel
        )
    }

    private static func assembleSession(
        role: AIRolePreset?,
        action: AIQuickActionType?,
        skillConfig: AIBuiltInSkillConfig,
        allowedPaths: Set<String>?,
        contextPreferences: AIContextPreferences,
        discoveredMCPTools: [(AIMCPServerConfig, PurahMCPToolDefinition)],
        mcpClient: PurahMCPClient,
        workspacePodReader: WorkspacePodReader?,
        workspaceSearchHandler: WorkspaceSearchHandler? = nil,
        maxRounds: Int,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)?,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)?,
        allowLocalExecutionTools: Bool = false,
        permissionMode: AIExecutionPermissionMode = .smartAuto,
        workingDirectory: String? = nil,
        permissionBridge: AIPermissionBridge = .shared,
        sourceLabel: String? = nil
    ) -> AIToolExecutionSession? {
        let policy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        guard policy.allowsToolsAndActionDrafts else {
            return nil
        }

        let normalizedWorkingDir = resolveBaseWorkingDirectory(workingDirectory)
        var registered: [RegisteredTool] = []
        var seenNames = Set<String>()

        func appendTool(_ item: RegisteredTool) {
            guard seenNames.insert(item.schema.qualifiedName).inserted else { return }
            registered.append(item)
        }

        let enabledPodIds = contextPreferences.allEnabledPodIds.sorted()
        if !enabledPodIds.isEmpty, let workspacePodReader {
            let podListText = enabledPodIds.joined(separator: ", ")
            let schemaJSON = """
            {"type":"object","properties":{"podId":{"type":"string","description":"Enabled workspace pod identifier (\(podListText))."}},"required":["podId"]}
            """
            let schema = AIToolSchema(
                qualifiedName: workspacePodToolName,
                displayTitle: "Read Workspace Pod",
                sourceLabel: "Workspace",
                description: "Read live read-only summary and items from an enabled Purah workspace pod (\(podListText)). To create or modify items, propose a purah-action block instead.",
                inputSchemaJSON: schemaJSON,
                isReadOnly: true
            )
            appendTool(RegisteredTool(schema: schema) { rawArgsJSON in
                await executeReadWorkspacePod(
                    rawArgsJSON: rawArgsJSON,
                    contextPreferences: contextPreferences,
                    reader: workspacePodReader
                )
            })
        }

        if let workspaceSearchHandler {
            let searchWorkspaceSchemaJSON = #"{"type":"object","properties":{"query":{"type":"string","description":"Keyword or phrase to search across enabled Purah workspace pods and personal memory."},"source":{"type":"string","description":"Optional source filter: all (default), notes, clipboard, calendar, todo, shelf, scripts, terminal, or memory."},"limit":{"type":"integer","description":"Maximum number of matches to return (1..15, default 8)."}},"required":["query"]}"#
            let searchWorkspaceSchema = AIToolSchema(
                qualifiedName: searchWorkspaceToolName,
                displayTitle: "Search Workspace",
                sourceLabel: "Workspace",
                description: "Deep keyword search across ALL items in enabled Purah workspace pods (Notes, Clipboard, Calendar, Todo, Shelf, Scripts, Terminal) and long-term Personal Memory beyond top-N prompt summaries.",
                inputSchemaJSON: searchWorkspaceSchemaJSON,
                isReadOnly: true
            )
            appendTool(RegisteredTool(schema: searchWorkspaceSchema) { rawArgsJSON in
                await executeSearchWorkspace(
                    rawArgsJSON: rawArgsJSON,
                    handler: workspaceSearchHandler
                )
            })
        }

        if allowLocalExecutionTools || skillConfig.enableFileReadSkill {
            let schemaJSON = allowLocalExecutionTools
                ? #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute, ~/, or relative local file path."}},"required":["path"]}"#
                : #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute or ~/ local file path within approved workspace paths."}},"required":["path"]}"#
            let schema = AIToolSchema(
                qualifiedName: readFileToolName,
                displayTitle: "Read File",
                sourceLabel: "Workspace",
                description: allowLocalExecutionTools
                    ? "Read UTF-8 text from a local file path (capped at 16,000 characters)."
                    : "Read UTF-8 text from an approved local file path (capped at 16,000 characters).",
                inputSchemaJSON: schemaJSON,
                isReadOnly: true
            )
            appendTool(RegisteredTool(schema: schema) { rawArgsJSON in
                executeReadFile(
                    rawArgsJSON: rawArgsJSON,
                    skillConfig: skillConfig,
                    allowedPaths: allowedPaths,
                    allowUnrestrictedLocalPaths: allowLocalExecutionTools,
                    workingDirectory: normalizedWorkingDir
                )
            })
        }

        if allowLocalExecutionTools || skillConfig.enableDirectoryListSkill {
            let schemaJSON = allowLocalExecutionTools
                ? #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute, ~/, or relative local directory path."}},"required":["path"]}"#
                : #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute or ~/ directory path within approved workspace paths."}},"required":["path"]}"#
            let schema = AIToolSchema(
                qualifiedName: listDirectoryToolName,
                displayTitle: "List Directory",
                sourceLabel: "Workspace",
                description: allowLocalExecutionTools
                    ? "List entries inside a local directory path (capped at 60 entries)."
                    : "List entries inside an approved local directory path (capped at 60 entries).",
                inputSchemaJSON: schemaJSON,
                isReadOnly: true
            )
            appendTool(RegisteredTool(schema: schema) { rawArgsJSON in
                executeListDirectory(
                    rawArgsJSON: rawArgsJSON,
                    skillConfig: skillConfig,
                    allowedPaths: allowedPaths,
                    allowUnrestrictedLocalPaths: allowLocalExecutionTools,
                    workingDirectory: normalizedWorkingDir
                )
            })
        }

        if allowLocalExecutionTools {
            let shellSchemaJSON = #"{"type":"object","properties":{"command":{"type":"string","description":"Shell command to run via /bin/zsh -c."},"workingDirectory":{"type":"string","description":"Optional working directory path (absolute, ~/, or relative to session working directory)."},"timeoutSeconds":{"type":"integer","description":"Command timeout in seconds (1..60, default 30)."}},"required":["command"]}"#
            let shellSchema = AIToolSchema(
                qualifiedName: runShellToolName,
                displayTitle: "Run Shell",
                sourceLabel: "Shell",
                description: "Execute a shell command via /bin/zsh -c and return stdout/stderr output (capped at 16,000 characters). Destructive commands may require user approval.",
                inputSchemaJSON: shellSchemaJSON,
                isReadOnly: false
            )
            appendTool(RegisteredTool(schema: shellSchema) { rawArgsJSON in
                await executeRunShell(
                    rawArgsJSON: rawArgsJSON,
                    defaultWorkingDirectory: normalizedWorkingDir,
                    permissionMode: permissionMode,
                    permissionBridge: permissionBridge,
                    sourceLabel: sourceLabel
                )
            })

            let writeSchemaJSON = #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute, ~/, or relative file path to write."},"content":{"type":"string","description":"Complete UTF-8 file content to write atomically."}},"required":["path","content"]}"#
            let writeSchema = AIToolSchema(
                qualifiedName: writeFileToolName,
                displayTitle: "Write File",
                sourceLabel: "Workspace",
                description: "Create parent directories if needed and atomically write UTF-8 text to a local file.",
                inputSchemaJSON: writeSchemaJSON,
                isReadOnly: false
            )
            appendTool(RegisteredTool(schema: writeSchema) { rawArgsJSON in
                await executeWriteFile(
                    rawArgsJSON: rawArgsJSON,
                    defaultWorkingDirectory: normalizedWorkingDir,
                    permissionMode: permissionMode,
                    permissionBridge: permissionBridge,
                    sourceLabel: sourceLabel
                )
            })

            let editSchemaJSON = #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute, ~/, or relative file path to edit."},"oldText":{"type":"string","description":"Exact existing text to replace."},"newText":{"type":"string","description":"Replacement text."},"replaceAll":{"type":"boolean","description":"Replace all occurrences when true; otherwise requires a unique match (default false)."}},"required":["path","oldText","newText"]}"#
            let editSchema = AIToolSchema(
                qualifiedName: editFileToolName,
                displayTitle: "Edit File",
                sourceLabel: "Workspace",
                description: "Perform exact string replacement inside an existing UTF-8 file and write back atomically.",
                inputSchemaJSON: editSchemaJSON,
                isReadOnly: false
            )
            appendTool(RegisteredTool(schema: editSchema) { rawArgsJSON in
                await executeEditFile(
                    rawArgsJSON: rawArgsJSON,
                    defaultWorkingDirectory: normalizedWorkingDir,
                    permissionMode: permissionMode,
                    permissionBridge: permissionBridge,
                    sourceLabel: sourceLabel
                )
            })

            let searchSchemaJSON = #"{"type":"object","properties":{"pattern":{"type":"string","description":"Search pattern (regex supported by ripgrep; case-insensitive substring fallback if rg is unavailable)."},"path":{"type":"string","description":"Optional directory or file path to search (defaults to session working directory or ~)."},"glob":{"type":"string","description":"Optional filename glob filter (e.g. '*.swift')."}},"required":["pattern"]}"#
            let searchSchema = AIToolSchema(
                qualifiedName: searchFilesToolName,
                displayTitle: "Search Files",
                sourceLabel: "Workspace",
                description: "Read-only search across local files using ripgrep when available (with a bounded Swift fallback).",
                inputSchemaJSON: searchSchemaJSON,
                isReadOnly: true
            )
            appendTool(RegisteredTool(schema: searchSchema) { rawArgsJSON in
                await executeSearchFiles(
                    rawArgsJSON: rawArgsJSON,
                    defaultWorkingDirectory: normalizedWorkingDir
                )
            })
        }

        let sortedMCPTools = discoveredMCPTools.sorted { lhs, rhs in
            if lhs.1.qualifiedName != rhs.1.qualifiedName {
                return lhs.1.qualifiedName < rhs.1.qualifiedName
            }
            return lhs.0.id < rhs.0.id
        }

        for (server, mcpTool) in sortedMCPTools {
            let schema = AIToolSchema(
                qualifiedName: mcpTool.qualifiedName,
                displayTitle: mcpTool.toolName,
                sourceLabel: mcpTool.serverName,
                description: mcpTool.description.isEmpty
                    ? "MCP tool '\(mcpTool.toolName)' on server '\(mcpTool.serverName)'."
                    : mcpTool.description,
                inputSchemaJSON: mcpTool.inputSchemaJSON,
                isReadOnly: mcpTool.isReadOnly
            )
            let capturedServer = server
            let rawToolName = mcpTool.toolName
            appendTool(RegisteredTool(schema: schema) { rawArgsJSON in
                do {
                    let callResult = try await mcpClient.callTool(
                        server: capturedServer,
                        toolName: rawToolName,
                        argumentsJSON: rawArgsJSON
                    )
                    return (callResult.contentText, callResult.isError)
                } catch {
                    return ("MCP tool error: \(error.localizedDescription)", true)
                }
            })
        }

        guard !registered.isEmpty else {
            return nil
        }

        return makeExecutionSession(
            registered: registered,
            maxRounds: maxRounds,
            onStepStarted: onStepStarted,
            onStepCompleted: onStepCompleted
        )
    }

    private static func makeExecutionSession(
        registered: [RegisteredTool],
        maxRounds: Int,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)?,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)?
    ) -> AIToolExecutionSession {
        let lookup = Dictionary(uniqueKeysWithValues: registered.map { ($0.schema.qualifiedName, $0) })
        let schemas = registered.map(\.schema)

        return AIToolExecutionSession(
            maxRounds: maxRounds,
            tools: schemas,
            execute: { call in
                let startedAt = Date()
                let argsSummary = summarizeArguments(call.argumentsJSON)

                guard let target = lookup[call.qualifiedName] else {
                    let msg = "Unknown tool '\(call.qualifiedName)'."
                    let step = AIToolInvocationStep(
                        id: call.callId,
                        qualifiedName: call.qualifiedName,
                        displayTitle: call.qualifiedName,
                        sourceLabel: "Workspace",
                        argumentsSummary: argsSummary,
                        resultPreview: msg,
                        isError: true,
                        durationMs: 0
                    )
                    onStepCompleted?(step)
                    return AIToolCallOutcome(
                        callId: call.callId,
                        content: msg,
                        isError: true,
                        step: step
                    )
                }

                let inFlightStep = AIToolInvocationStep(
                    id: call.callId,
                    qualifiedName: target.schema.qualifiedName,
                    displayTitle: target.schema.displayTitle,
                    sourceLabel: target.schema.sourceLabel,
                    argumentsSummary: argsSummary,
                    resultPreview: "",
                    isError: false,
                    durationMs: 0
                )
                onStepStarted?(inFlightStep)

                let output = await target.run(call.argumentsJSON)
                let elapsedMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
                let outputCap = target.schema.qualifiedName == runShellToolName ? maxShellOutputChars : maxFileReadChars
                let boundedContent = PurahMCPClient.capOutput(output.text, maxChars: outputCap)
                let preview = makeResultPreview(boundedContent)

                let completedStep = AIToolInvocationStep(
                    id: call.callId,
                    qualifiedName: target.schema.qualifiedName,
                    displayTitle: target.schema.displayTitle,
                    sourceLabel: target.schema.sourceLabel,
                    argumentsSummary: argsSummary,
                    resultPreview: preview,
                    isError: output.isError,
                    durationMs: elapsedMs
                )
                onStepCompleted?(completedStep)

                return AIToolCallOutcome(
                    callId: call.callId,
                    content: boundedContent,
                    isError: output.isError,
                    step: completedStep
                )
            },
            onStepStarted: onStepStarted,
            onStepCompleted: onStepCompleted
        )
    }

    // MARK: - Path Helpers

    private static func resolveBaseWorkingDirectory(_ workingDirectory: String?) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let raw = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return home
        }
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        return URL(fileURLWithPath: home).appendingPathComponent(expanded).standardizedFileURL.path
    }

    private static func resolveLocalPath(_ rawPath: String, workingDirectory: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        return URL(fileURLWithPath: workingDirectory).appendingPathComponent(expanded).standardizedFileURL.path
    }

    // MARK: - Workspace & File Tools

    private static func executeReadWorkspacePod(
        rawArgsJSON: String,
        contextPreferences: AIContextPreferences,
        reader: WorkspacePodReader
    ) async -> (text: String, isError: Bool) {
        let args = parseArgumentsDictionary(rawArgsJSON)
        let rawPodId = ((args["podId"] as? String) ?? (args["pod_id"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPodId.isEmpty else {
            return ("Missing required 'podId' argument.", true)
        }

        let canonicalPodId: String = {
            if rawPodId.lowercased() == "reminders" { return "todo" }
            return rawPodId
        }()

        guard contextPreferences.isPluginEnabled(canonicalPodId) else {
            return ("Workspace pod '\(rawPodId)' is not enabled for AI context access.", true)
        }

        guard let contribution = await reader(canonicalPodId), !contribution.isEmpty else {
            return ("Workspace pod '\(canonicalPodId)' currently has no items to report.", false)
        }

        var lines: [String] = []
        let heading = contribution.displayTitle.isEmpty ? contribution.podId : contribution.displayTitle
        lines.append("\(heading) [\(contribution.podId)]")
        let formatted = AIContextFormatter.pluginContributionLines(contribution)
        for item in formatted {
            lines.append("- \(item)")
        }
        return (lines.joined(separator: "\n"), false)
    }

    private static func executeSearchWorkspace(
        rawArgsJSON: String,
        handler: WorkspaceSearchHandler
    ) async -> (text: String, isError: Bool) {
        let args = parseArgumentsDictionary(rawArgsJSON)
        let query = ((args["query"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return ("Missing required 'query' argument.", true)
        }

        let rawSource = (args["source"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedSource: String? = {
            guard let rawSource, !rawSource.isEmpty else { return nil }
            if rawSource == "reminders" { return "todo" }
            return rawSource
        }()

        let rawLimit = (args["limit"] as? Int)
            ?? (args["limit"] as? NSNumber)?.intValue
            ?? 8
        let clampedLimit = min(15, max(1, rawLimit))

        let output = await handler(query, normalizedSource, clampedLimit)
        return (output, false)
    }

    private static func executeReadFile(
        rawArgsJSON: String,
        skillConfig: AIBuiltInSkillConfig,
        allowedPaths: Set<String>?,
        allowUnrestrictedLocalPaths: Bool,
        workingDirectory: String
    ) -> (text: String, isError: Bool) {
        if !allowUnrestrictedLocalPaths && !skillConfig.enableFileReadSkill {
            return ("Built-in file reading skill is disabled.", true)
        }
        let args = parseArgumentsDictionary(rawArgsJSON)
        let rawPath = ((args["path"] as? String) ?? (args["filePath"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            return ("Missing required 'path' argument.", true)
        }

        let expandedPath = allowUnrestrictedLocalPaths
            ? resolveLocalPath(rawPath, workingDirectory: workingDirectory)
            : (rawPath as NSString).expandingTildeInPath

        if !allowUnrestrictedLocalPaths {
            guard AIAssistantService.isPathPermitted(expandedPath, allowedPaths: allowedPaths) else {
                return ("Permission denied: '\(rawPath)' is outside approved workspace paths.", true)
            }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDir) else {
            return ("File not found: '\(rawPath)'.", true)
        }
        guard !isDir.boolValue else {
            return ("Path '\(rawPath)' is a directory; use \(listDirectoryToolName) instead.", true)
        }

        let url = URL(fileURLWithPath: expandedPath)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ("Unable to open file '\(rawPath)'.", true)
        }
        defer { try? handle.close() }

        guard let data = try? handle.read(upToCount: 65_536) else {
            return ("Unable to read bytes from '\(rawPath)'.", true)
        }
        if data.isEmpty {
            return ("(Empty file)", false)
        }
        guard let decoded = decodeUTF8TrimmingTrailingIncompleteSequence(data) else {
            return ("File '\(rawPath)' is binary and cannot be read as UTF-8 text.", true)
        }
        return (PurahMCPClient.capOutput(decoded, maxChars: maxFileReadChars), false)
    }

    private static func decodeUTF8TrimmingTrailingIncompleteSequence(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        guard data.count > 1 else { return nil }
        for dropCount in 1...min(3, data.count - 1) {
            let tailStart = data.index(data.endIndex, offsetBy: -dropCount)
            let leadByte = data[tailStart]
            let isValidLeadingByte = ((leadByte & 0b1110_0000) == 0b1100_0000 && dropCount < 2)
                || ((leadByte & 0b1111_0000) == 0b1110_0000 && dropCount < 3)
                || ((leadByte & 0b1111_1000) == 0b1111_0000 && dropCount < 4)
            guard isValidLeadingByte else { continue }
            let restAreContinuations = data[data.index(after: tailStart)...].allSatisfy {
                ($0 & 0b1100_0000) == 0b1000_0000
            }
            guard restAreContinuations else { continue }
            if let text = String(data: data[..<tailStart], encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    private static func executeListDirectory(
        rawArgsJSON: String,
        skillConfig: AIBuiltInSkillConfig,
        allowedPaths: Set<String>?,
        allowUnrestrictedLocalPaths: Bool,
        workingDirectory: String
    ) -> (text: String, isError: Bool) {
        if !allowUnrestrictedLocalPaths && !skillConfig.enableDirectoryListSkill {
            return ("Built-in directory listing skill is disabled.", true)
        }
        let args = parseArgumentsDictionary(rawArgsJSON)
        let rawPath = ((args["path"] as? String) ?? (args["directory"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            return ("Missing required 'path' argument.", true)
        }

        let expandedPath = allowUnrestrictedLocalPaths
            ? resolveLocalPath(rawPath, workingDirectory: workingDirectory)
            : (rawPath as NSString).expandingTildeInPath

        if !allowUnrestrictedLocalPaths {
            guard AIAssistantService.isPathPermitted(expandedPath, allowedPaths: allowedPaths) else {
                return ("Permission denied: '\(rawPath)' is outside approved workspace paths.", true)
            }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDir), isDir.boolValue else {
            return ("Directory not found: '\(rawPath)'.", true)
        }

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: expandedPath) else {
            return ("Unable to list directory '\(rawPath)'.", true)
        }
        let sorted = entries.sorted()
        if sorted.isEmpty {
            return ("(Empty directory)", false)
        }
        let limited = Array(sorted.prefix(maxDirectoryEntries))
        var body = limited.joined(separator: "\n")
        if sorted.count > maxDirectoryEntries {
            body += "\n… (\(sorted.count - maxDirectoryEntries) more entries)"
        }
        return (body, false)
    }

    // MARK: - Local Execution Tools (Subagent Mode)

    private static func executeRunShell(
        rawArgsJSON: String,
        defaultWorkingDirectory: String,
        permissionMode: AIExecutionPermissionMode,
        permissionBridge: AIPermissionBridge,
        sourceLabel: String? = nil
    ) async -> (text: String, isError: Bool) {
        let args = parseArgumentsDictionary(rawArgsJSON)
        let command = ((args["command"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            return ("Missing required 'command' argument.", true)
        }

        if let eval = AIDestructiveActionPolicy.requiresApproval(
            toolName: "bash",
            command: command,
            mode: permissionMode
        ) {
            let decision = await permissionBridge.requestInProcessApproval(
                toolName: "Bash",
                commandPreview: command,
                context: eval.reason,
                isDestructive: eval.isDestructive,
                sessionApprovalKey: eval.approvalKey,
                sourceLabel: sourceLabel
            )
            if decision == .deny {
                return ("Action declined by user in Purah.", true)
            }
        }

        let requestedDir = ((args["workingDirectory"] as? String) ?? (args["working_directory"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cwdPath: String = {
            if let requestedDir, !requestedDir.isEmpty {
                return resolveLocalPath(requestedDir, workingDirectory: defaultWorkingDirectory)
            }
            return defaultWorkingDirectory
        }()

        let rawTimeout = (args["timeoutSeconds"] as? Int)
            ?? (args["timeoutSeconds"] as? NSNumber)?.intValue
            ?? 30
        let timeoutSeconds = min(60, max(1, rawTimeout))

        let result = await runProcessCapture(
            executablePath: "/bin/zsh",
            arguments: ["-c", command],
            workingDirectory: cwdPath,
            timeoutSeconds: TimeInterval(timeoutSeconds)
        )

        if result.timedOut {
            var message = "Command timed out after \(timeoutSeconds)s."
            if !result.output.isEmpty {
                message += "\n\nPartial output:\n\(result.output)"
            }
            return (PurahMCPClient.capOutput(message, maxChars: maxShellOutputChars), true)
        }

        if result.exitCode != 0 {
            let body = result.output.isEmpty ? "(No output)" : result.output
            let message = "exitCode: \(result.exitCode)\n\(body)"
            return (PurahMCPClient.capOutput(message, maxChars: maxShellOutputChars), true)
        }

        let body = result.output.isEmpty ? "(Command completed with no output)" : result.output
        return (PurahMCPClient.capOutput(body, maxChars: maxShellOutputChars), false)
    }

    /// Executes a user-approved `.shell` action draft with full cancellation & process-tree cleanup.
    public static func executeShellDraft(
        command: String,
        workingDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        timeoutSeconds: TimeInterval = 30
    ) async -> (succeeded: Bool, output: String) {
        let result = await runProcessCapture(
            executablePath: "/bin/zsh",
            arguments: ["-c", command],
            workingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds
        )
        if result.timedOut {
            return (false, "Command timed out after \(Int(timeoutSeconds))s.")
        }
        if result.exitCode != 0 {
            let body = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, body.isEmpty ? "exitCode: \(result.exitCode)" : "exitCode \(result.exitCode): \(body)")
        }
        return (true, result.output)
    }

    private static func executeWriteFile(
        rawArgsJSON: String,
        defaultWorkingDirectory: String,
        permissionMode: AIExecutionPermissionMode,
        permissionBridge: AIPermissionBridge,
        sourceLabel: String? = nil
    ) async -> (text: String, isError: Bool) {
        let args = parseArgumentsDictionary(rawArgsJSON)
        let rawPath = ((args["path"] as? String) ?? (args["filePath"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            return ("Missing required 'path' argument.", true)
        }
        guard let content = args["content"] as? String else {
            return ("Missing required 'content' argument.", true)
        }

        let expandedPath = resolveLocalPath(rawPath, workingDirectory: defaultWorkingDirectory)
        let canonicalTargetPath = AIDestructiveActionPolicy.canonicalPath(for: expandedPath)

        if let eval = AIDestructiveActionPolicy.requiresApproval(
            toolName: "write",
            path: canonicalTargetPath,
            mode: permissionMode
        ) {
            let decision = await permissionBridge.requestInProcessApproval(
                toolName: "Write",
                commandPreview: expandedPath,
                context: eval.reason,
                isDestructive: eval.isDestructive,
                sessionApprovalKey: eval.approvalKey,
                sourceLabel: sourceLabel
            )
            if decision == .deny {
                return ("Action declined by user in Purah.", true)
            }
        }

        let fileURL = URL(fileURLWithPath: expandedPath)
        let parentURL = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
            let data = Data(content.utf8)
            try data.write(to: fileURL, options: .atomic)
            return ("Wrote \(data.count) bytes to '\(expandedPath)'.", false)
        } catch {
            return ("Failed to write '\(expandedPath)': \(error.localizedDescription)", true)
        }
    }

    private static func executeEditFile(
        rawArgsJSON: String,
        defaultWorkingDirectory: String,
        permissionMode: AIExecutionPermissionMode,
        permissionBridge: AIPermissionBridge,
        sourceLabel: String? = nil
    ) async -> (text: String, isError: Bool) {
        let args = parseArgumentsDictionary(rawArgsJSON)
        let rawPath = ((args["path"] as? String) ?? (args["filePath"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            return ("Missing required 'path' argument.", true)
        }
        guard let oldText = args["oldText"] as? String, !oldText.isEmpty else {
            return ("Missing required non-empty 'oldText' argument.", true)
        }
        guard let newText = args["newText"] as? String else {
            return ("Missing required 'newText' argument.", true)
        }
        let replaceAll = (args["replaceAll"] as? Bool) ?? false

        let expandedPath = resolveLocalPath(rawPath, workingDirectory: defaultWorkingDirectory)
        let canonicalTargetPath = AIDestructiveActionPolicy.canonicalPath(for: expandedPath)

        if let eval = AIDestructiveActionPolicy.requiresApproval(
            toolName: "edit",
            path: canonicalTargetPath,
            mode: permissionMode
        ) {
            let decision = await permissionBridge.requestInProcessApproval(
                toolName: "Edit",
                commandPreview: expandedPath,
                context: eval.reason,
                isDestructive: eval.isDestructive,
                sessionApprovalKey: eval.approvalKey,
                sourceLabel: sourceLabel
            )
            if decision == .deny {
                return ("Action declined by user in Purah.", true)
            }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDir) else {
            return ("File not found: '\(expandedPath)'.", true)
        }
        guard !isDir.boolValue else {
            return ("Path '\(expandedPath)' is a directory.", true)
        }

        let fileURL = URL(fileURLWithPath: expandedPath)
        let existing: String
        do {
            existing = try String(contentsOf: fileURL, encoding: .utf8)
        } catch {
            return ("Unable to read UTF-8 file '\(expandedPath)': \(error.localizedDescription)", true)
        }

        var occurrences = 0
        var searchStart = existing.startIndex
        while let range = existing.range(of: oldText, range: searchStart..<existing.endIndex) {
            occurrences += 1
            searchStart = range.upperBound
        }

        if occurrences == 0 {
            return ("'oldText' was not found in '\(expandedPath)'.", true)
        }
        if !replaceAll && occurrences > 1 {
            return ("Found \(occurrences) occurrences of 'oldText' in '\(expandedPath)'. Provide more surrounding context or set replaceAll=true.", true)
        }

        let updated: String
        let replacedCount: Int
        if replaceAll {
            updated = existing.replacingOccurrences(of: oldText, with: newText)
            replacedCount = occurrences
        } else {
            if let firstRange = existing.range(of: oldText) {
                var copy = existing
                copy.replaceSubrange(firstRange, with: newText)
                updated = copy
                replacedCount = 1
            } else {
                return ("'oldText' was not found in '\(expandedPath)'.", true)
            }
        }

        do {
            try Data(updated.utf8).write(to: fileURL, options: .atomic)
            return ("Replaced \(replacedCount) occurrence(s) in '\(expandedPath)'.", false)
        } catch {
            return ("Failed to write updated content to '\(expandedPath)': \(error.localizedDescription)", true)
        }
    }

    private static func executeSearchFiles(
        rawArgsJSON: String,
        defaultWorkingDirectory: String
    ) async -> (text: String, isError: Bool) {
        let args = parseArgumentsDictionary(rawArgsJSON)
        let pattern = ((args["pattern"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else {
            return ("Missing required 'pattern' argument.", true)
        }

        let rawPath = (args["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetPath: String = {
            if let rawPath, !rawPath.isEmpty {
                return resolveLocalPath(rawPath, workingDirectory: defaultWorkingDirectory)
            }
            return defaultWorkingDirectory
        }()

        let globFilter = (args["glob"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let globFilter,
           globFilter.contains("\0") || globFilter.contains("\n") || globFilter.contains("\r") {
            return ("Invalid 'glob' filter: control characters are not allowed.", true)
        }

        guard FileManager.default.fileExists(atPath: targetPath) else {
            return ("Search path not found: '\(targetPath)'.", true)
        }

        if let rgPath = AIAssistantService.locateExecutable(named: "rg") {
            var rgArgs = [
                "--line-number",
                "--no-heading",
                "--max-count", "50",
                "--max-filesize", "1M"
            ]
            if let globFilter, !globFilter.isEmpty {
                rgArgs.append("--glob=\(globFilter)")
            }
            rgArgs.append(contentsOf: ["--", pattern, targetPath])

            let result = await runProcessCapture(
                executablePath: rgPath,
                arguments: rgArgs,
                workingDirectory: defaultWorkingDirectory,
                timeoutSeconds: 20
            )
            if result.timedOut {
                return ("Search timed out.", true)
            }
            if result.exitCode == 1 && result.output.isEmpty {
                return ("No matches found.", false)
            }
            if result.exitCode > 1 {
                return (PurahMCPClient.capOutput("Search error (exitCode \(result.exitCode)):\n\(result.output)", maxChars: maxFileReadChars), true)
            }
            return (PurahMCPClient.capOutput(result.output.isEmpty ? "No matches found." : result.output, maxChars: maxFileReadChars), false)
        }

        // Bounded Swift fallback when `rg` is not installed.
        let fallbackResult = fallbackSearchFiles(
            pattern: pattern,
            targetPath: targetPath,
            globFilter: globFilter,
            maxFiles: 200,
            maxMatches: 60
        )
        return (PurahMCPClient.capOutput(fallbackResult, maxChars: maxFileReadChars), false)
    }

    private static func fallbackSearchFiles(
        pattern: String,
        targetPath: String,
        globFilter: String?,
        maxFiles: Int,
        maxMatches: Int
    ) -> String {
        let fm = FileManager.default
        let lowerPattern = pattern.lowercased()
        let globRegex: NSRegularExpression? = {
            guard let glob = globFilter, !glob.isEmpty else { return nil }
            let escaped = NSRegularExpression.escapedPattern(for: glob)
                .replacingOccurrences(of: #"\*"#, with: ".*")
                .replacingOccurrences(of: #"\?"#, with: ".")
            return try? NSRegularExpression(pattern: "^\(escaped)$", options: [.caseInsensitive])
        }()

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: targetPath, isDirectory: &isDir) else {
            return "No matches found."
        }

        var filesToScan: [URL] = []
        if isDir.boolValue {
            let rootURL = URL(fileURLWithPath: targetPath)
            if let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) {
                for case let url as URL in enumerator {
                    if filesToScan.count >= maxFiles { break }
                    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                          values.isRegularFile == true else { continue }
                    if let size = values.fileSize, size > 1_048_576 { continue }
                    if let globRegex {
                        let name = url.lastPathComponent
                        let range = NSRange(location: 0, length: (name as NSString).length)
                        guard globRegex.firstMatch(in: name, range: range) != nil else { continue }
                    }
                    filesToScan.append(url)
                }
            }
        } else {
            filesToScan.append(URL(fileURLWithPath: targetPath))
        }

        var matches: [String] = []
        for fileURL in filesToScan {
            if matches.count >= maxMatches { break }
            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let lines = text.components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() {
                if line.lowercased().contains(lowerPattern) {
                    matches.append("\(fileURL.path):\(index + 1):\(line)")
                    if matches.count >= maxMatches { break }
                }
            }
        }

        if matches.isEmpty {
            return "No matches found."
        }
        return matches.joined(separator: "\n")
    }

    private struct ProcessCaptureResult: Sendable {
        let exitCode: Int32
        let output: String
        let timedOut: Bool
    }

    private static func runProcessCapture(
        executablePath: String,
        arguments: [String],
        workingDirectory: String,
        timeoutSeconds: TimeInterval
    ) async -> ProcessCaptureResult {
        guard let safeExecutable = ProcessLaunchSanitizer.executablePath(executablePath) else {
            return ProcessCaptureResult(exitCode: -1, output: "Invalid executable path: \(executablePath)", timedOut: false)
        }
        let safeArgs = ProcessLaunchSanitizer.argumentList(arguments)

        let box = ProcessBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if box.isCancelled {
                        continuation.resume(returning: ProcessCaptureResult(exitCode: -1, output: "Command cancelled.", timedOut: false))
                        return
                    }
                    let process = Process()

                    process.executableURL = URL(fileURLWithPath: safeExecutable)
                    process.arguments = safeArgs
                    process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)

                    var env = ProcessInfo.processInfo.environment
                    env["PATH"] = AIAssistantService.augmentedProcessPATH(baseEnvironment: env)
                    env["TERM"] = "dumb"
                    env["NO_COLOR"] = "1"
                    process.environment = ProcessLaunchSanitizer.environment(env)

                    let stdinPipe = Pipe()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardInput = stdinPipe
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    try? stdinPipe.fileHandleForWriting.close()

                    let maxCaptureBytes = 256 * 1024
                    let stdoutBuffer = LockedDataBuffer(maxBytes: maxCaptureBytes)
                    let stderrBuffer = LockedDataBuffer(maxBytes: maxCaptureBytes)
                    let timedOutFlag = LockedFlag()
                    var timer: DispatchSourceTimer?

                    defer {
                        box.markFinished()
                        timer?.cancel()
                        try? stdoutPipe.fileHandleForReading.close()
                        try? stderrPipe.fileHandleForReading.close()
                        try? stdoutPipe.fileHandleForWriting.close()
                        try? stderrPipe.fileHandleForWriting.close()
                        try? stdinPipe.fileHandleForReading.close()
                    }

                    do {
                        if box.isCancelled {
                            continuation.resume(returning: ProcessCaptureResult(exitCode: -1, output: "Command cancelled.", timedOut: false))
                            return
                        }
                        try process.run()
                        box.set(process)

                        let readGroup = DispatchGroup()
                        readGroup.enter()
                        DispatchQueue.global(qos: .utility).async {
                            defer { readGroup.leave() }
                            let handle = stdoutPipe.fileHandleForReading
                            while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
                                stdoutBuffer.append(chunk)
                            }
                        }
                        readGroup.enter()
                        DispatchQueue.global(qos: .utility).async {
                            defer { readGroup.leave() }
                            let handle = stderrPipe.fileHandleForReading
                            while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
                                stderrBuffer.append(chunk)
                            }
                        }

                        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
                        source.setEventHandler {
                            timedOutFlag.set(true)
                            box.terminateWithEscalation()
                        }
                        source.schedule(deadline: .now() + timeoutSeconds)
                        source.resume()
                        timer = source
                        process.waitUntilExit()
                        box.markFinished()
                        _ = readGroup.wait(timeout: .now() + 2)
                        let outCapture = stdoutBuffer.value()
                        let errCapture = stderrBuffer.value()
                        var outText = decodeUTF8TrimmingTrailingIncompleteSequence(outCapture.data)
                            ?? String(decoding: outCapture.data, as: UTF8.self)
                        var errText = decodeUTF8TrimmingTrailingIncompleteSequence(errCapture.data)
                            ?? String(decoding: errCapture.data, as: UTF8.self)
                        if outCapture.truncated {
                            outText += "\n[Output truncated at 256 KiB limit]"
                        }
                        if errCapture.truncated {
                            errText += "\n[Stderr truncated at 256 KiB limit]"
                        }
                        let combined: String = {
                            if !outText.isEmpty && !errText.isEmpty {
                                return outText + "\n" + errText
                            }
                            return outText.isEmpty ? errText : outText
                        }()
                        let trimmed = AIAssistantService.stripANSIEscapeSequences(combined)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(returning: ProcessCaptureResult(
                            exitCode: process.terminationStatus,
                            output: trimmed,
                            timedOut: timedOutFlag.value
                        ))
                    } catch {
                        continuation.resume(returning: ProcessCaptureResult(
                            exitCode: -1,
                            output: "Failed to launch process: \(error.localizedDescription)",
                            timedOut: false
                        ))
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    // MARK: - Argument & Preview Helpers

    private static func parseArgumentsDictionary(_ rawJSON: String) -> [String: Any] {
        let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    public static func summarizeArguments(_ rawJSON: String, maxChars: Int = 72) -> String {
        let dict = parseArgumentsDictionary(rawJSON)
        if !dict.isEmpty {
            let pairs = dict.keys.sorted().compactMap { key -> String? in
                guard let val = dict[key] else { return nil }
                if let str = val as? String {
                    let clean = str.replacingOccurrences(of: "\n", with: " ")
                    return "\(key): \(clean)"
                } else if let num = val as? NSNumber {
                    return "\(key): \(num)"
                }
                return key
            }
            let joined = pairs.joined(separator: ", ")
            if joined.count > maxChars {
                return String(joined.prefix(maxChars - 1)) + "…"
            }
            return joined
        }
        let collapsed = rawJSON
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed == "{}" { return "" }
        return collapsed.count > maxChars ? String(collapsed.prefix(maxChars - 1)) + "…" : collapsed
    }

    public static func makeResultPreview(_ content: String, maxChars: Int = 180) -> String {
        let lines = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "(No output)" }
        let twoLines = lines.prefix(2).joined(separator: "\n")
        if twoLines.count > maxChars {
            return String(twoLines.prefix(maxChars - 1)) + "…"
        }
        return twoLines
    }
}

/// Scores discovered `SKILL.md` skills against the active window metadata, URL, and prompt text,
/// surfacing up to `limit` high-signal recommendations and returning `[]` when unrelated.
public enum LocalSkillMatcher {
    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "use", "when", "from", "into", "this", "that",
        "what", "where", "which", "while", "your", "have", "will", "should", "could",
        "would", "make", "made", "only", "also", "more", "most", "some", "such",
        "than", "then", "them", "they", "their", "there", "these", "those", "about",
        "after", "before", "over", "under", "between", "through", "during", "without",
        "within", "across", "every", "each", "other", "another", "first", "last",
        "file", "files", "code", "text", "user", "tool", "tools", "help", "please",
        "app", "com", "org", "net", "io", "www", "http", "https", "html", "main",
        "window", "view", "page", "open", "read", "write", "run", "build", "check"
    ]

    private static let appAffinityKeywords: [String: [String]] = [
        "xcode": ["swift", "ios", "macos", "apple"],
        "com.apple.dt.xcode": ["swift", "ios", "macos", "apple"],
        "terminal": ["cli", "shell", "bash", "git"],
        "iterm": ["cli", "shell", "bash", "git"],
        "figma": ["design", "ui", "animate", "animation"]
    ]

    public static func recommendedSkills(
        from skills: [AILocalSkill],
        screenContext: AmbientScreenContext?,
        inputText: String,
        limit: Int = 3,
        activeSkill: AILocalSkill? = nil
    ) -> [AILocalSkill] {
        guard limit > 0, !skills.isEmpty else { return [] }

        let contextSignals = collectSignals(screenContext: screenContext, inputText: inputText)
        guard !contextSignals.tokens.isEmpty || !contextSignals.rawLowercased.isEmpty else {
            return []
        }

        var scored: [(skill: AILocalSkill, score: Int)] = []

        for skill in skills where skill.isEnabled {
            if let activeSkill, (skill.id == activeSkill.id || skill.trigger == activeSkill.trigger) {
                continue
            }

            let score = scoreSkill(skill, against: contextSignals)
            if score > 0 {
                scored.append((skill, score))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.skill.trigger.lowercased() < rhs.skill.trigger.lowercased()
        }

        return Array(scored.prefix(limit).map(\.skill))
    }

    private struct ContextSignals {
        let tokens: Set<String>
        let rawLowercased: String
    }

    private static func collectSignals(
        screenContext: AmbientScreenContext?,
        inputText: String
    ) -> ContextSignals {
        var tokens = Set<String>()
        var rawParts: [String] = []

        if let ctx = screenContext, ctx.level != .none {
            let fields = [ctx.appName, ctx.bundleIdentifier, ctx.windowTitle, ctx.browserURL].compactMap { $0 }
            for field in fields where !field.isEmpty {
                let lower = field.lowercased()
                rawParts.append(lower)
                tokens.formUnion(tokenize(lower, allowShortDomainTokens: true))

                for (appMarker, affinities) in appAffinityKeywords where lower.contains(appMarker) {
                    tokens.formUnion(affinities)
                }

                if lower.contains("github.com") {
                    tokens.insert("github")
                    if lower.contains("/pull/") || lower.contains("pull request") {
                        tokens.formUnion(["pr", "pull", "review", "code-review"])
                    }
                }
            }
        }

        let trimmedInput = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedInput.isEmpty {
            let lowerInput = trimmedInput.lowercased()
            rawParts.append(lowerInput)
            tokens.formUnion(tokenize(lowerInput, allowShortDomainTokens: true))
        }

        let joinedRaw = rawParts.joined(separator: " ")
        if joinedRaw.contains(".swift") { tokens.insert("swift") }
        if joinedRaw.contains(".py") { tokens.insert("python") }
        if joinedRaw.contains(".tsx") || joinedRaw.contains(".jsx") {
            tokens.formUnion(["react", "typescript"])
        } else if joinedRaw.contains(".ts") {
            tokens.insert("typescript")
        }
        if joinedRaw.contains(".apk") { tokens.formUnion(["apk", "android"]) }
        if joinedRaw.contains(".ipa") { tokens.insert("ios") }

        return ContextSignals(tokens: tokens, rawLowercased: joinedRaw)
    }

    private static func scoreSkill(_ skill: AILocalSkill, against signals: ContextSignals) -> Int {
        let triggerLower = skill.trigger.lowercased()
        let nameLower = skill.name.lowercased()

        var score = 0
        if triggerLower.count >= 2 && signals.rawLowercased.contains("/\(triggerLower)") {
            score += 20
        } else if triggerLower.contains("-") && signals.rawLowercased.contains(triggerLower.replacingOccurrences(of: "-", with: " ")) {
            score += 14
        }

        let primaryTokens = tokenize("\(triggerLower) \(nameLower) \(skill.id.lowercased())", allowShortDomainTokens: true)
        var primaryHits = 0
        for tok in primaryTokens {
            if signals.tokens.contains(tok) {
                primaryHits += 1
                score += 6
            }
        }

        let descTokens = tokenize(skill.description.lowercased(), allowShortDomainTokens: false)
        var descHits = 0
        for tok in descTokens where !primaryTokens.contains(tok) {
            if signals.tokens.contains(tok) {
                descHits += 1
            }
        }

        if primaryHits > 0 {
            score += min(descHits, 4) * 2
        } else if descHits >= 2 {
            score += min(descHits, 4) * 3
        }

        return score
    }

    private static func tokenize(_ lowercased: String, allowShortDomainTokens: Bool) -> Set<String> {
        let shortDomainAllowlist: Set<String> = ["pr", "ui", "ai", "go", "js", "ts", "py", "db", "qa", "ci"]
        var result = Set<String>()
        var current = ""
        var cjkRun = ""

        func flushASCII() {
            guard !current.isEmpty else { return }
            defer { current = "" }
            if stopwords.contains(current) { return }
            if current.count >= 3 {
                result.insert(current)
            } else if allowShortDomainTokens && shortDomainAllowlist.contains(current) {
                result.insert(current)
            }
        }

        // Chinese/Japanese/Korean is not space-delimited, so a whole run is one
        // "word". Matching on overlapping bigrams lets `翻译` hit `中文翻译成英文`
        // and a short window title like `译文` hit a skill description that
        // mentions it, without needing a dictionary segmenter.
        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            defer { cjkRun = "" }
            let chars = Array(cjkRun)
            if chars.count == 1 {
                result.insert(cjkRun)
                return
            }
            for index in 0..<(chars.count - 1) {
                result.insert(String(chars[index...index + 1]))
            }
            // Keep the whole run for short phrases too, so an exact skill
            // trigger (`/翻译`) matches without depending on bigram overlap.
            if chars.count <= 4 {
                result.insert(cjkRun)
            }
        }

        for scalar in lowercased.unicodeScalars {
            let isASCIIAlphaNum = (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
            if isASCIIAlphaNum {
                flushCJK()
                current.append(Character(scalar))
            } else if isCJK(scalar) {
                flushASCII()
                cjkRun.append(Character(scalar))
            } else {
                flushASCII()
                flushCJK()
            }
        }
        flushASCII()
        flushCJK()
        return result
    }

    /// CJK ideographs plus the kana and hangul blocks that share the same
    /// "no spaces between words" property.
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF,   // Hiragana + Katakana
             0x3400...0x4DBF,   // CJK Extension A
             0x4E00...0x9FFF,   // CJK Unified Ideographs
             0xAC00...0xD7AF,   // Hangul Syllables
             0xF900...0xFAFF:   // CJK Compatibility Ideographs
            return true
        default:
            return false
        }
    }
}
