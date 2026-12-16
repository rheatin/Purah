// Tests/PurahCoreTests/Phase8MCPAndToolOrchestratorTests.swift
import Testing
import Foundation
import Darwin
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 8.2 Native MCP Client, Unified HTTP Tool Loop & Skill Matcher Tests")
struct Phase8MCPAndToolOrchestratorTests {

    private final class MemoryStorage: PurahPluginStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var strings: [String: String] = [:]
        private var bools: [String: Bool] = [:]
        private var ints: [String: Int] = [:]
        private var doubles: [String: Double] = [:]
        private var blobs: [String: Data] = [:]

        init(strings: [String: String] = [:]) {
            self.strings = strings
        }

        func string(forKey key: String) -> String? {
            lock.lock(); defer { lock.unlock() }
            if let s = strings[key] { return s }
            if let b = bools[key] { return b ? "true" : "false" }
            return nil
        }
        func set(_ value: String?, forKey key: String) {
            lock.lock(); strings[key] = value; lock.unlock()
        }
        func double(forKey key: String) -> Double {
            lock.lock(); defer { lock.unlock() }
            return doubles[key] ?? 0
        }
        func set(_ value: Double, forKey key: String) {
            lock.lock(); doubles[key] = value; lock.unlock()
        }
        func bool(forKey key: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return bools[key] ?? false
        }
        func set(_ value: Bool, forKey key: String) {
            lock.lock(); bools[key] = value; lock.unlock()
        }
        func int(forKey key: String) -> Int {
            lock.lock(); defer { lock.unlock() }
            return ints[key] ?? 0
        }
        func set(_ value: Int, forKey key: String) {
            lock.lock(); ints[key] = value; lock.unlock()
        }
        func codable<T: Codable>(forKey key: String, as type: T.Type) -> T? {
            lock.lock()
            let data = blobs[key]
            lock.unlock()
            guard let data else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
        func setCodable<T: Codable>(_ value: T?, forKey key: String) {
            let encoded = value.flatMap { try? JSONEncoder().encode($0) }
            lock.lock(); blobs[key] = encoded; lock.unlock()
        }
        func removeObject(forKey key: String) {
            lock.lock()
            strings.removeValue(forKey: key)
            bools.removeValue(forKey: key)
            ints.removeValue(forKey: key)
            doubles.removeValue(forKey: key)
            blobs.removeValue(forKey: key)
            lock.unlock()
        }
    }

    private struct FakeSecrets: SecretStore {
        var values: [String: String] = [:]
        func secret(forKey key: String) -> String? { values[key] }
        func setSecret(_ value: String?, forKey key: String) {}
    }

    private final class RecordedPayloads: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [[String: Any]] = []
        private var headers: [[String: String]] = []

        func append(json: [String: Any], requestHeaders: [String: String]) {
            lock.lock()
            items.append(json)
            headers.append(requestHeaders)
            lock.unlock()
        }

        var count: Int {
            lock.lock(); defer { lock.unlock() }
            return items.count
        }

        var allJSON: [[String: Any]] {
            lock.lock(); defer { lock.unlock() }
            return items
        }

