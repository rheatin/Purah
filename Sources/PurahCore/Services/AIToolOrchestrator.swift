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
/// user-approval cards.
public enum AIToolOrchestrator {
    public static let workspacePodToolName = "purah_read_workspace_pod"
    public static let readFileToolName = "purah_read_file"
    public static let listDirectoryToolName = "purah_list_directory"

    public static let dispatchSubagentToolName = "purah_dispatch_subagent"
    public static let listSubagentsToolName = "purah_list_subagents"
    public static let cancelSubagentToolName = "purah_cancel_subagent"

    public static let maxFileReadChars = 16_000
    public static let maxDirectoryEntries = 60

    public typealias WorkspacePodReader = @Sendable (String) async -> PurahAIContextContribution?

    private struct RegisteredTool: Sendable {
        let schema: AIToolSchema
        let run: @Sendable (String) async -> (text: String, isError: Bool)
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
        maxRounds: Int = AIToolExecutionSession.defaultMaxRounds,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)? = nil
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
            maxRounds: maxRounds,
            onStepStarted: onStepStarted,
            onStepCompleted: onStepCompleted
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
        maxRounds: Int = AIToolExecutionSession.defaultMaxRounds,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)? = nil,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)? = nil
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
            maxRounds: maxRounds,
            onStepStarted: onStepStarted,
            onStepCompleted: onStepCompleted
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
        maxRounds: Int,
        onStepStarted: (@Sendable (AIToolInvocationStep) -> Void)?,
        onStepCompleted: (@Sendable (AIToolInvocationStep) -> Void)?
    ) -> AIToolExecutionSession? {
        let policy = AIRoleCapabilityPolicy.resolve(for: role, action: action)
        guard policy.allowsToolsAndActionDrafts else {
            return nil
        }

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

        if skillConfig.enableFileReadSkill {
            let schemaJSON = #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute or ~/ local file path within approved workspace paths."}},"required":["path"]}"#
            let schema = AIToolSchema(
                qualifiedName: readFileToolName,
                displayTitle: "Read File",
                sourceLabel: "Workspace",
                description: "Read UTF-8 text from an approved local file path (capped at 16,000 characters).",
                inputSchemaJSON: schemaJSON,
                isReadOnly: true
            )
            appendTool(RegisteredTool(schema: schema) { rawArgsJSON in
                executeReadFile(
                    rawArgsJSON: rawArgsJSON,
                    skillConfig: skillConfig,
                    allowedPaths: allowedPaths
                )
            })
        }

        if skillConfig.enableDirectoryListSkill {
            let schemaJSON = #"{"type":"object","properties":{"path":{"type":"string","description":"Absolute or ~/ directory path within approved workspace paths."}},"required":["path"]}"#
            let schema = AIToolSchema(
                qualifiedName: listDirectoryToolName,
                displayTitle: "List Directory",
                sourceLabel: "Workspace",
                description: "List entries inside an approved local directory path (capped at 60 entries).",
                inputSchemaJSON: schemaJSON,
                isReadOnly: true
            )
            appendTool(RegisteredTool(schema: schema) { rawArgsJSON in
                executeListDirectory(
                    rawArgsJSON: rawArgsJSON,
                    skillConfig: skillConfig,
                    allowedPaths: allowedPaths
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
                let boundedContent = PurahMCPClient.capOutput(output.text, maxChars: maxFileReadChars)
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

    private static func executeReadFile(
        rawArgsJSON: String,
        skillConfig: AIBuiltInSkillConfig,
        allowedPaths: Set<String>?
    ) -> (text: String, isError: Bool) {
        guard skillConfig.enableFileReadSkill else {
            return ("Built-in file reading skill is disabled.", true)
        }
        let args = parseArgumentsDictionary(rawArgsJSON)
        let rawPath = ((args["path"] as? String) ?? (args["filePath"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            return ("Missing required 'path' argument.", true)
        }

        let expandedPath = (rawPath as NSString).expandingTildeInPath
        guard AIAssistantService.isPathPermitted(expandedPath, allowedPaths: allowedPaths) else {
            return ("Permission denied: '\(rawPath)' is outside approved workspace paths.", true)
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
        guard let decoded = String(data: data, encoding: .utf8) else {
            return ("File '\(rawPath)' is binary and cannot be read as UTF-8 text.", true)
        }
        return (PurahMCPClient.capOutput(decoded, maxChars: maxFileReadChars), false)
    }

    private static func executeListDirectory(
        rawArgsJSON: String,
        skillConfig: AIBuiltInSkillConfig,
        allowedPaths: Set<String>?
    ) -> (text: String, isError: Bool) {
        guard skillConfig.enableDirectoryListSkill else {
            return ("Built-in directory listing skill is disabled.", true)
        }
        let args = parseArgumentsDictionary(rawArgsJSON)
        let rawPath = ((args["path"] as? String) ?? (args["directory"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            return ("Missing required 'path' argument.", true)
        }

        let expandedPath = (rawPath as NSString).expandingTildeInPath
        guard AIAssistantService.isPathPermitted(expandedPath, allowedPaths: allowedPaths) else {
            return ("Permission denied: '\(rawPath)' is outside approved workspace paths.", true)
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

        func flush() {
            guard !current.isEmpty else { return }
            defer { current = "" }
            if stopwords.contains(current) { return }
            if current.count >= 3 {
                result.insert(current)
            } else if allowShortDomainTokens && shortDomainAllowlist.contains(current) {
                result.insert(current)
            }
        }

        for scalar in lowercased.unicodeScalars {
            let isASCIIAlphaNum = (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
            if isASCIIAlphaNum {
                current.append(Character(scalar))
            } else {
                flush()
            }
        }
        flush()
        return result
    }
}
