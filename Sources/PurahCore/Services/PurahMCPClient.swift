import Foundation
import Darwin

/// Canonical tool definition discovered from an MCP server (`stdio` or Streamable HTTP).
public struct PurahMCPToolDefinition: Codable, Equatable, Sendable, Identifiable {
    public var id: String { qualifiedName }

    public let serverName: String
    public let toolName: String
    public let qualifiedName: String
    public let description: String
    public let inputSchemaJSON: String
    public let isReadOnly: Bool

    public init(
        serverName: String,
        toolName: String,
        qualifiedName: String? = nil,
        description: String = "",
        inputSchemaJSON: String = #"{"type":"object","properties":{}}"#,
        isReadOnly: Bool = true
    ) {
        self.serverName = serverName
        self.toolName = toolName
        self.qualifiedName = qualifiedName ?? Self.makeQualifiedName(serverName: serverName, toolName: toolName)
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
        self.isReadOnly = isReadOnly
    }

    /// Produces a deterministic OpenAI/Anthropic-compatible tool identifier (`^[a-zA-Z0-9_-]{1,64}$`).
    public static func makeQualifiedName(serverName: String, toolName: String) -> String {
        let cleanServer = sanitizeIdentifier(serverName, fallback: "server", maxLength: 22)
        let cleanTool = sanitizeIdentifier(toolName, fallback: "tool", maxLength: 36)
        let combined = "mcp__\(cleanServer)__\(cleanTool)"
        return combined.count <= 64 ? combined : String(combined.prefix(64))
    }

