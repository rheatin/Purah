import Foundation
import Testing
@testable import PurahCore
@testable import PurahUI

private final class LockedPayloadsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var rawBodies: [Data] = []
    private var parsedBodies: [[String: Any]] = []

    func append(_ data: Data) {
        let parsed = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        lock.withLock {
            rawBodies.append(data)
            parsedBodies.append(parsed)
        }
    }

    var rawSnapshot: [Data] {
        lock.withLock { rawBodies }
    }

    var jsonSnapshot: [[String: Any]] {
        lock.withLock { parsedBodies }
    }
}

private final class MutablePodSummaryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var summary: String

    init(_ initial: String) {
        self.summary = initial
    }

    func get() -> String {
        lock.withLock { summary }
    }

    func set(_ value: String) {
        lock.withLock { summary = value }
    }
}

@MainActor
private final class MockCapabilityPodProvider: PurahPluginAICapabilityProvider {
    let podId: String
    let aiDisplayName: String
    private let summaryBox: MutablePodSummaryBox
    private let actions: [PurahAIActionDescriptor]

    init(
        podId: String,
        displayName: String,
        summaryBox: MutablePodSummaryBox,
        actions: [PurahAIActionDescriptor]
    ) {
        self.podId = podId
        self.aiDisplayName = displayName
        self.summaryBox = summaryBox
        self.actions = actions
    }

    func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        PurahAIContextContribution(
            podId: podId,
            displayTitle: aiDisplayName,
            summary: summaryBox.get(),
            items: ["Live item from \(podId)"]
        )
    }

    func declaredAIActions() -> [PurahAIActionDescriptor] {
        actions
    }
}