        var allHeaders: [[String: String]] {
            lock.lock(); defer { lock.unlock() }
            return headers
        }
    }

    // MARK: - 1. Real Stdio Python MCP Round-Trip + Clean Shutdown & Timeout

    @Test("PurahMCPClient executes real stdio JSON-RPC 2.0 round-trip, caps output at 16,000 chars, caches tools/list, and terminates child on shutdown")
    func testStdioMCPRoundTripAndDeterministicShutdown() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_mcp_stdio_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rpcLogFile = tempDir.appendingPathComponent("rpc_methods.log")
        let mockScript = tempDir.appendingPathComponent("mock_mcp_server.py")

        let pythonSource = """
        import json, os, sys, time

        log_path = sys.argv[1]
        prefix = os.environ.get("PURAH_TEST_PREFIX", "missing")

        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method", "")
            with open(log_path, "a", encoding="utf-8") as f:
                f.write(method + "\\n")

            req_id = msg.get("id")
            if req_id is None:
                continue

            if method == "initialize":
                resp = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": "2024-11-05",
                        "capabilities": {"tools": {}},
                        "serverInfo": {"name": "mock-stdio", "version": "1.0"}
                    }
                }
            elif method == "tools/list":
                resp = {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "tools": [
                            {
                                "name": "echo_env",
                                "description": "Echoes query with env prefix",
                                "inputSchema": {
                                    "type": "object",
                                    "properties": {"query": {"type": "string"}},
                                    "required": ["query"]
                                },
                                "annotations": {"readOnlyHint": True}
                            },
                            {
                                "name": "noisy_dump",
                                "description": "Emits 25,000 chars",
                                "inputSchema": {"type": "object", "properties": {}}
                            }
                        ]
                    }
                }
            elif method == "tools/call":
                params = msg.get("params", {})
                name = params.get("name")
                args = params.get("arguments", {})
                if name == "echo_env":
                    text = f"{prefix}:{args.get('query', '')}"
                    resp = {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {"content": [{"type": "text", "text": text}], "isError": False}
                    }
                elif name == "noisy_dump":
                    resp = {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {"content": [{"type": "text", "text": "X" * 25000}], "isError": False}
                    }
                elif name == "hang_forever":
                    time.sleep(30)
                    continue
                else:
                    resp = {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32601, "message": "Unknown tool"}
                    }
            else:
                resp = {"jsonrpc": "2.0", "id": req_id, "result": {}}

            sys.stdout.write(json.dumps(resp) + "\\n")
            sys.stdout.flush()
        """
        try pythonSource.write(to: mockScript, atomically: true, encoding: .utf8)

        let server = AIMCPServerConfig(
            name: "demo-stdio",
            command: "/usr/bin/python3",
            arguments: "-u \"\(mockScript.path)\" \"\(rpcLogFile.path)\"",
            envJSON: #"{"PURAH_TEST_PREFIX":"ok-env"}"#,
            isEnabled: true
        )

        let client = PurahMCPClient(requestTimeout: 4.0)

        // 1. Discover tools (`initialize` -> `notifications/initialized` -> `tools/list`)
        let tools = try await client.listTools(for: server)
        #expect(tools.count == 2)
        #expect(tools[0].qualifiedName == "mcp__demo-stdio__echo_env")
        #expect(tools[0].isReadOnly == true)
        #expect(tools[1].qualifiedName == "mcp__demo-stdio__noisy_dump")

        // 2. Second `listTools` serves from config-hash cache without another RPC call
        let cachedTools = try await client.listTools(for: server)
        #expect(cachedTools == tools)
        let loggedBeforeInvalidate = try String(contentsOf: rpcLogFile, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        #expect(loggedBeforeInvalidate == ["initialize", "notifications/initialized", "tools/list"])

        // `invalidateCache()` forces a fresh `tools/list` over the existing warm stdio session
        await client.invalidateCache()
        _ = try await client.listTools(for: server)
        let loggedAfterInvalidate = try String(contentsOf: rpcLogFile, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        #expect(loggedAfterInvalidate == ["initialize", "notifications/initialized", "tools/list", "tools/list"])

        // 3. `tools/call` round-trip & 16,000-character output cap
        let echoResult = try await client.callTool(
            server: server,
            toolName: "echo_env",
            arguments: ["query": "hello-mcp"]
        )
        #expect(!echoResult.isError)
        #expect(echoResult.contentText == "ok-env:hello-mcp")

        let noisyResult = try await client.callTool(
            server: server,
            toolName: "noisy_dump"
        )
        #expect(noisyResult.contentText.count <= PurahMCPClient.maxToolOutputChars)
        #expect(noisyResult.contentText.hasSuffix("[Truncated]"))

        // 4. Verify live child PID and deterministic exit on `shutdown()`
        let pid = try #require(await client.activeProcessIdentifier(for: server))
        #expect(pid > 0)
        #expect(kill(pid, 0) == 0)

        await client.shutdown()
        #expect(await client.activeProcessIdentifier(for: server) == nil)
        #expect(await client.activeStdioServerCount == 0)

        // Confirm OS reaped child process
        var stillAlive = (kill(pid, 0) == 0)
        for _ in 0..<20 where stillAlive {
            try await Task.sleep(for: .milliseconds(15))
            stillAlive = (kill(pid, 0) == 0)
        }
        #expect(!stillAlive)

        // 5. Verify per-request timeout deterministically kills a wedged stdio server
        let shortTimeoutClient = PurahMCPClient(requestTimeout: 0.25)
        _ = try await shortTimeoutClient.listTools(for: server)
        let hungPid = try #require(await shortTimeoutClient.activeProcessIdentifier(for: server))

        await #expect(throws: PurahMCPClientError.timeout(serverName: "demo-stdio", seconds: 0.25)) {
            _ = try await shortTimeoutClient.callTool(server: server, toolName: "hang_forever")
        }
        #expect(await shortTimeoutClient.activeStdioServerCount == 0)
        var hungAlive = (kill(hungPid, 0) == 0)
        for _ in 0..<20 where hungAlive {
            try await Task.sleep(for: .milliseconds(15))
            hungAlive = (kill(hungPid, 0) == 0)
        }
        #expect(!hungAlive)
    }

    // MARK: - 2. Streamable HTTP MCP Round-Trip (JSON + SSE Framing + Session Header)

    @Test("PurahMCPClient supports Streamable HTTP MCP servers with Mcp-Session-Id propagation and SSE responses")
    func testStreamableHTTPMCPRoundTripAndSSEFraming() async throws {
        let recorded = RecordedPayloads()

        let client = PurahMCPClient(requestTimeout: 5.0) { request in
            let url = request.url!
            let bodyData = request.httpBody ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let reqHeaders = request.allHTTPHeaderFields ?? [:]
            recorded.append(json: json, requestHeaders: reqHeaders)

            let method = (json["method"] as? String) ?? ""
            let reqId = (json["id"] as? Int) ?? 0

            switch method {
            case "initialize":
                let respObj: [String: Any] = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": [
                        "protocolVersion": "2024-11-05",
                        "capabilities": ["tools": [String: Any]()],
                        "serverInfo": ["name": "http-mcp", "version": "1.0"]
                    ]
                ]
                let data = try JSONSerialization.data(withJSONObject: respObj)
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/json",
                        "Mcp-Session-Id": "sess-streamable-99"
                    ]
                )!
                return (data, http)

            case "notifications/initialized":
                let http = HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), http)

            case "tools/list":
                // Return Streamable HTTP SSE framing (`text/event-stream`)
                let sseBody = """
                event: message
                data: {"jsonrpc":"2.0","id":\(reqId),"result":{"tools":[{"name":"search_docs","description":"Search internal docs","inputSchema":{"type":"object","properties":{"q":{"type":"string"}},"required":["q"]},"annotations":{"readOnlyHint":true}}]}}

                """
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]
                )!
                return (Data(sseBody.utf8), http)

            case "tools/call":
                let params = (json["params"] as? [String: Any]) ?? [:]
                let args = (params["arguments"] as? [String: Any]) ?? [:]
                let query = (args["q"] as? String) ?? ""
                let respObj: [String: Any] = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": [
                        "content": [["type": "text", "text": "Doc hit for \(query)"]],
                        "isError": false
                    ]
                ]
                let data = try JSONSerialization.data(withJSONObject: respObj)
                let http = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (data, http)

            default:
                let http = HTTPURLResponse(url: url, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), http)
            }
        }

        let server = AIMCPServerConfig(
            name: "docs-http",
            command: "https://mcp.example.internal/mcp",
            envJSON: #"{"BEARER_TOKEN":"tok-secret"}"#,
            isEnabled: true
        )

        let tools = try await client.listTools(for: server)
        #expect(tools.count == 1)
        #expect(tools[0].qualifiedName == "mcp__docs-http__search_docs")
        #expect(tools[0].description == "Search internal docs")

        let callResult = try await client.callTool(
            server: server,
            toolName: "search_docs",
            arguments: ["q": "Swift 6 actors"]
        )
        #expect(!callResult.isError)
        #expect(callResult.contentText == "Doc hit for Swift 6 actors")

        let methods = recorded.allJSON.compactMap { $0["method"] as? String }
        #expect(methods == ["initialize", "notifications/initialized", "tools/list", "tools/call"])

        let allHeaders = recorded.allHeaders
        #expect(allHeaders[0]["Authorization"] == "Bearer tok-secret")
        // Subsequent calls carry Mcp-Session-Id returned by initialize
        #expect(allHeaders[1]["Mcp-Session-Id"] == "sess-streamable-99")
        #expect(allHeaders[2]["Mcp-Session-Id"] == "sess-streamable-99")
        #expect(allHeaders[3]["Mcp-Session-Id"] == "sess-streamable-99")
    }

    // MARK: - 3. AIToolOrchestrator Built-In Tools, Path Gates & Safety Invariant

    @Test("AIToolOrchestrator enforces role policy, path allowlists, enabled pod gates, and excludes mutating pod actions")
    func testToolOrchestratorPermissionsAndSafetyInvariant() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_orchestrator_\(UUID().uuidString)", isDirectory: true)
        let secretDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_unapproved_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secretDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            try? FileManager.default.removeItem(at: secretDir)
        }

        let approvedFile = tempDir.appendingPathComponent("notes.md")
        try "Line A\nLine B".write(to: approvedFile, atomically: true, encoding: .utf8)
        let unapprovedFile = secretDir.appendingPathComponent("private.txt")
        try "Top secret".write(to: unapprovedFile, atomically: true, encoding: .utf8)

        // Transform & Interpreter roles never receive a tool session
        let transformSession = await AIToolOrchestrator.buildSession(
            role: AIRolePreset.from(action: .translate),
            allowedPaths: [tempDir.path]
        )
        #expect(transformSession == nil)

        let interpreterSession = await AIToolOrchestrator.buildSession(
            role: AIRolePreset.from(action: .explainCode),
            allowedPaths: [tempDir.path]
        )
        #expect(interpreterSession == nil)

        // Assistant role assembles read-only workspace tools and never auto-exposes mutating actions
        var prefs = AIContextPreferences()
        prefs.setEnabled(true, for: .calendar)

        let session = try #require(await AIToolOrchestrator.buildSession(
            role: AIRolePreset.from(action: .ask),
            skillConfig: AIBuiltInSkillConfig(enableFileReadSkill: true, enableDirectoryListSkill: true),
            allowedPaths: [tempDir.path],
            contextPreferences: prefs,
            workspacePodReader: { podId in
                guard podId == "calendar" else { return nil }
                return PurahAIContextContribution(
                    podId: "calendar",
                    displayTitle: "Calendar",
                    summary: "2 events today",
                    items: ["10:00 Architecture Sync", "14:00 Design Review"]
                )
            }
        ))

        let toolNames = Set(session.tools.map(\.qualifiedName))
        #expect(toolNames == [
            AIToolOrchestrator.workspacePodToolName,
            AIToolOrchestrator.readFileToolName,
            AIToolOrchestrator.listDirectoryToolName
        ])
        #expect(session.tools.allSatisfy { $0.isReadOnly })

        // Approved file succeeds; unapproved path is rejected
        let okFile = await session.execute(AIToolCallRequest(
            callId: "c1",
            qualifiedName: AIToolOrchestrator.readFileToolName,
            argumentsJSON: #"{"path":"\#(approvedFile.path)"}"#
        ))
        #expect(!okFile.isError)
        #expect(okFile.content.contains("Line A"))
        #expect(okFile.step.sourceLabel == "Workspace")

        let deniedFile = await session.execute(AIToolCallRequest(
            callId: "c2",
            qualifiedName: AIToolOrchestrator.readFileToolName,
            argumentsJSON: #"{"path":"\#(unapprovedFile.path)"}"#
        ))
        #expect(deniedFile.isError)
        #expect(deniedFile.content.contains("Permission denied"))

        // Enabled pod succeeds; disabled pod ("clipboard") is rejected
        let okPod = await session.execute(AIToolCallRequest(
            callId: "c3",
            qualifiedName: AIToolOrchestrator.workspacePodToolName,
            argumentsJSON: #"{"podId":"calendar"}"#
        ))
        #expect(!okPod.isError)
        #expect(okPod.content.contains("10:00 Architecture Sync"))

        let deniedPod = await session.execute(AIToolCallRequest(
            callId: "c4",
            qualifiedName: AIToolOrchestrator.workspacePodToolName,
            argumentsJSON: #"{"podId":"clipboard"}"#
        ))
        #expect(deniedPod.isError)
        #expect(deniedPod.content.contains("not enabled"))
    }

    // MARK: - 4. Multi-Round OpenAI SSE + Anthropic SSE + HTTP 400 Fallback End-to-End

    @Test("OpenAI SSE multi-round tool loop executes workspace + MCP tools, records AIChatMessage.toolSteps, and preserves AIActionDraft approval cards")
    @MainActor
    func testOpenAIMultiRoundSSEToolLoopInPluginState() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_openai_loop_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let roadmapFile = tempDir.appendingPathComponent("roadmap.txt")
        try "Launch milestone: Friday 15:00".write(to: roadmapFile, atomically: true, encoding: .utf8)

        let mcpClient = PurahMCPClient(requestTimeout: 5.0) { request in
            let url = request.url!
            let json = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            let method = (json["method"] as? String) ?? ""
            let reqId = (json["id"] as? Int) ?? 1

            let payload: [String: Any]
            switch method {
            case "initialize":
                payload = ["jsonrpc": "2.0", "id": reqId, "result": ["protocolVersion": "2024-11-05", "capabilities": [String: Any]()]]
            case "notifications/initialized":
                return (Data(), HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: nil)!)
            case "tools/list":
                payload = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": [
                        "tools": [[
                            "name": "lookup_owner",
                            "description": "Looks up milestone owner",
                            "inputSchema": ["type": "object", "properties": ["team": ["type": "string"]]]
                        ]]
                    ]
                ]
            case "tools/call":
                payload = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": ["content": [["type": "text", "text": "Owner: Zelda"]], "isError": false]
                ]
            default:
                payload = ["jsonrpc": "2.0", "id": reqId, "result": [String: Any]()]
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!)
        }

        let openAIRequests = RecordedPayloads()
        let aiService = AIAssistantService(httpDataTransport: { request in
            let url = request.url!
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            let roundIndex = openAIRequests.count
            openAIRequests.append(json: body, requestHeaders: request.allHTTPHeaderFields ?? [:])

            if roundIndex == 0 {
                // Stream fragmented tool_calls across multiple SSE chunks
                let escapedPath = roadmapFile.path.replacingOccurrences(of: "\"", with: "\\\"")
                let sse = """
                data: {"model":"gpt-4o-2026","choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_file_1","type":"function","function":{"name":"purah_read_file","arguments":"{\\"path\\":\\""}}]}}]}

                data: {"model":"gpt-4o-2026","choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\(escapedPath)\\"}"}},{"index":1,"id":"call_mcp_2","type":"function","function":{"name":"mcp__team-dir__lookup_owner","arguments":"{\\"team\\":\\"core\\"}"}}]}}]}

                data: [DONE]

                """
                return (Data(sse.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            } else {
                // Round 2: stream final prose + structured purah-action approval draft (never auto-mutated!)
                let sse = """
                data: {"model":"gpt-4o-2026","choices":[{"delta":{"content":"Milestone is Friday 15:00 with Zelda.\\n\\n"}}]}

                data: {"model":"gpt-4o-2026","choices":[{"delta":{"content":"```purah-action\\n{\\"kind\\":\\"task\\",\\"title\\":\\"Sync with Zelda on Launch\\"}\\n```"}}]}

                data: [DONE]

                """
                return (Data(sse.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        })

        let storage = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
            "openAIModel": "gpt-4o"
        ])
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p82_openai", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p82_openai", customStorage: fileStorage)
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: FakeSecrets(values: ["ai.openAIAPIKey": "sk-test-openai"]),
            aiService: aiService,
            mcpClient: mcpClient
        )
        state.allowPath(tempDir.path)
        state.addMCPServer(name: "team-dir", command: "https://mcp.internal/dir")

        state.sendPrompt("Check the roadmap and propose a reminder", role: AIRolePreset.from(action: .ask))
        for _ in 0..<60 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!state.isStreaming)
        #expect(openAIRequests.count == 2)

        // Round 0 sent `tools`; Round 1 sent assistant `tool_calls` + 2 `role: "tool"` results
        let round0Tools = try #require(openAIRequests.allJSON[0]["tools"] as? [[String: Any]])
        #expect(round0Tools.count >= 2)
        let round1Messages = try #require(openAIRequests.allJSON[1]["messages"] as? [[String: Any]])
        let toolRoleMessages = round1Messages.filter { ($0["role"] as? String) == "tool" }
        #expect(toolRoleMessages.count == 2)

        // Verify persisted assistant message, toolSteps, and unexecuted AIActionDraft card
        let assistantMsg = try #require(state.activeSession?.messages.last(where: { $0.role == .assistant }))
        #expect(assistantMsg.resolvedModel == "gpt-4o-2026")
        #expect(assistantMsg.content.contains("Milestone is Friday 15:00 with Zelda."))
        #expect(assistantMsg.toolSteps.count == 2)
        #expect(assistantMsg.toolSteps[0].sourceLabel == "Workspace")
        #expect(assistantMsg.toolSteps[0].qualifiedName == AIToolOrchestrator.readFileToolName)
        #expect(assistantMsg.toolSteps[0].resultPreview.contains("Friday 15:00"))
        #expect(assistantMsg.toolSteps[1].sourceLabel == "team-dir")
        #expect(assistantMsg.toolSteps[1].displayTitle == "lookup_owner")
        #expect(assistantMsg.toolSteps[1].resultPreview.contains("Owner: Zelda"))

        let drafts = AIActionDraftParser.extractAll(from: assistantMsg.content)
        #expect(drafts.count == 1)
        #expect(drafts[0].kind == .task)
        #expect(drafts[0].title == "Sync with Zelda on Launch")

        // Verify disk round-trip persistence + legacy session backward compatibility
        repo.saveToDisk()
        let reloadedRepo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p82_openai", customStorage: fileStorage)
        let reloadedMsg = try #require(reloadedRepo.items.first?.messages.last(where: { $0.role == .assistant }))
        #expect(reloadedMsg.toolSteps == assistantMsg.toolSteps)

        let legacyJSON = #"{"role":"assistant","content":"Legacy turn without toolSteps"}"#
        let decodedLegacy = try JSONDecoder().decode(AIChatMessage.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.toolSteps.isEmpty)
        #expect(decodedLegacy.content == "Legacy turn without toolSteps")
    }

    @Test("Anthropic Messages SSE multi-round tool loop handles tool_use + input_json_delta + tool_result blocks")
    @MainActor
    func testAnthropicMultiRoundSSEToolLoopInPluginState() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_anthropic_loop_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mcpClient = PurahMCPClient(requestTimeout: 5.0) { request in
            let url = request.url!
            let json = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            let method = (json["method"] as? String) ?? ""
            let reqId = (json["id"] as? Int) ?? 1

            let payload: [String: Any]
            switch method {
            case "initialize":
                payload = ["jsonrpc": "2.0", "id": reqId, "result": ["protocolVersion": "2024-11-05", "capabilities": [String: Any]()]]
            case "notifications/initialized":
                return (Data(), HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: nil)!)
            case "tools/list":
                payload = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": [
                        "tools": [[
                            "name": "get_build_status",
                            "description": "Gets CI status",
                            "inputSchema": ["type": "object", "properties": ["branch": ["type": "string"]]]
                        ]]
                    ]
                ]
            case "tools/call":
                let params = (json["params"] as? [String: Any]) ?? [:]
                let args = (params["arguments"] as? [String: Any]) ?? [:]
                let branch = (args["branch"] as? String) ?? "unknown"
                payload = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": ["content": [["type": "text", "text": "Branch \(branch): GREEN"]], "isError": false]
                ]
            default:
                payload = ["jsonrpc": "2.0", "id": reqId, "result": [String: Any]()]
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!)
        }

        let anthropicRequests = RecordedPayloads()
        let aiService = AIAssistantService(httpDataTransport: { request in
            let url = request.url!
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            let roundIndex = anthropicRequests.count
            anthropicRequests.append(json: body, requestHeaders: request.allHTTPHeaderFields ?? [:])

            if roundIndex == 0 {
                let sse = """
                event: message_start
                data: {"type":"message_start","message":{"model":"claude-sonnet-4-20250514"}}

                event: content_block_start
                data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_ci_1","name":"mcp__ci-bot__get_build_status","input":{}}}

                event: content_block_delta
                data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\\"branch\\":"}}

                event: content_block_delta
                data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"\\"main\\"}"}}

                event: message_delta
                data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}

                """
                return (Data(sse.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            } else {
                let sse = """
                event: content_block_delta
                data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"CI on main is GREEN."}}

                event: message_delta
                data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

                """
                return (Data(sse.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        })

        let storage = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.httpAnthropic.rawValue,
            "anthropicModel": "claude-sonnet-4-20250514"
        ])
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_p82_anthropic",
            customStorage: PurahPluginFileStorage(pluginId: "ai_p82_anthropic", customBaseDirectory: tempDir)
        )
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: FakeSecrets(values: ["ai.anthropicAPIKey": "sk-ant-test"]),
            aiService: aiService,
            mcpClient: mcpClient
        )
        state.addMCPServer(name: "ci-bot", command: "https://mcp.internal/ci")

        state.sendPrompt("Is main green?", role: AIRolePreset.from(action: .ask))
        for _ in 0..<60 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!state.isStreaming)
        #expect(anthropicRequests.count == 2)

        // Verify Anthropic round 1 carries both top-level `tools` and `tool_result` user block
        #expect((anthropicRequests.allJSON[1]["tools"] as? [[String: Any]])?.isEmpty == false)
        let round1Msgs = try #require(anthropicRequests.allJSON[1]["messages"] as? [[String: Any]])
        let lastUserBlocks = try #require(round1Msgs.last?["content"] as? [[String: Any]])
        #expect((lastUserBlocks.first?["type"] as? String) == "tool_result")
        #expect((lastUserBlocks.first?["tool_use_id"] as? String) == "toolu_ci_1")
        #expect((lastUserBlocks.first?["content"] as? String) == "Branch main: GREEN")

        let assistantMsg = try #require(state.activeSession?.messages.last(where: { $0.role == .assistant }))
        #expect(assistantMsg.content == "CI on main is GREEN.")
        #expect(assistantMsg.resolvedModel == "claude-sonnet-4-20250514")
        #expect(assistantMsg.toolSteps.count == 1)
        #expect(assistantMsg.toolSteps[0].sourceLabel == "ci-bot")
        #expect(assistantMsg.toolSteps[0].displayTitle == "get_build_status")
    }

    @Test("Custom OpenAI-compatible endpoint returning HTTP 400 for unsupported tools falls back cleanly without tools")
    @MainActor
    func testOpenAICustomEndpointHTTP400FallbackWithoutTools() async throws {
        let requests = RecordedPayloads()
        let aiService = AIAssistantService(httpDataTransport: { request in
            let url = request.url!
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            requests.append(json: body, requestHeaders: [:])

            if body["tools"] != nil {
                let errJSON = #"{"error":{"message":"This model does not support tool calling."}}"#
                return (Data(errJSON.utf8), HTTPURLResponse(url: url, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }

            let sse = """
            data: {"model":"custom-chat","choices":[{"delta":{"content":"Answered after graceful fallback."}}]}

            data: [DONE]

            """
            return (Data(sse.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        })

        let session = try #require(await AIToolOrchestrator.buildSession(
            role: AIRolePreset.from(action: .ask),
            skillConfig: AIBuiltInSkillConfig(enableFileReadSkill: true, enableDirectoryListSkill: false)
        ))

        let output = try await aiService.streamChat(
            messages: [AIChatMessage(role: .user, content: "Hello")],
            provider: .httpOpenAI,
            apiKey: "sk-custom",
            endpoint: "https://proxy.example.com/v1",
            model: "custom-chat",
            toolSession: session
        )

        #expect(output == "Answered after graceful fallback.")
        #expect(requests.count == 2)
        #expect(requests.allJSON[0]["tools"] != nil)
        #expect(requests.allJSON[1]["tools"] == nil)
    }

    // MARK: - 5. Context-Aware LocalSkillMatcher Tests

    @Test("LocalSkillMatcher matches Xcode/Swift, GitHub PR URLs, and explicit query keywords while returning [] when unrelated")
    func testLocalSkillMatcherScoringAndAntiSpam() {
        let skills: [AILocalSkill] = [
            AILocalSkill(
                id: "write-swift",
                name: "write-swift",
                description: "Idiomatic Swift 6 strict concurrency and actor isolation patterns",
                trigger: "write-swift",
                directoryPath: "/tmp/skills/write-swift",
                promptTemplate: "Use actors.",
                isEnabled: true,
                source: .claude
            ),
            AILocalSkill(
                id: "code-review",
                name: "code-review",
                description: "Review pull request diffs along standards and spec axes",
                trigger: "code-review",
                directoryPath: "/tmp/skills/code-review",
                promptTemplate: "Review diff.",
                isEnabled: true,
                source: .claude
            ),
            AILocalSkill(
                id: "ask-sonner",
                name: "ask-sonner",
                description: "React toast notification component guide",
                trigger: "ask-sonner",
                directoryPath: "/tmp/skills/ask-sonner",
                promptTemplate: "Toast.",
                isEnabled: true,
                source: .claude
            ),
            AILocalSkill(
                id: "disabled-swift",
                name: "disabled-swift",
                description: "Disabled Swift helper",
                trigger: "disabled-swift",
                directoryPath: "/tmp/skills/disabled-swift",
                promptTemplate: "Off.",
                isEnabled: false,
                source: .custom
            )
        ]

        // 1. Xcode active window editing a .swift file recommends `write-swift` only
        let xcodeCtx = AmbientScreenContext(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "PurahMCPClient.swift — Purah"
        )
        let swiftMatches = LocalSkillMatcher.recommendedSkills(
            from: skills,
            screenContext: xcodeCtx,
            inputText: ""
        )
        #expect(swiftMatches.map(\.id) == ["write-swift"])

        // Excluding already-selected `activeSkill` removes it from suggestions
        let afterSelecting = LocalSkillMatcher.recommendedSkills(
            from: skills,
            screenContext: xcodeCtx,
            inputText: "",
            limit: 3,
            activeSkill: skills[0]
        )
        #expect(afterSelecting.isEmpty)

        // 2. Safari viewing a GitHub Pull Request recommends `code-review`
        let githubPRCtx = AmbientScreenContext(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "Fix race condition · Pull Request #128",
            browserURL: "https://github.com/org/repo/pull/128"
        )
        let prMatches = LocalSkillMatcher.recommendedSkills(
            from: skills,
            screenContext: githubPRCtx,
            inputText: "review this diff"
        )
        #expect(prMatches.first?.id == "code-review")
        #expect(!prMatches.contains(where: { $0.id == "ask-sonner" }))

        // 3. Unrelated window & prompt returns empty `[]` (zero spam)
        let calculatorCtx = AmbientScreenContext(
            appName: "Calculator",
            bundleIdentifier: "com.apple.calculator",
            windowTitle: "Calculator"
        )
        let unrelated = LocalSkillMatcher.recommendedSkills(
            from: skills,
            screenContext: calculatorCtx,
            inputText: "what is 19 * 23"
        )
        #expect(unrelated.isEmpty)
    }

    // MARK: - 6. Settings MCP Discovery & Bounded Loop Ceiling Tests

    @Test("AIAssistantPluginState.discoverMCPTools records discovered tool counts and enforces maxRounds = 4 loop bound")
    @MainActor
    func testSettingsMCPToolDiscoveryAndMaxRoundsBound() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_mcp_discover_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mcpClient = PurahMCPClient(requestTimeout: 3.0) { request in
            let url = request.url!
            if url.host == "broken.mcp.local" {
                return (Data("bad gateway".utf8), HTTPURLResponse(url: url, statusCode: 502, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let json = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            let method = (json["method"] as? String) ?? ""
            let reqId = (json["id"] as? Int) ?? 1
            if method == "notifications/initialized" {
                return (Data(), HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
            let result: [String: Any] = method == "tools/list"
                ? ["tools": [
                    ["name": "tool_a", "description": "A"],
                    ["name": "tool_b", "description": "B"],
                    ["name": "tool_c", "description": "C"]
                ]]
                : ["protocolVersion": "2024-11-05"]
            let data = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": reqId, "result": result])
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_p82_discover",
            customStorage: PurahPluginFileStorage(pluginId: "ai_p82_discover", customBaseDirectory: tempDir)
        )
        let state = AIAssistantPluginState(
            storage: MemoryStorage(),
            repository: repo,
            secretStore: FakeSecrets(),
            mcpClient: mcpClient
        )

        let okServer = AIMCPServerConfig(id: "srv-ok", name: "ok", command: "https://ok.mcp.local/v1")
        let badServer = AIMCPServerConfig(id: "srv-bad", name: "bad", command: "https://broken.mcp.local/v1")

        await state.discoverMCPTools(for: okServer)
        #expect(state.mcpDiscoveryCounts["srv-ok"] == 3)
        #expect(state.mcpDiscoveryErrors["srv-ok"] == nil)

        await state.discoverMCPTools(for: badServer)
        #expect(state.mcpDiscoveryCounts["srv-bad"] == nil)
        #expect(state.mcpDiscoveryErrors["srv-bad"]?.contains("502") == true)

        // Verify `maxRounds = 4` stops runaway tool loops deterministically (4 tool rounds + 1 final synthesis request = 5 HTTP calls max)
        let loopRequests = RecordedPayloads()
        let runawayService = AIAssistantService(httpDataTransport: { request in
            let url = request.url!
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            let idx = loopRequests.count
            loopRequests.append(json: body, requestHeaders: [:])

            if body["tools"] != nil {
                // Non-SSE JSON response continuously requesting another tool call
                let resp: [String: Any] = [
                    "model": "llama3.2",
                    "choices": [[
                        "message": [
                            "role": "assistant",
                            "tool_calls": [[
                                "id": "loop_\(idx)",
                                "type": "function",
                                "function": [
                                    "name": AIToolOrchestrator.listDirectoryToolName,
                                    "arguments": ["path": tempDir.path]
                                ]
                            ]]
                        ]
                    ]]
                ]
                let data = try JSONSerialization.data(withJSONObject: resp)
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            } else {
                let resp: [String: Any] = [
                    "model": "llama3.2",
                    "choices": [["message": ["role": "assistant", "content": "Bounded after 4 rounds."]]]
                ]
                let data = try JSONSerialization.data(withJSONObject: resp)
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        })

        let boundedSession = try #require(AIToolOrchestrator.buildLocalSession(
            role: AIRolePreset.from(action: .ask),
            skillConfig: AIBuiltInSkillConfig(enableFileReadSkill: false, enableDirectoryListSkill: true),
            allowedPaths: [tempDir.path]
        ))
        let finalOut = try await runawayService.streamChat(
            messages: [AIChatMessage(role: .user, content: "Loop test")],
            provider: .httpOllama,
            endpoint: "http://127.0.0.1:11434",
            model: "llama3.2",
            toolSession: boundedSession
        )
        #expect(finalOut == "Bounded after 4 rounds.")
        #expect(loopRequests.count == 5)
    }
}