    private static func sanitizeIdentifier(_ raw: String, fallback: String, maxLength: Int) -> String {
        var result = ""
        result.reserveCapacity(min(raw.count, maxLength))
        for scalar in raw.unicodeScalars {
            let isAllowed = (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
                || scalar == "_"
                || scalar == "-"
            if isAllowed {
                result.append(Character(scalar))
            } else if result.last != "_" {
                result.append("_")
            }
            if result.count >= maxLength {
                break
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        return trimmed.isEmpty ? fallback : trimmed
    }
}

/// Sanitized result of a JSON-RPC 2.0 `tools/call` invocation against an MCP server.
public struct PurahMCPCallResult: Codable, Equatable, Sendable {
    public let contentText: String
    public let isError: Bool

    public init(contentText: String, isError: Bool = false) {
        self.contentText = contentText
        self.isError = isError
    }
}

public enum PurahMCPClientError: LocalizedError, Equatable, Sendable {
    case invalidServerConfig(String)
    case executableNotFound(String)
    case timeout(serverName: String, seconds: Double)
    case transportFailed(String)
    case rpcError(code: Int, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerConfig(let detail):
            return "Invalid MCP server configuration: \(detail)"
        case .executableNotFound(let cmd):
            return "MCP executable '\(cmd)' was not found."
        case .timeout(let serverName, let seconds):
            return "MCP server '\(serverName)' timed out after \(Int(seconds))s."
        case .transportFailed(let detail):
            return "MCP transport failed: \(detail)"
        case .rpcError(let code, let message):
            return "MCP error (\(code)): \(message)"
        case .invalidResponse(let detail):
            return "Invalid MCP response: \(detail)"
        }
    }
}

/// Native JSON-RPC 2.0 Model Context Protocol client supporting both newline-delimited
/// `stdio` child servers and Streamable HTTP (`http://` / `https://`) servers.
public actor PurahMCPClient {
    public static let shared = PurahMCPClient()

    public static let defaultRequestTimeout: TimeInterval = 12.0
    public static let maxToolOutputChars: Int = 16_000
    public static let protocolVersion: String = "2024-11-05"

    public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let requestTimeout: TimeInterval
    private let httpTransport: HTTPTransport?

    private var cachedToolsByHash: [String: [PurahMCPToolDefinition]] = [:]
    private var stdioSessionsByHash: [String: StdioTransportSession] = [:]
    private var httpSessionStateByHash: [String: HTTPTransportState] = [:]

    private struct HTTPTransportState: Sendable {
        var isInitialized: Bool = false
        var mcpSessionId: String? = nil
        var nextRequestId: Int = 1
    }

    public init(
        requestTimeout: TimeInterval = PurahMCPClient.defaultRequestTimeout,
        httpTransport: HTTPTransport? = nil
    ) {
        self.requestTimeout = max(0.2, requestTimeout)
        self.httpTransport = httpTransport
    }

    /// True when `command` targets a Streamable HTTP MCP endpoint rather than a local binary.
    public nonisolated static func isStreamableHTTPCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
    }

    /// Deterministic configuration fingerprint used for `tools/list` caching and session pooling.
    public nonisolated static func configHash(for config: AIMCPServerConfig) -> String {
        [
            config.name.trimmingCharacters(in: .whitespacesAndNewlines),
            config.command.trimmingCharacters(in: .whitespacesAndNewlines),
            config.arguments.trimmingCharacters(in: .whitespacesAndNewlines),
            config.envJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        ].joined(separator: "\u{1F}")
    }

    /// Clears all cached `tools/list` entries without killing healthy sessions unless requested.
    public func invalidateCache() {
        cachedToolsByHash.removeAll()
    }

    /// Deterministically shuts down all spawned `stdio` child processes and clears cached state.
    public func shutdown() async {
        cachedToolsByHash.removeAll()
        httpSessionStateByHash.removeAll()
        let sessions = Array(stdioSessionsByHash.values)
        stdioSessionsByHash.removeAll()
        for session in sessions {
            await session.shutdown()
        }
    }

    /// Active PID for a spawned `stdio` server session, exposed for lifecycle verification.
    public func activeProcessIdentifier(for config: AIMCPServerConfig) -> Int32? {
        let hash = Self.configHash(for: config)
        guard let session = stdioSessionsByHash[hash], session.isRunning else {
            return nil
        }
        return session.processIdentifier
    }

    public var activeStdioServerCount: Int {
        stdioSessionsByHash.values.filter(\.isRunning).count
    }

    /// Discovers tools exposed by `server` via MCP `initialize` -> `notifications/initialized` -> `tools/list`.
    public func listTools(
        for server: AIMCPServerConfig,
        forceRefresh: Bool = false
    ) async throws -> [PurahMCPToolDefinition] {
        let trimmedCmd = server.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else {
            throw PurahMCPClientError.invalidServerConfig("Server '\(server.name)' has an empty command.")
        }

        let hash = Self.configHash(for: server)
        if !forceRefresh, let cached = cachedToolsByHash[hash] {
            return cached
        }

        let discovered: [PurahMCPToolDefinition]
        if Self.isStreamableHTTPCommand(trimmedCmd) {
            discovered = try await listToolsViaHTTP(server: server, hash: hash)
        } else {
            discovered = try await listToolsViaStdio(server: server, hash: hash)
        }

        cachedToolsByHash[hash] = discovered
        return discovered
    }

    /// Executes `tools/call` on `server` using a JSON arguments object string (`"{}"` by default)
    /// and returns output capped at `maxToolOutputChars`.
    public func callTool(
        server: AIMCPServerConfig,
        toolName: String,
        argumentsJSON: String = "{}"
    ) async throws -> PurahMCPCallResult {
        let trimmedCmd = server.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else {
            throw PurahMCPClientError.invalidServerConfig("Server '\(server.name)' has an empty command.")
        }

        let parsedArguments: [String: Any] = {
            let trimmedArgs = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedArgs.isEmpty,
                  let data = trimmedArgs.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return [:]
            }
            return dict
        }()

        let hash = Self.configHash(for: server)
        let params: [String: Any] = [
            "name": toolName,
            "arguments": parsedArguments
        ]

        let resultDict: [String: Any]
        if Self.isStreamableHTTPCommand(trimmedCmd) {
            resultDict = try await callViaHTTP(server: server, hash: hash, method: "tools/call", params: params)
        } else {
            resultDict = try await callViaStdio(server: server, hash: hash, method: "tools/call", params: params)
        }

        return Self.parseCallResult(resultDict, maxChars: Self.maxToolOutputChars)
    }