@Suite("Phase 9.4: Prompt Cache Prefix Stability & Old-Turn Context Engineering Tests", .serialized)
struct Phase9PromptCacheAndContextEngineeringTests {

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_p94_\(label)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func waitForStreamingIdle(_ state: AIAssistantPluginState) async throws {
        for _ in 0..<120 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func makeMockMCPClient(serverToolsJSONByURL: [String: String]) -> PurahMCPClient {
        PurahMCPClient(requestTimeout: 5.0) { request in
            let url = request.url!
            let json = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            let method = (json["method"] as? String) ?? ""
            let reqId = (json["id"] as? Int) ?? 0

            let payload: [String: Any]
            switch method {
            case "initialize":
                payload = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": [
                        "protocolVersion": "2024-11-05",
                        "capabilities": ["tools": [String: Any]()],
                        "serverInfo": ["name": url.host ?? "mcp", "version": "1.0"]
                    ]
                ]
            case "notifications/initialized":
                return (Data(), HTTPURLResponse(url: url, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: nil)!)
            case "tools/list":
                let rawToolsJSON = serverToolsJSONByURL[url.absoluteString] ?? "[]"
                let tools = (try? JSONSerialization.jsonObject(with: Data(rawToolsJSON.utf8)) as? [[String: Any]]) ?? []
                payload = [
                    "jsonrpc": "2.0",
                    "id": reqId,
                    "result": ["tools": tools]
                ]
            default:
                payload = ["jsonrpc": "2.0", "id": reqId, "result": [String: Any]()]
            }

            let data = try JSONSerialization.data(withJSONObject: payload)
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (data, response)
        }
    }

    // MARK: - 1. Static Instructions & Deterministic Tool Ordering

    @Test("AIActionDraftParser.staticInstructions excludes clock timestamps and sorts pluginActions deterministically by id")
    func testStaticInstructionsDeterminismAndClockSeparation() {
        let actionZ = PurahAIActionDescriptor(
            actionId: "z_stop",
            podId: "com.demo.zed",
            title: "Stop Zed",
            description: "Stop background worker"
        )
        let actionA = PurahAIActionDescriptor(
            actionId: "a_start",
            podId: "com.demo.alpha",
            title: "Start Alpha",
            description: "Start foreground worker"
        )

        let staticForward = AIActionDraftParser.staticInstructions(pluginActions: [actionA, actionZ])
        let staticReverse = AIActionDraftParser.staticInstructions(pluginActions: [actionZ, actionA])
        #expect(staticForward == staticReverse, "Plugin action registration order must never jitter static system prefix")
        #expect(staticForward.contains(AIActionDraftParser.actionFenceTag))
        #expect(staticForward.contains("com.demo.alpha"))
        #expect(staticForward.contains("com.demo.zed"))
        #expect(!staticForward.contains("The current date and time is"))
        #expect(!staticForward.contains("2026-"))

        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghai
        let t1000 = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 0))!
        let t1007 = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 7))!

        let clock1 = AIActionDraftParser.clockContextLine(now: t1000, timeZone: shanghai)
        let clock2 = AIActionDraftParser.clockContextLine(now: t1007, timeZone: shanghai)
        #expect(clock1.contains("2026-12-17 10:00"))
        #expect(clock1.contains("Asia/Shanghai"))
        #expect(clock2.contains("2026-12-17 10:07"))
        #expect(clock1 != clock2)
    }

    @Test("AIToolOrchestrator sorts built-in purah_* tools in fixed order followed by MCP tools sorted by qualifiedName")
    func testToolOrchestratorDeterministicOrder() async throws {
        let tempDir = try makeTempDir("tool_order")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let urlZeta = "https://mcp.internal/zeta"
        let urlAlpha = "https://mcp.internal/alpha"
        let mcpClient = makeMockMCPClient(serverToolsJSONByURL: [
            urlZeta: """
            [
              {"name":"z_deploy","description":"Deploy status","inputSchema":{"type":"object","properties":{"env":{"type":"string"}}}},
              {"name":"a_logs","description":"Read logs","inputSchema":{"type":"object","properties":{"service":{"type":"string"}}}}
            ]
            """,
            urlAlpha: """
            [
              {"name":"m_metrics","description":"Query metrics","inputSchema":{"type":"object","properties":{"metric":{"type":"string"}}}}
            ]
            """
        ])

        var prefs = AIContextPreferences()
        prefs.setEnabled(true, for: .calendar)

        let serverZeta = AIMCPServerConfig(id: "srv-z", name: "zeta", command: urlZeta, isEnabled: true)
        let serverAlpha = AIMCPServerConfig(id: "srv-a", name: "alpha", command: urlAlpha, isEnabled: true)

        let session1 = try #require(await AIToolOrchestrator.buildSession(
            role: AIRolePreset.from(action: .ask),
            skillConfig: AIBuiltInSkillConfig(enableFileReadSkill: true, enableDirectoryListSkill: true),
            allowedPaths: [tempDir.path],
            contextPreferences: prefs,
            mcpServers: [serverZeta, serverAlpha],
            mcpClient: mcpClient,
            workspacePodReader: { _ in nil }
        ))

        let session2 = try #require(await AIToolOrchestrator.buildSession(
            role: AIRolePreset.from(action: .ask),
            skillConfig: AIBuiltInSkillConfig(enableFileReadSkill: true, enableDirectoryListSkill: true),
            allowedPaths: [tempDir.path],
            contextPreferences: prefs,
            mcpServers: [serverAlpha, serverZeta],
            mcpClient: mcpClient,
            workspacePodReader: { _ in nil }
        ))

        let names1 = session1.tools.map(\.qualifiedName)
        let names2 = session2.tools.map(\.qualifiedName)
        #expect(names1 == names2)
        #expect(names1 == [
            AIToolOrchestrator.workspacePodToolName,
            AIToolOrchestrator.readFileToolName,
            AIToolOrchestrator.listDirectoryToolName,
            "mcp__alpha__m_metrics",
            "mcp__zeta__a_logs",
            "mcp__zeta__z_deploy"
        ])
    }

    // MARK: - 2. Byte-for-Byte Multi-Turn Prefix Stability & Anthropic Ephemeral Cache Breakpoints

    @Test("OpenAI and Anthropic multi-turn HTTP payloads keep system and tools 100% byte-identical across clock, window, workspace, and recalled memory shifts while UI messages stay clean")
    @MainActor
    func testMultiTurnByteIdenticalPrefixAndAnthropicCacheControl() async throws {
        let tempDir = try makeTempDir("prefix_stability")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p94_prefix_stability")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let t1000 = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 0))!
        let t1007 = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 10, minute: 7))!

        let mcpURL = "https://mcp.internal/ops"
        let mcpClient = makeMockMCPClient(serverToolsJSONByURL: [
            mcpURL: """
            [
              {"name":"z_trace","description":"Fetch distributed trace","inputSchema":{"type":"object","properties":{"traceId":{"type":"string"}},"required":["traceId"]}},
              {"name":"a_health","description":"Check service health","inputSchema":{"type":"object","properties":{"service":{"type":"string"}},"required":["service"]}}
            ]
            """
        ])

        for providerKind in [AIProviderKind.httpOpenAI, AIProviderKind.httpAnthropic, AIProviderKind.httpOllama] {
            let providerDir = tempDir.appendingPathComponent(providerKind.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: providerDir, withIntermediateDirectories: true)

            let storage = ScopedPluginStorage(pluginId: "ai_p94_\(providerKind.rawValue)", defaults: defaults)
            let fileStorage = PurahPluginFileStorage(
                pluginId: "ai_p94_\(providerKind.rawValue)",
                customBaseDirectory: providerDir
            )
            let repo = PurahDiskRepository<AIChatSession>(
                pluginId: "ai_p94_\(providerKind.rawValue)",
                customStorage: fileStorage
            )
            let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
            // Keep background consolidation deterministic (no async mutations to static core profile mid-test)
            let noopConsolidator = MemoryConsolidator(store: memoryStore, llmExtractor: { _, _ in
                #"{"actions":[{"type":"noop"}]}"#
            })

            // Seed static core profile item + two distinct contextual memories M1 (Chrome) & M2 (Xcode)
            _ = memoryStore.addManual(
                category: .profile,
                content: "Principal Swift 6 systems architect",
                namespace: PersonalMemoryNamespace.global,
                isPinned: true,
                salience: 5,
                now: t1000
            )
            _ = memoryStore.addManual(
                category: .project,
                content: "Memory M1: Chromium V8 TurboFan pipeline runs on port 9229",
                keywords: ["chromium", "turbofan", "v8"],
                namespace: PersonalMemoryNamespace.app("com.google.Chrome"),
                isPinned: false,
                salience: 3,
                now: t1000
            )
            _ = memoryStore.addManual(
                category: .project,
                content: "Memory M2: Purah release script verifies SigningIdentity.lock leaf certificate",
                keywords: ["signingidentity", "xcode", "certificate"],
                namespace: PersonalMemoryNamespace.app("com.apple.dt.Xcode"),
                isPinned: false,
                salience: 3,
                now: t1000
            )

            let workspaceStore = PurahWorkspaceStore(userDefaults: defaults)
            let bridge = PurahPluginAIBridge()
            let podSummaryBox = MutablePodSummaryBox("Focus timer: 22m remaining")
            bridge.register(MockCapabilityPodProvider(
                podId: "com.test.focus",
                displayName: "Focus Pod",
                summaryBox: podSummaryBox,
                actions: [
                    PurahAIActionDescriptor(
                        actionId: "pause_focus",
                        podId: "com.test.focus",
                        title: "Pause Focus",
                        description: "Pause current focus timer"
                    )
                ]
            ))

            let capturedPayloads = LockedPayloadsBox()
            let aiService = AIAssistantService(httpDataTransport: { request in
                let url = request.url!
                capturedPayloads.append(request.httpBody ?? Data())
                let sse: String
                if providerKind == .httpAnthropic {
                    sse = """
                    event: message_start
                    data: {"type":"message_start","message":{"model":"claude-sonnet-4-20250514"}}

                    event: content_block_delta
                    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Turn acknowledged."}}

                    event: message_delta
                    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}

                    """
                } else {
                    sse = """
                    data: {"model":"gpt-4.1","choices":[{"delta":{"content":"Turn acknowledged."}}]}

                    data: [DONE]

                    """
                }
                return (Data(sse.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            })

            let secrets = PersonalTestSecretStore(values: [
                "ai.openAIAPIKey": "sk-openai-test",
                "ai.anthropicAPIKey": "sk-ant-test"
            ])
            let state = AIAssistantPluginState(
                storage: storage,
                repository: repo,
                secretStore: secrets,
                aiService: aiService,
                pluginAIBridge: bridge,
                mcpClient: mcpClient,
                memoryStore: memoryStore,
                memoryConsolidator: noopConsolidator
            )
            state.boundStore = workspaceStore
            state.selectedProvider = providerKind
            state.allowPath(providerDir.path)
            var prefs = state.contextPreferences
            prefs.setPluginEnabled(true, for: "com.test.focus")
            state.contextPreferences = prefs
            state.addMCPServer(name: "ops", command: mcpURL)

            // Turn 1 at t = 10:00 with Chrome window A + recalled memory M1
            state.isScreenContextAttached = true
            state.liveScreenContext = AmbientScreenContext(
                appName: "Google Chrome",
                bundleIdentifier: "com.google.Chrome",
                windowTitle: "V8 TurboFan Pipeline Docs",
                browserURL: "https://v8.dev/docs/turbofan",
                capturedAt: t1000,
                level: .lightL1
            )
            state.sendPrompt(
                "Inspect Chromium V8 TurboFan pipeline",
                role: AIRolePreset.from(action: .ask),
                now: t1000
            )
            try await waitForStreamingIdle(state)
            await state.waitForPendingMemoryConsolidation()

            // Turn 2 at t = 10:07 with Xcode window B + recalled memory M2 + updated workspace pod state
            podSummaryBox.set("Focus timer: 15m remaining")
            state.liveScreenContext = AmbientScreenContext(
                appName: "Xcode",
                bundleIdentifier: "com.apple.dt.Xcode",
                windowTitle: "AIAssistantService.swift — Purah",
                capturedAt: t1007,
                level: .lightL1
            )
            state.sendPrompt(
                "Verify SigningIdentity.lock certificate check in Xcode",
                role: AIRolePreset.from(action: .ask),
                now: t1007
            )
            try await waitForStreamingIdle(state)
            await state.waitForPendingMemoryConsolidation()

            let allJSON = capturedPayloads.jsonSnapshot
            #expect(allJSON.count == 2)

            let turn1Body = allJSON[0]
            let turn2Body = allJSON[1]

            // Extract serialized `tools` bytes on Turn 1 and Turn 2 -> MUST BE 100% BYTE-IDENTICAL!
            let turn1Tools = try #require(turn1Body["tools"] as? [[String: Any]])
            let turn2Tools = try #require(turn2Body["tools"] as? [[String: Any]])
            let turn1ToolsBytes = try JSONSerialization.data(withJSONObject: turn1Tools, options: [.sortedKeys])
            let turn2ToolsBytes = try JSONSerialization.data(withJSONObject: turn2Tools, options: [.sortedKeys])
            #expect(turn1ToolsBytes == turn2ToolsBytes, "Serialized tools array must stay 100% byte-identical across turns for \(providerKind)")

            if providerKind == .httpAnthropic {
                // Verify Anthropic top-level `system` block format + `ephemeral` cache breakpoint
                let turn1SystemBlocks = try #require(turn1Body["system"] as? [[String: Any]])
                let turn2SystemBlocks = try #require(turn2Body["system"] as? [[String: Any]])
                #expect(turn1SystemBlocks.count == 1)
                #expect((turn1SystemBlocks[0]["type"] as? String) == "text")
                let sysCacheControl = try #require(turn1SystemBlocks[0]["cache_control"] as? [String: String])
                #expect(sysCacheControl == ["type": "ephemeral"])

                let sysText = try #require(turn1SystemBlocks[0]["text"] as? String)
                #expect(sysText.contains("Principal Swift 6 systems architect"))
                #expect(sysText.contains("pause_focus"))
                #expect(!sysText.contains("10:00"), "Static system prefix must never contain Turn 1 clock")
                #expect(!sysText.contains("10:07"), "Static system prefix must never contain Turn 2 clock")
                #expect(!sysText.contains("Google Chrome"))
                #expect(!sysText.contains("Memory M1"))

                let turn1SysBytes = try JSONSerialization.data(withJSONObject: turn1SystemBlocks, options: [.sortedKeys])
                let turn2SysBytes = try JSONSerialization.data(withJSONObject: turn2SystemBlocks, options: [.sortedKeys])
                #expect(turn1SysBytes == turn2SysBytes, "Anthropic serialized system payload must be 100% byte-identical across turns")

                // Verify Anthropic `tools` carries `cache_control: {"type": "ephemeral"}` ONLY on the final tool
                #expect(turn1Tools.count >= 5)
                for earlierTool in turn1Tools.dropLast() {
                    #expect(earlierTool["cache_control"] == nil)
                }
                let lastToolCacheControl = try #require(turn1Tools.last?["cache_control"] as? [String: String])
                #expect(lastToolCacheControl == ["type": "ephemeral"])

                // Verify Turn 2 outgoing user message carries updated 10:07 clock, Xcode window B, and Memory M2
                let turn2Messages = try #require(turn2Body["messages"] as? [[String: Any]])
                #expect(turn2Messages.count == 3) // [u1_clean, a1, u2_envelope]
                let turn1HistoricalUserWire = try #require(turn2Messages[0]["content"] as? String)
                #expect(turn1HistoricalUserWire == "Inspect Chromium V8 TurboFan pipeline")

                let turn2LatestUserWire = try #require(turn2Messages[2]["content"] as? String)
                #expect(turn2LatestUserWire.contains("2026-12-17 10:07"))
                #expect(turn2LatestUserWire.contains("Active App: Xcode"))
                #expect(turn2LatestUserWire.contains("AIAssistantService.swift"))
                #expect(turn2LatestUserWire.contains("Memory M2: Purah release script verifies SigningIdentity.lock"))
                #expect(turn2LatestUserWire.contains("Focus timer: 15m remaining"))
                #expect(turn2LatestUserWire.contains("Verify SigningIdentity.lock certificate check in Xcode"))
            } else {
                // Verify OpenAI `messages[0]` (`role == "system"`) is 100% byte-identical across Turn 1 and Turn 2
                let turn1Messages = try #require(turn1Body["messages"] as? [[String: Any]])
                let turn2Messages = try #require(turn2Body["messages"] as? [[String: Any]])
                let turn1SysMsg = try #require(turn1Messages.first)
                let turn2SysMsg = try #require(turn2Messages.first)
                #expect((turn1SysMsg["role"] as? String) == "system")

                let sysContent = try #require(turn1SysMsg["content"] as? String)
                #expect(sysContent.contains("Principal Swift 6 systems architect"))
                #expect(sysContent.contains("pause_focus"))
                #expect(!sysContent.contains("10:00"))
                #expect(!sysContent.contains("10:07"))

                let turn1SysBytes = try JSONSerialization.data(withJSONObject: turn1SysMsg, options: [.sortedKeys])
                let turn2SysBytes = try JSONSerialization.data(withJSONObject: turn2SysMsg, options: [.sortedKeys])
                #expect(turn1SysBytes == turn2SysBytes, "OpenAI serialized system message must be 100% byte-identical across turns")

                // Turn 2 messages: [system, u1_clean, a1, u2_envelope]
                #expect(turn2Messages.count == 4)
                let turn1HistoricalUserWire = try #require(turn2Messages[1]["content"] as? String)
                #expect(turn1HistoricalUserWire == "Inspect Chromium V8 TurboFan pipeline")

                let turn2LatestUserWire = try #require(turn2Messages[3]["content"] as? String)
                #expect(turn2LatestUserWire.contains("2026-12-17 10:07"))
                #expect(turn2LatestUserWire.contains("Active App: Xcode"))
                #expect(turn2LatestUserWire.contains("Memory M2: Purah release script verifies SigningIdentity.lock"))
                #expect(turn2LatestUserWire.contains("Verify SigningIdentity.lock certificate check in Xcode"))
            }

            // UI and persisted session messages MUST remain clean un-prefixed user prompts!
            let userBubbles = state.activeSession?.messages.filter { $0.role == .user } ?? []
            #expect(userBubbles.map(\.content) == [
                "Inspect Chromium V8 TurboFan pipeline",
                "Verify SigningIdentity.lock certificate check in Xcode"
            ])
        }
    }

    // MARK: - 3. Old-Turn Tool Result & Stale Ephemeral Context Clearing

    @Test("AIContextBudget.clearingStaleToolOutputs and fittingWithRollingSummary compact turns older than 2 assistant turns while keeping latest 2 turns intact and never mutating stored messages")
    @MainActor
    func testOldTurnToolResultAndEphemeralContextClearing() async throws {
        let staleWindowNoise = String(repeating: "OCR line from stale window capture. ", count: 24)
        let staleFileNoise = String(repeating: "let configValue = 42 // verbose source line\n", count: 20)
        let staleDirectoryNoise = (1...70).map { "ModuleFile_\($0)_WithLongIdentifier.swift" }.joined(separator: "\n")

        let u1Content = """
        [Active Window Context]
        App: Safari
        URL: https://developer.apple.com/documentation/swift
        \(staleWindowNoise)

        [File: /Users/dev/Project/Config.swift]
        ```swift
        \(staleFileNoise)
        ```

        What port does Config.swift bind to?
        """

        let a1 = AIChatMessage(
            role: .assistant,
            content: "Config.swift binds to port 8080.",
            toolSteps: [
                AIToolInvocationStep(
                    id: "call_1",
                    qualifiedName: "purah_read_file",
                    displayTitle: "Read File",
                    sourceLabel: "Workspace",
                    argumentsSummary: "path: Config.swift",
                    resultPreview: "let port = 8080\nlet host = \"127.0.0.1\" — verbose multi-line preview",
                    isError: false,
                    durationMs: 18
                )
            ]
        )

        let u2Content = """
        [Directory: /Users/dev/Project/Sources]
        \(staleDirectoryNoise)

        Which file handles TLS?
        """

        let a2 = AIChatMessage(
            role: .assistant,
            content: "ModuleFile_12 handles TLS.",
            toolSteps: [
                AIToolInvocationStep(
                    id: "call_2",
                    qualifiedName: "purah_list_directory",
                    displayTitle: "List Directory",
                    sourceLabel: "Workspace",
                    argumentsSummary: "path: Sources",
                    resultPreview: "ModuleFile_1...ModuleFile_60",
                    isError: false,
                    durationMs: 9
                )
            ]
        )

        let recentWindowNoise = String(repeating: "Recent Xcode editor diagnostics line. ", count: 24)
        let u3Content = """
        [Active Window Context]
        App: Xcode
        \(recentWindowNoise)

        Explain the TLS handshake timeout.
        """

        let a3 = AIChatMessage(
            role: .assistant,
            content: "The handshake timeout defaults to 10s.",
            toolSteps: [
                AIToolInvocationStep(
                    id: "call_3",
                    qualifiedName: "mcp__docs__lookup",
                    displayTitle: "lookup",
                    sourceLabel: "docs",
                    argumentsSummary: "q: handshake",
                    resultPreview: "Full recent MCP result: TLS handshake timeout is 10_000ms",
                    isError: false,
                    durationMs: 42
                )
            ]
        )

        let u4 = AIChatMessage(
            role: .user,
            content: "Should we raise that timeout to 15s?"
        )

        let storedMessages: [AIChatMessage] = [
            AIChatMessage(role: .user, content: u1Content),
            a1,
            AIChatMessage(role: .user, content: u2Content),
            a2,
            AIChatMessage(role: .user, content: u3Content),
            a3,
            u4
        ]
        let snapshotBefore = storedMessages

        // With 3 assistant turns (a1, a2, a3) and preserveRecentAssistantTurns = 2:
        // - Turn 1 (u1, a1) MUST be compacted!
        // - Turn 2 (u2, a2) and Turn 3 (u3, a3) and u4 MUST remain untouched!
        let budgeted = AIContextBudget.fittingWithRollingSummary(
            storedMessages,
            existingSummary: nil,
            previouslyConsolidatedCount: 0,
            systemPrompt: "You are Purah.",
            tokenBudget: 48_000
        )

        // Stored array is value-semantic and 100% unmutated
        #expect(storedMessages == snapshotBefore)
        #expect(storedMessages[1].toolSteps[0].resultPreview.contains("let port = 8080"))
        #expect(storedMessages[0].content.contains(staleWindowNoise))

        let kept = budgeted.keptMessages
        #expect(kept.count == 7)

        // Turn 1 user message: both >600-char `[Active Window Context]` and `[File: ...]` blocks cleared, actual question preserved!
        #expect(kept[0].content.contains("[Earlier window/file context cleared]"))
        #expect(!kept[0].content.contains(staleWindowNoise))
        #expect(!kept[0].content.contains(staleFileNoise))
        #expect(kept[0].content.contains("What port does Config.swift bind to?"))

        // Turn 1 assistant message: `toolSteps[0].resultPreview` compacted to exact 1-line placeholder
        #expect(kept[1].toolSteps[0].resultPreview == "[Cleared; purah_read_file (18ms)]")

        // Turn 2 (2nd most recent assistant turn) & Turn 3 (most recent assistant turn): kept in FULL detail!
        #expect(kept[2].content.contains(staleDirectoryNoise))
        #expect(kept[2].content.contains("Which file handles TLS?"))
        #expect(kept[3].toolSteps[0].resultPreview == "ModuleFile_1...ModuleFile_60")

        #expect(kept[4].content.contains(recentWindowNoise))
        #expect(kept[5].toolSteps[0].resultPreview == "Full recent MCP result: TLS handshake timeout is 10_000ms")
        #expect(kept[6].content == "Should we raise that timeout to 15s?")

        // Advance one more assistant turn (a4) -> now Turn 2 (u2, a2) crosses the 2-turn horizon and gets compacted too!
        var fourTurnHistory = storedMessages
        fourTurnHistory.append(AIChatMessage(
            role: .assistant,
            content: "Yes, 15s is safer on cellular.",
            toolSteps: [
                AIToolInvocationStep(
                    id: "call_4",
                    qualifiedName: "purah_read_workspace_pod",
                    displayTitle: "Read Workspace Pod",
                    sourceLabel: "Workspace",
                    argumentsSummary: "podId: notes",
                    resultPreview: "Latest note: target cellular p99 < 15s",
                    isError: false,
                    durationMs: 5
                )
            ]
        ))
        fourTurnHistory.append(AIChatMessage(role: .user, content: "Draft the config change."))

        let projectedFour = AIContextBudget.clearingStaleToolOutputs(in: fourTurnHistory, preserveRecentAssistantTurns: 2)
        #expect(projectedFour[1].toolSteps[0].resultPreview == "[Cleared; purah_read_file (18ms)]")
        #expect(projectedFour[2].content.contains("[Earlier window/file context cleared]"))
        #expect(!projectedFour[2].content.contains(staleDirectoryNoise))
        #expect(projectedFour[2].content.contains("Which file handles TLS?"))
        #expect(projectedFour[3].toolSteps[0].resultPreview == "[Cleared; purah_list_directory (9ms)]")
        // Latest 2 assistant turns (a3 at index 5, a4 at index 7) keep full previews!
        #expect(projectedFour[5].toolSteps[0].resultPreview == "Full recent MCP result: TLS handshake timeout is 10_000ms")
        #expect(projectedFour[7].toolSteps[0].resultPreview == "Latest note: target cellular p99 < 15s")

        // Verify end-to-end HTTP wire projection via AIAssistantService + AIAssistantPluginState leaves persisted session untouched
        let tempDir = try makeTempDir("e2e_clearing")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let suiteName = TestDefaults.uniqueName("p94_e2e_clearing")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let wirePayloads = LockedPayloadsBox()
        let service = AIAssistantService(httpDataTransport: { req in
            wirePayloads.append(req.httpBody ?? Data())
            let sse = "data: {\"model\":\"gpt-4.1\",\"choices\":[{\"delta\":{\"content\":\"Done.\"}}]}\n\ndata: [DONE]\n\n"
            return (Data(sse.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
        })
        let storage = ScopedPluginStorage(pluginId: "ai_p94_clear", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p94_clear", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p94_clear", customStorage: fileStorage)
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: PersonalTestSecretStore(values: ["ai.openAIAPIKey": "sk-test"]),
            aiService: service,
            memoryStore: PersonalMemoryStore(fileStorage: fileStorage)
        )
        state.selectedProvider = .httpOpenAI
        state.createNewSession()
        let sid = state.activeSessionId
        if let sIdx = state.sessions.firstIndex(where: { $0.id == sid }) {
            state.sessions[sIdx].messages = Array(storedMessages.dropLast()) // [u1, a1, u2, a2, u3, a3]
        }

        state.sendPrompt("Should we raise that timeout to 15s?", role: AIRolePreset.from(action: .ask))
        try await waitForStreamingIdle(state)

        let wireJSON = try #require(wirePayloads.jsonSnapshot.last)
        let wireMsgs = try #require(wireJSON["messages"] as? [[String: Any]])
        // [0]=system, [1]=u1_compacted, [2]=a1_compacted, [3]=u2, [4]=a2, [5]=u3, [6]=a3, [7]=u4
        let wireU1 = try #require(wireMsgs[1]["content"] as? String)
        let wireA1 = try #require(wireMsgs[2]["content"] as? String)
        let wireA3 = try #require(wireMsgs[6]["content"] as? String)
        #expect(wireU1.contains("[Earlier window/file context cleared]"))
        #expect(wireU1.contains("What port does Config.swift bind to?"))
        #expect(wireA1.contains("[Cleared; purah_read_file (18ms)]"))
        #expect(wireA3.contains("Full recent MCP result: TLS handshake timeout is 10_000ms"))

        // Persisted session messages in UI/disk remain completely untouched!
        let persistedSessionMsgs = try #require(state.activeSession?.messages)
        #expect(persistedSessionMsgs[0].content.contains(staleWindowNoise))
        #expect(persistedSessionMsgs[1].toolSteps[0].resultPreview.contains("let port = 8080"))
    }

    @Test("Phase 9.4 source files contain zero Unicode emojis")
    func testZeroUnicodeEmojisInPhase94Files() throws {
        let isBannedEmojiScalar: (Unicode.Scalar) -> Bool = { scalar in
            if scalar.properties.isEmojiPresentation { return true }
            switch scalar.value {
            case 0x1F300...0x1FAFF,
                 0x2600...0x27BF,
                 0xFE0F:
                return true
            default:
                return false
            }
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let auditedFiles = [
            "Sources/PurahCore/Services/AIActionDraft.swift",
            "Sources/PurahCore/Services/AIContextBudget.swift",
            "Sources/PurahCore/Services/AIToolOrchestrator.swift",
            "Tests/PurahCoreTests/Phase9PromptCacheAndContextEngineeringTests.swift"
        ]

        for relative in auditedFiles {
            let fileURL = repoRoot.appendingPathComponent(relative)
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let hasEmoji = content.unicodeScalars.contains(where: isBannedEmojiScalar)
            #expect(!hasEmoji, "Found prohibited Unicode emoji in \(relative)")
        }
    }
}

private final class PersonalTestSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    init(values: [String: String] = [:]) {
        self.values = values
    }

    func secret(forKey key: String) -> String? {
        lock.withLock { values[key] }
    }

    func setSecret(_ value: String?, forKey key: String) {
        lock.withLock {
            if let value { values[key] = value } else { values.removeValue(forKey: key) }
        }
    }

    func removeSecret(forKey key: String) {
        _ = lock.withLock { values.removeValue(forKey: key) }
    }
}