    public func callTool(
        server: AIMCPServerConfig,
        toolName: String,
        arguments: [String: String]
    ) async throws -> PurahMCPCallResult {
        let data = (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data("{}".utf8)
        let json = String(data: data, encoding: .utf8) ?? "{}"
        return try await callTool(server: server, toolName: toolName, argumentsJSON: json)
    }

    private func listToolsViaHTTP(
        server: AIMCPServerConfig,
        hash: String
    ) async throws -> [PurahMCPToolDefinition] {
        try await ensureHTTPInitialized(server: server, hash: hash)
        var allTools: [PurahMCPToolDefinition] = []
        var cursor: String? = nil

        for _ in 0..<5 {
            var params: [String: Any] = [:]
            if let cursor, !cursor.isEmpty {
                params["cursor"] = cursor
            }
            let result = try await sendHTTPRequest(
                server: server,
                hash: hash,
                method: "tools/list",
                params: params
            )
            let page = Self.parseToolsListResult(result, serverName: server.name)
            allTools.append(contentsOf: page)
            if let next = result["nextCursor"] as? String, !next.isEmpty, next != cursor {
                cursor = next
            } else {
                break
            }
        }
        return allTools
    }

    private func callViaHTTP(
        server: AIMCPServerConfig,
        hash: String,
        method: String,
        params: [String: Any]
    ) async throws -> [String: Any] {
        try await ensureHTTPInitialized(server: server, hash: hash)
        return try await sendHTTPRequest(server: server, hash: hash, method: method, params: params)
    }

    private func ensureHTTPInitialized(server: AIMCPServerConfig, hash: String) async throws {
        if httpSessionStateByHash[hash]?.isInitialized == true {
            return
        }
        httpSessionStateByHash[hash] = HTTPTransportState()
        let initParams: [String: Any] = [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": [
                "name": "Purah",
                "version": "1.0.0"
            ]
        ]
        _ = try await sendHTTPRequest(
            server: server,
            hash: hash,
            method: "initialize",
            params: initParams
        )
        try await sendHTTPNotification(
            server: server,
            hash: hash,
            method: "notifications/initialized"
        )
        httpSessionStateByHash[hash]?.isInitialized = true
    }

    private func sendHTTPNotification(
        server: AIMCPServerConfig,
        hash: String,
        method: String
    ) async throws {
        guard let url = URL(string: server.command.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw PurahMCPClientError.invalidServerConfig("Invalid MCP URL '\(server.command)'.")
        }
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = makeHTTPRequest(
            url: url,
            body: body,
            envJSON: server.envJSON,
            sessionId: httpSessionStateByHash[hash]?.mcpSessionId
        )
        request.timeoutInterval = requestTimeout

        let (_, response) = try await performHTTP(request: request, serverName: server.name)
        if let sid = response.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            httpSessionStateByHash[hash]?.mcpSessionId = sid
        }
        if response.statusCode >= 400 {
            httpSessionStateByHash.removeValue(forKey: hash)
            throw PurahMCPClientError.transportFailed("HTTP \(response.statusCode) during \(method)")
        }
    }

    private func sendHTTPRequest(
        server: AIMCPServerConfig,
        hash: String,
        method: String,
        params: [String: Any]
    ) async throws -> [String: Any] {
        guard let url = URL(string: server.command.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw PurahMCPClientError.invalidServerConfig("Invalid MCP URL '\(server.command)'.")
        }
        var state = httpSessionStateByHash[hash] ?? HTTPTransportState()
        let requestId = state.nextRequestId
        state.nextRequestId += 1
        httpSessionStateByHash[hash] = state

        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": requestId,
            "method": method,
            "params": params
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = makeHTTPRequest(
            url: url,
            body: body,
            envJSON: server.envJSON,
            sessionId: state.mcpSessionId
        )
        request.timeoutInterval = requestTimeout

        let (data, response) = try await performHTTP(request: request, serverName: server.name)
        if let sid = response.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            httpSessionStateByHash[hash]?.mcpSessionId = sid
        }
        if response.statusCode >= 400 {
            httpSessionStateByHash.removeValue(forKey: hash)
            let detail = String(data: data.prefix(400), encoding: .utf8) ?? "HTTP \(response.statusCode)"
            throw PurahMCPClientError.transportFailed("HTTP \(response.statusCode): \(detail)")
        }

        let envelope = try Self.decodeHTTPJSONRPCResponse(data: data, expectedId: requestId)
        return try Self.unwrapJSONRPCResult(envelope)
    }

    private func makeHTTPRequest(
        url: URL,
        body: Data,
        envJSON: String,
        sessionId: String?
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionId, !sessionId.isEmpty {
            request.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id")
        }
        let customMap = Self.parseEnvJSON(envJSON)
        for (key, value) in customMap where !value.isEmpty {
            if key.caseInsensitiveCompare("Authorization") == .orderedSame {
                request.setValue(value, forHTTPHeaderField: "Authorization")
            } else if key.caseInsensitiveCompare("BEARER_TOKEN") == .orderedSame {
                request.setValue("Bearer \(value)", forHTTPHeaderField: "Authorization")
            } else if key.lowercased().hasPrefix("x-") || key.lowercased().hasPrefix("mcp-") {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        request.httpBody = body
        return request
    }

    private func performHTTP(
        request: URLRequest,
        serverName: String
    ) async throws -> (Data, HTTPURLResponse) {
        let timeout = requestTimeout
        let transport = httpTransport
        return try await Self.withDeadline(seconds: timeout, serverName: serverName) {
            if let transport {
                return try await transport(request)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw PurahMCPClientError.transportFailed("Non-HTTP response from '\(serverName)'.")
            }
            return (data, http)
        }
    }

    private func listToolsViaStdio(
        server: AIMCPServerConfig,
        hash: String
    ) async throws -> [PurahMCPToolDefinition] {
        let session = try await ensureStdioSession(server: server, hash: hash)
        do {
            var allTools: [PurahMCPToolDefinition] = []
            var cursor: String? = nil
            for _ in 0..<5 {
                var params: [String: Any] = [:]
                if let cursor, !cursor.isEmpty {
                    params["cursor"] = cursor
                }
                let paramsData = try JSONSerialization.data(withJSONObject: params)
                let responseData = try await session.sendRequest(
                    method: "tools/list",
                    paramsJSONData: paramsData,
                    timeout: requestTimeout,
                    serverName: server.name
                )
                guard let envelope = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
                    throw PurahMCPClientError.invalidResponse("Invalid JSON-RPC frame from '\(server.name)'.")
                }
                let result = try Self.unwrapJSONRPCResult(envelope)
                allTools.append(contentsOf: Self.parseToolsListResult(result, serverName: server.name))
                if let next = result["nextCursor"] as? String, !next.isEmpty, next != cursor {
                    cursor = next
                } else {
                    break
                }
            }
            return allTools
        } catch {
            stdioSessionsByHash.removeValue(forKey: hash)
            await session.shutdown()
            throw error
        }
    }

    private func callViaStdio(
        server: AIMCPServerConfig,
        hash: String,
        method: String,
        params: [String: Any]
    ) async throws -> [String: Any] {
        let session = try await ensureStdioSession(server: server, hash: hash)
        do {
            let paramsData = try JSONSerialization.data(withJSONObject: params)
            let responseData = try await session.sendRequest(
                method: method,
                paramsJSONData: paramsData,
                timeout: requestTimeout,
                serverName: server.name
            )
            guard let envelope = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
                throw PurahMCPClientError.invalidResponse("Invalid JSON-RPC frame from '\(server.name)'.")
            }
            return try Self.unwrapJSONRPCResult(envelope)
        } catch {
            if case PurahMCPClientError.rpcError = error {
                throw error
            }
            stdioSessionsByHash.removeValue(forKey: hash)
            await session.shutdown()
            throw error
        }
    }

    private func ensureStdioSession(
        server: AIMCPServerConfig,
        hash: String
    ) async throws -> StdioTransportSession {
        if let existing = stdioSessionsByHash[hash], existing.isRunning {
            return existing
        }
        if let stale = stdioSessionsByHash.removeValue(forKey: hash) {
            await stale.shutdown()
        }

        let resolvedExecutable = try Self.resolveExecutablePath(server.command)
        let args = ProcessLaunchSanitizer.argumentList(Self.splitArguments(server.arguments))
        let env = Self.buildSanitizedEnvironment(envJSON: server.envJSON)

        let session = try StdioTransportSession(
            executablePath: resolvedExecutable,
            arguments: args,
            environment: env,
            serverName: server.name
        )

        do {
            let initParams: [String: Any] = [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [String: Any](),
                "clientInfo": [
                    "name": "Purah",
                    "version": "1.0.0"
                ]
            ]
            let initParamsData = try JSONSerialization.data(withJSONObject: initParams)
            let initResponseData = try await session.sendRequest(
                method: "initialize",
                paramsJSONData: initParamsData,
                timeout: requestTimeout,
                serverName: server.name
            )
            guard let initEnvelope = try? JSONSerialization.jsonObject(with: initResponseData) as? [String: Any] else {
                throw PurahMCPClientError.invalidResponse("Invalid initialize frame from '\(server.name)'.")
            }
            _ = try Self.unwrapJSONRPCResult(initEnvelope)
            try session.sendNotification(method: "notifications/initialized")
            stdioSessionsByHash[hash] = session
            return session
        } catch {
            await session.shutdown()
            throw error
        }
    }

    nonisolated static func resolveExecutablePath(_ rawCommand: String) throws -> String {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\u{0}") else {
            throw PurahMCPClientError.invalidServerConfig("Command is empty or contains NUL bytes.")
        }

        if trimmed.contains("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            guard let sanitized = ProcessLaunchSanitizer.executablePath(expanded) else {
                throw PurahMCPClientError.invalidServerConfig("Executable path '\(trimmed)' must be absolute.")
            }
            guard FileManager.default.isExecutableFile(atPath: sanitized) else {
                throw PurahMCPClientError.executableNotFound(sanitized)
            }
            return sanitized
        }

        if let located = AIAssistantService.locateExecutable(named: trimmed) {
            return located
        }
        for extraDir in ["/bin", "/usr/sbin", "/sbin"] {
            let candidate = (extraDir as NSString).appendingPathComponent(trimmed)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        throw PurahMCPClientError.executableNotFound(trimmed)
    }

    nonisolated static func splitArguments(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in trimmed {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" && !inSingle {
                escaped = true
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch.isWhitespace && !inSingle && !inDouble {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    nonisolated static func parseEnvJSON(_ envJSON: String) -> [String: String] {
        let trimmed = envJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (k, v) in rawObj {
            if let s = v as? String {
                out[k] = s
            } else if let n = v as? NSNumber {
                out[k] = n.stringValue
            }
        }
        return out
    }

    nonisolated static func buildSanitizedEnvironment(envJSON: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let pathParts = existingPath.split(separator: ":").map(String.init)
        var mergedPath = AIAssistantService.cliSearchDirectories
        for p in pathParts where !mergedPath.contains(p) {
            mergedPath.append(p)
        }
        env["PATH"] = mergedPath.joined(separator: ":")
        env["NO_COLOR"] = "1"

        for (key, value) in parseEnvJSON(envJSON) {
            env[key] = value
        }
        return ProcessLaunchSanitizer.environment(env)
    }

    nonisolated static func decodeHTTPJSONRPCResponse(
        data: Data,
        expectedId: Int
    ) throws -> [String: Any] {
        guard !data.isEmpty else {
            throw PurahMCPClientError.invalidResponse("Empty HTTP response body.")
        }

        if let direct = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return direct
        }
        if let batch = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            if let matched = batch.first(where: { ($0["id"] as? Int) == expectedId }) ?? batch.first {
                return matched
            }
        }

        // Streamable HTTP SSE framing: extract `data: {...}` lines and match request ID.
        if let text = String(data: data, encoding: .utf8) {
            var candidates: [[String: Any]] = []
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("data:") else { continue }
                let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !payload.isEmpty,
                      let lineData = payload.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    continue
                }
                if (obj["id"] as? Int) == expectedId {
                    return obj
                }
                candidates.append(obj)
            }
            if let last = candidates.last {
                return last
            }
        }

        throw PurahMCPClientError.invalidResponse("Unable to decode JSON-RPC 2.0 response.")
    }

    nonisolated static func unwrapJSONRPCResult(_ envelope: [String: Any]) throws -> [String: Any] {
        if let errObj = envelope["error"] as? [String: Any] {
            let code = (errObj["code"] as? Int) ?? -32000
            let message = (errObj["message"] as? String) ?? "Unknown JSON-RPC error"
            throw PurahMCPClientError.rpcError(code: code, message: message)
        }
        if let result = envelope["result"] as? [String: Any] {
            return result
        }
        throw PurahMCPClientError.invalidResponse("JSON-RPC response contained neither 'result' nor 'error'.")
    }

    nonisolated static func parseToolsListResult(
        _ result: [String: Any],
        serverName: String
    ) -> [PurahMCPToolDefinition] {
        guard let rawTools = result["tools"] as? [[String: Any]] else {
            return []
        }
        var definitions: [PurahMCPToolDefinition] = []
        definitions.reserveCapacity(rawTools.count)

        for item in rawTools {
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else {
                continue
            }
            let desc = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            let schemaJSON: String
            if let rawSchema = item["inputSchema"] as? [String: Any],
               JSONSerialization.isValidJSONObject(rawSchema),
               let schemaData = try? JSONSerialization.data(withJSONObject: normalizeObjectSchema(rawSchema)),
               let encoded = String(data: schemaData, encoding: .utf8) {
                schemaJSON = encoded
            } else {
                schemaJSON = #"{"type":"object","properties":{}}"#
            }

            let annotations = item["annotations"] as? [String: Any]
            let isReadOnly: Bool
            if let explicitReadOnly = (annotations?["readOnlyHint"] as? Bool) ?? (item["readOnlyHint"] as? Bool) {
                isReadOnly = explicitReadOnly
            } else if (annotations?["destructiveHint"] as? Bool) == true {
                isReadOnly = false
            } else {
                isReadOnly = true
            }

            definitions.append(
                PurahMCPToolDefinition(
                    serverName: serverName,
                    toolName: name,
                    description: desc,
                    inputSchemaJSON: schemaJSON,
                    isReadOnly: isReadOnly
                )
            )
        }
        return definitions
    }

    nonisolated static func normalizeObjectSchema(_ raw: [String: Any]) -> [String: Any] {
        var schema = raw
        if schema["type"] == nil {
            schema["type"] = "object"
        }
        if (schema["type"] as? String) == "object", schema["properties"] == nil {
            schema["properties"] = [String: Any]()
        }
        return schema
    }

    nonisolated static func parseCallResult(
        _ result: [String: Any],
        maxChars: Int
    ) -> PurahMCPCallResult {
        let isError = (result["isError"] as? Bool) ?? false
        var chunks: [String] = []

        if let contentBlocks = result["content"] as? [[String: Any]] {
            for block in contentBlocks {
                let blockType = (block["type"] as? String) ?? "text"
                if blockType == "text", let text = block["text"] as? String {
                    chunks.append(text)
                } else if blockType == "resource", let resource = block["resource"] as? [String: Any] {
                    if let text = resource["text"] as? String {
                        chunks.append(text)
                    } else if let uri = resource["uri"] as? String {
                        chunks.append("[Resource: \(uri)]")
                    }
                } else if blockType == "image" {
                    let mime = (block["mimeType"] as? String) ?? "image"
                    chunks.append("[MCP image content (\(mime))]")
                } else if let text = block["text"] as? String {
                    chunks.append(text)
                }
            }
        } else if let plain = result["content"] as? String {
            chunks.append(plain)
        } else if JSONSerialization.isValidJSONObject(result),
                  let data = try? JSONSerialization.data(withJSONObject: result),
                  let serialized = String(data: data, encoding: .utf8) {
            chunks.append(serialized)
        }

        let joined = chunks.joined(separator: "\n")
        let bounded = capOutput(joined, maxChars: maxChars)
        return PurahMCPCallResult(contentText: bounded, isError: isError)
    }

    public nonisolated static func capOutput(_ text: String, maxChars: Int = maxToolOutputChars) -> String {
        guard maxChars > 0, text.count > maxChars else { return text }
        let suffix = "\n… [Truncated]"
        let budget = max(0, maxChars - suffix.count)
        return String(text.prefix(budget)) + suffix
    }

    nonisolated static func withDeadline<T: Sendable>(
        seconds: TimeInterval,
        serverName: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(max(50, Int(seconds * 1_000))))
                throw PurahMCPClientError.timeout(serverName: serverName, seconds: seconds)
            }
            guard let first = try await group.next() else {
                throw PurahMCPClientError.timeout(serverName: serverName, seconds: seconds)
            }
            group.cancelAll()
            return first
        }
    }
}

private final class StdioTransportSession: @unchecked Sendable {
    private let process: Process
    private let stdinPipe: Pipe
    private let stdoutPipe: Pipe
    private let stderrPipe: Pipe
    private let serverName: String

    private let lock = NSLock()
    private let writeLock = NSLock()
    private var nextId: Int = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var stdoutBuffer: String = ""
    private var stderrBuffer: String = ""
    private var closed: Bool = false

    var processIdentifier: Int32 {
        process.processIdentifier
    }

    var isRunning: Bool {
        lock.lock()
        let isClosed = closed
        lock.unlock()
        return !isClosed && process.isRunning
    }

    init(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        serverName: String
    ) throws {
        self.serverName = serverName
        self.process = Process()
        self.stdinPipe = Pipe()
        self.stdoutPipe = Pipe()
        self.stderrPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let writeFD = stdinPipe.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                self.handleStdoutEOF()
                return
            }
            if let chunk = String(data: data, encoding: .utf8) {
                self.consumeStdoutChunk(chunk)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            self.appendStderr(chunk)
        }

        process.terminationHandler = { [weak self] proc in
            self?.handleProcessTerminated(status: proc.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            throw PurahMCPClientError.transportFailed("Failed to launch '\(executablePath)': \(error.localizedDescription)")
        }
    }

    func sendNotification(method: String) throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method
        ]
        try writeJSONLine(payload)
    }

    func sendRequest(
        method: String,
        paramsJSONData: Data,
        timeout: TimeInterval,
        serverName: String
    ) async throws -> Data {
        let requestId = allocateId()
        let paramsObj = (try? JSONSerialization.jsonObject(with: paramsJSONData)) ?? [String: Any]()
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": requestId,
            "method": method,
            "params": paramsObj
        ]
        let serializedLine = try serializeLine(payload)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                if !registerPending(id: requestId, continuation: continuation) {
                    return
                }

                do {
                    try self.writeRawData(serializedLine)
                } catch {
                    if let cont = self.removePending(id: requestId) {
                        cont.resume(throwing: PurahMCPClientError.transportFailed(error.localizedDescription))
                    }
                    return
                }

                let timeoutMs = max(50, Int(timeout * 1_000))
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { [weak self] in
                    guard let self, let cont = self.removePending(id: requestId) else { return }
                    cont.resume(throwing: PurahMCPClientError.timeout(serverName: serverName, seconds: timeout))
                }
            }
        } onCancel: {
            if let cont = self.removePending(id: requestId) {
                cont.resume(throwing: CancellationError())
            }
        }
    }

    func shutdown() async {
        let drainedContinuations: [CheckedContinuation<Data, Error>] = {
            lock.lock()
            closed = true
            let all = Array(pending.values)
            pending.removeAll()
            lock.unlock()
            return all
        }()

        for cont in drainedContinuations {
            cont.resume(throwing: PurahMCPClientError.transportFailed("MCP session shut down."))
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil

        closeStdin()

        for _ in 0..<15 {
            if !process.isRunning { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        if process.isRunning {
            process.terminate()
            for _ in 0..<30 {
                if !process.isRunning { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        if process.isRunning {
            let pid = process.processIdentifier
            if pid > 0 {
                _ = kill(pid, SIGKILL)
            }
            for _ in 0..<20 {
                if !process.isRunning { break }
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()
        try? stdinPipe.fileHandleForReading.close()
    }

    private func allocateId() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let id = nextId
        nextId += 1
        return id
    }

    private func registerPending(id: Int, continuation: CheckedContinuation<Data, Error>) -> Bool {
        lock.lock()
        if closed || !process.isRunning {
            let errDetail = stderrBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.unlock()
            let msg = errDetail.isEmpty
                ? "MCP server '\(serverName)' is not running."
                : "MCP server '\(serverName)' exited: \(errDetail.prefix(300))"
            continuation.resume(throwing: PurahMCPClientError.transportFailed(msg))
            return false
        }
        pending[id] = continuation
        lock.unlock()
        return true
    }

    private func removePending(id: Int) -> CheckedContinuation<Data, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return pending.removeValue(forKey: id)
    }

    private func serializeLine(_ payload: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: payload, options: [])
        data.append(0x0A)
        return data
    }

    private func writeJSONLine(_ payload: [String: Any]) throws {
        let data = try serializeLine(payload)
        try writeRawData(data)
    }

    private func writeRawData(_ data: Data) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try stdinPipe.fileHandleForWriting.write(contentsOf: data)
    }

    private func closeStdin() {
        writeLock.lock()
        defer { writeLock.unlock() }
        try? stdinPipe.fileHandleForWriting.close()
    }

    private func appendStderr(_ chunk: String) {
        lock.lock()
        if stderrBuffer.count < 4_000 {
            stderrBuffer.append(chunk)
        }
        lock.unlock()
    }

    private func consumeStdoutChunk(_ chunk: String) {
        var resolved: [(CheckedContinuation<Data, Error>, Data)] = []

        lock.lock()
        stdoutBuffer.append(chunk)
        while let newline = stdoutBuffer.range(of: "\n") {
            let rawLine = String(stdoutBuffer[..<newline.lowerBound])
            stdoutBuffer.removeSubrange(..<newline.upperBound)
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  let lineData = trimmed.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let responseId = Self.extractIntId(json["id"]),
                  let cont = pending.removeValue(forKey: responseId) else {
                continue
            }
            resolved.append((cont, lineData))
        }
        lock.unlock()

        for (cont, data) in resolved {
            cont.resume(returning: data)
        }
    }

    private static func extractIntId(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int { return intVal }
        if let num = raw as? NSNumber { return num.intValue }
        if let str = raw as? String { return Int(str) }
        return nil
    }

    private func handleStdoutEOF() {
        failAllPending(defaultReason: "MCP server '\(serverName)' closed stdout unexpectedly.")
    }

    private func handleProcessTerminated(status: Int32) {
        failAllPending(defaultReason: "MCP server '\(serverName)' exited with status \(status).")
    }

    private func failAllPending(defaultReason: String) {
        let (drained, errText): ([CheckedContinuation<Data, Error>], String) = {
            lock.lock()
            closed = true
            let all = Array(pending.values)
            pending.removeAll()
            let err = stderrBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            lock.unlock()
            return (all, err)
        }()

        guard !drained.isEmpty else { return }
        let detail = errText.isEmpty ? defaultReason : "\(defaultReason) (\(errText.prefix(300)))"
        for cont in drained {
            cont.resume(throwing: PurahMCPClientError.transportFailed(detail))
        }
    }
}
