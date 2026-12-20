// Tests/PurahCoreTests/Phase6AIBridgeAndAssistantTests.swift
import Testing
import Foundation
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 6.1: Personal Assistant AI & Open Plugin <-> AI Bridge", .serialized)
@MainActor
struct Phase6AIBridgeAndAssistantTests {

    // MARK: - Isolated Test Helpers

    private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: String] = [:]
        func secret(forKey key: String) -> String? { lock.withLock { map[key] } }
        func setSecret(_ value: String?, forKey key: String) {
            lock.withLock {
                if let value, !value.isEmpty { map[key] = value } else { map.removeValue(forKey: key) }
            }
        }
    }

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func get() -> T { lock.withLock { value } }
        func set(_ newValue: T) { lock.withLock { value = newValue } }
    }

    private func makeIsolatedTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedAIState(
        defaults: UserDefaults,
        tempDir: URL,
        secretStore: InMemorySecretStore = InMemorySecretStore(),
        bridge: PurahPluginAIBridge = PurahPluginAIBridge(),
        transport: AIAssistantService.StreamTransport? = nil
    ) -> AIAssistantPluginState {
        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_phase6_test",
            customStorage: PurahPluginFileStorage(pluginId: "ai_phase6_test", customBaseDirectory: tempDir)
        )
        let service = AIAssistantService(transport: transport ?? { _, _, _, _ in "ok" })
        return AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: secretStore,
            aiService: service,
            pluginAIBridge: bridge
        )
    }

    // MARK: - 1. Named HTTP Provider Profiles & Backward-Compatible Migration

    @Test("Migrates legacy single OpenAI & Anthropic settings seamlessly into named profiles")
    func testLegacyHTTPSettingsMigration() throws {
        let suite = TestDefaults.uniqueName("phase6_http_migration")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-p6-mig")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        storage.set("https://proxy.example.invalid/v1", forKey: "openAIBaseURL")
        storage.set("gpt-4.1-mini", forKey: "openAIModel")
        storage.set("claude-sonnet-4-20250514", forKey: "anthropicModel")
        let secrets = InMemorySecretStore()
        secrets.setSecret("sk-legacy-openai", forKey: "ai.openAIAPIKey")
        secrets.setSecret("sk-legacy-anthropic", forKey: "ai.anthropicAPIKey")

        let state = makeIsolatedAIState(defaults: defaults, tempDir: tempDir, secretStore: secrets)
        let openAIProfile = state.activeHTTPProfile(for: .openAICompatible)
        #expect(openAIProfile.id == AIHTTPProviderProfile.defaultOpenAIProfileId)
        #expect(openAIProfile.baseURL == "https://proxy.example.invalid/v1")
        #expect(openAIProfile.model == "gpt-4.1-mini")
        #expect(openAIProfile.maxTokens == nil)
        #expect(state.apiKey(for: openAIProfile) == "sk-legacy-openai")

        let anthropicProfile = state.activeHTTPProfile(for: .anthropic)
        #expect(anthropicProfile.id == AIHTTPProviderProfile.defaultAnthropicProfileId)
        #expect(anthropicProfile.model == "claude-sonnet-4-20250514")
        #expect(state.apiKey(for: anthropicProfile) == "sk-legacy-anthropic")

        state.selectedProvider = .httpOpenAI
        let snapshot = state.currentSettingsSnapshot
        #expect(snapshot.endpoint == "https://proxy.example.invalid/v1")
        #expect(snapshot.model == "gpt-4.1-mini")
        #expect(snapshot.apiKey == "sk-legacy-openai")
        #expect(snapshot.maxTokens == nil)
    }

    @Test("Supports multiple named HTTP profiles (OpenRouter, DeepSeek, Custom Anthropic) with isolated secrets and custom baseURL/maxTokens")
    func testMultipleHTTPProviderProfiles() throws {
        let suite = TestDefaults.uniqueName("phase6_http_profiles")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-p6-profiles")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secrets = InMemorySecretStore()
        secrets.setSecret("sk-default-oai", forKey: "ai.openAIAPIKey")
        let state = makeIsolatedAIState(defaults: defaults, tempDir: tempDir, secretStore: secrets)

        let openRouter = state.addHTTPProfile(.openRouterPreset(id: "openrouter-1"), apiKey: "sk-or-123")
        let deepSeek = state.addHTTPProfile(.deepSeekPreset(id: "deepseek-1"), apiKey: "sk-ds-456")
        var customAnthropic = AIHTTPProviderProfile.customAnthropicPreset(id: "anthropic-proxy")
        customAnthropic.baseURL = "https://anthropic-proxy.internal.invalid/v1"
        customAnthropic.maxTokens = 8192
        let addedAnthropic = state.addHTTPProfile(customAnthropic, apiKey: "sk-ant-proxy")

        // Switch to OpenRouter and verify resolved snapshot
        state.selectedProvider = .httpOpenAI
        state.selectHTTPProfile(openRouter.id, for: .openAICompatible)
        let orSnap = state.currentSettingsSnapshot
        #expect(orSnap.endpoint == "https://openrouter.ai/api/v1")
        #expect(orSnap.apiKey == "sk-or-123")
        #expect(orSnap.profileName == "OpenRouter")

        // Switch to DeepSeek and verify secret isolation
        state.selectHTTPProfile(deepSeek.id, for: .openAICompatible)
        let dsSnap = state.currentSettingsSnapshot
        #expect(dsSnap.endpoint == "https://api.deepseek.com/v1")
        #expect(dsSnap.apiKey == "sk-ds-456")
        #expect(dsSnap.model == "deepseek-chat")

        // Switch to Custom Anthropic and verify custom baseURL + maxTokens + disk reload via AISettingsSnapshot.load
        state.selectedProvider = .httpAnthropic
        state.selectHTTPProfile(addedAnthropic.id, for: .anthropic)
        state.save()

        let reloaded = AISettingsSnapshot.load(
            storage: ScopedPluginStorage(pluginId: "ai", defaults: defaults),
            secretStore: secrets
        )
        #expect(reloaded.provider == .httpAnthropic)
        #expect(reloaded.endpoint == "https://anthropic-proxy.internal.invalid/v1")
        #expect(reloaded.apiKey == "sk-ant-proxy")
        #expect(reloaded.maxTokens == 8192)
        #expect(reloaded.profileId == addedAnthropic.id)

        let avail = AIAssistantAvailability.current(
            storage: ScopedPluginStorage(pluginId: "ai", defaults: defaults),
            secretStore: secrets
        )
        #expect(avail.state == .configuredUnverified)
        #expect(avail.detail == addedAnthropic.model)

        // Deleting an active custom profile cleans up its secret and falls back cleanly
        state.deleteHTTPProfile(id: deepSeek.id)
        #expect(secrets.secret(forKey: deepSeek.secretKey) == nil)
        #expect(!state.httpProviderProfiles.contains(where: { $0.id == deepSeek.id }))
    }

    @Test("Anthropic SSE parser decodes both thinking_delta and text_delta events")
    func testAnthropicThinkingAndTextDeltas() {
        let thinkingEvent: [String: Any] = [
            "type": "content_block_delta",
            "delta": [
                "type": "thinking_delta",
                "thinking": "Let me check the calendar."
            ]
        ]
        let textEvent: [String: Any] = [
            "type": "content_block_delta",
            "delta": [
                "type": "text_delta",
                "text": "You are free at 3 PM."
            ]
        ]
        let ignoredEvent: [String: Any] = ["type": "ping"]

        #expect(AIAssistantService.parseAnthropicSSEEvent(thinkingEvent) == "<think>Let me check the calendar.</think>")
        #expect(AIAssistantService.parseAnthropicSSEEvent(textEvent) == "You are free at 3 PM.")
        #expect(AIAssistantService.parseAnthropicSSEEvent(ignoredEvent) == nil)
    }

    // MARK: - 2. Apple Intelligence Multi-Turn Memory

    @Test("Apple Intelligence prompt builder preserves multi-turn history, drops error bubbles, and respects budget")
    func testAppleIntelligenceMultiTurnPrompt() {
        // Single turn returns bare prompt untouched
        let single = AIAssistantService.appleIntelligencePrompt(messages: [
            AIChatMessage(role: .user, content: "What is on my schedule?")
        ])
        #expect(single == "What is on my schedule?")

        // Multi-turn preserves prior conversation and excludes error & system messages
        let multi = AIAssistantService.appleIntelligencePrompt(messages: [
            AIChatMessage(role: .system, content: "internal system"),
            AIChatMessage(role: .user, content: "My flight is JL123."),
            AIChatMessage(role: .assistant, content: "Got it, I noted flight JL123."),
            AIChatMessage(role: .assistant, content: "Network timeout", isError: true),
            AIChatMessage(role: .user, content: "Add a reminder 2 hours before it.")
        ])
        #expect(multi.contains("Conversation history:"))
        #expect(multi.contains("User: My flight is JL123."))
        #expect(multi.contains("Assistant: Got it, I noted flight JL123."))
        #expect(!multi.contains("Network timeout"))
        #expect(!multi.contains("internal system"))
        #expect(multi.contains("Current user message:\nAdd a reminder 2 hours before it."))

        // Tight budget drops oldest turns first while keeping the newest turn intact
        let longHistory = [
            AIChatMessage(role: .user, content: String(repeating: "OLD ", count: 80)),
            AIChatMessage(role: .assistant, content: "Recent answer about groceries"),
            AIChatMessage(role: .user, content: "Buy milk too")
        ]
        let trimmed = AIAssistantService.appleIntelligencePrompt(messages: longHistory, budget: 220)
        #expect(trimmed.contains("Recent answer about groceries"))
        #expect(trimmed.contains("Buy milk too"))
        #expect(!trimmed.contains("OLD OLD OLD"))
    }

    // MARK: - 3. CLI Session Provenance & --model Argument Passing

    @Test("CLI session IDs are scoped by executable provenance so switching CLIs never passes a foreign session ID")
    func testCLISessionProvenanceHygiene() throws {
        let session = AIChatSession(
            title: "CLI Chat",
            cliSessionId: "claude-sess-001",
            cliSessionExecutableId: AIAssistantService.cliSessionOwnerId(executable: .claude, cliPath: nil)
        )
        #expect(session.resumableCLISessionId(for: "claude") == "claude-sess-001")
        #expect(session.resumableCLISessionId(for: "codex") == nil)
        #expect(session.resumableCLISessionId(for: "pi") == nil)

        // Legacy untagged session fails safe (nil) instead of risking cross-CLI corruption
        let legacy = AIChatSession(title: "Legacy", cliSessionId: "untagged-123", cliSessionExecutableId: nil)
        #expect(legacy.resumableCLISessionId(for: "claude") == nil)

        // Custom CLI binaries distinguish distinct paths
        let customA = AIAssistantService.cliSessionOwnerId(executable: .custom, cliPath: "/usr/local/bin/agent-a")
        let customB = AIAssistantService.cliSessionOwnerId(executable: .custom, cliPath: "/usr/local/bin/agent-b")
        #expect(customA != customB)

        // Codable round-trip preserves cliSessionExecutableId
        let data = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(AIChatSession.self, from: data)
        #expect(decoded.cliSessionId == "claude-sess-001")
        #expect(decoded.cliSessionExecutableId == "claude")
    }

    @Test("resolveCLIArguments passes --model for Claude, Codex, and Pi and substitutes {model} for custom templates")
    func testCLIModelArgumentInjection() {
        let claudeArgs = AIAssistantService.resolveCLIArguments(
            executable: .claude,
            cliPath: "/usr/local/bin/claude",
            promptText: "hello",
            model: "claude-sonnet-4-20250514"
        )
        #expect(claudeArgs.contains("--model"))
        #expect(claudeArgs.contains("claude-sonnet-4-20250514"))

        let codexArgs = AIAssistantService.resolveCLIArguments(
            executable: .codex,
            cliPath: "/opt/homebrew/bin/codex",
            promptText: "hello",
            model: "o3-mini"
        )
        #expect(codexArgs.first == "exec")
        #expect(codexArgs.dropFirst().prefix(2) == ["--model", "o3-mini"])

        let piArgs = AIAssistantService.resolveCLIArguments(
            executable: .pi,
            cliPath: "/opt/homebrew/bin/pi",
            promptText: "hello",
            model: "sonnet"
        )
        #expect(piArgs.contains("--model"))
        #expect(piArgs.contains("sonnet"))

        // "default" or empty model adds no --model flag
        let defaultArgs = AIAssistantService.resolveCLIArguments(
            executable: .claude,
            cliPath: "/usr/local/bin/claude",
            promptText: "hello",
            model: "default"
        )
        #expect(!defaultArgs.contains("--model"))

        // Custom template substitutes {model}
        let customArgs = AIAssistantService.resolveCLIArguments(
            executable: .custom,
            cliPath: "/usr/local/bin/mycli",
            customCLIArguments: "run -m {model} {prompt}",
            promptText: "hello",
            model: "fast-v2"
        )
        #expect(customArgs == ["run", "-m", "fast-v2", "hello"])
    }

    // MARK: - 4. Multi-Action Draft Parsing & Plugin Actions

    @Test("AIActionDraftParser extracts multiple actions across separate blocks and JSON arrays, including plugin_action")
    func testMultiActionAndPluginActionParsing() throws {
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let multiBlockAnswer = """
        I prepared three actions for your afternoon.

        ```purah-action
        {"kind":"event","title":"Design Sync","start":"2026-11-05T14:00:00+08:00"}
        ```

        ```purah-action
        {"kind":"task","title":"Send slides","start":"2026-11-05T13:30:00+08:00"}
        ```

        ```purah-action
        {"kind":"plugin_action","podId":"com.demo.focus","actionId":"start_timer","title":"Start 25m Focus","parameters":{"minutes":25,"label":"Prep"}}
        ```

        Let me know if you want to adjust anything.
        """

        let drafts = AIActionDraftParser.extractAll(from: multiBlockAnswer, timeZone: shanghai)
        #expect(drafts.count == 3)
        #expect(drafts[0].kind == .event)
        #expect(drafts[0].title == "Design Sync")
        #expect(drafts[1].kind == .task)
        #expect(drafts[1].title == "Send slides")
        #expect(drafts[2].kind == .pluginAction)
        #expect(drafts[2].podId == "com.demo.focus")
        #expect(drafts[2].actionId == "start_timer")
        #expect(drafts[2].parameters["minutes"] == "25")
        #expect(drafts[2].parameters["label"] == "Prep")

        let stripped = AIActionDraftParser.strippingActionBlock(from: multiBlockAnswer)
        #expect(!stripped.contains("purah-action"))
        #expect(!stripped.contains("start_timer"))
        #expect(stripped.contains("I prepared three actions for your afternoon."))
        #expect(stripped.contains("Let me know if you want to adjust anything."))

        // Single block containing a JSON array of actions
        let arrayAnswer = """
        Here are both actions:
        ```purah-action
        [
          {"kind":"note","title":"Summary","notes":"Key bullet"},
          {"kind":"plugin_action","podId":"clipboard","actionId":"copy_text","title":"Copy summary","parameters":{"text":"Key bullet"}}
        ]
        ```
        """
        let arrayDrafts = AIActionDraftParser.extractAll(from: arrayAnswer, timeZone: shanghai)
        #expect(arrayDrafts.count == 2)
        #expect(arrayDrafts[0].kind == .note)
        #expect(arrayDrafts[1].kind == .pluginAction)
        #expect(arrayDrafts[1].podId == "clipboard")

        // Instructions include dynamically registered plugin actions
        let descriptor = PurahAIActionDescriptor(
            actionId: "log_water",
            podId: "com.demo.hydration",
            title: "Log Water",
            description: "Record water intake in milliliters",
            parametersHint: "ml (number)",
            requiresApproval: true
        )
        let instructions = AIActionDraftParser.instructions(pluginActions: [descriptor])
        #expect(instructions.contains("plugin_action"))
        #expect(instructions.contains("com.demo.hydration"))
        #expect(instructions.contains("log_water"))
    }

    // MARK: - 5. End-to-End Open Plugin <-> AI Bridge (Built-in + JS + C-ABI)

    @Test("Built-in personal assistant pods (Notes, Calendar, Todos, Clipboard) publish context and execute actions via PurahPluginAIBridge")
    func testBuiltInPodsThroughAIBridge() throws {
        let suite = TestDefaults.uniqueName("phase6_builtin_bridge")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-p6-builtin")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let bridge = PurahPluginAIBridge()

        // Isolated Notes plugin
        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes_p6", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes_p6", customBaseDirectory: tempDir)
        )
        _ = notesState.createNote(title: "Trip Plan", tag: "Personal", content: "Book train tickets")
        let notesPlugin = QuickNotesPlugin(state: notesState)

        // Isolated Calendar plugin
        let calState = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "cal_p6", defaults: defaults))
        calState.events = [
            CalendarEventItem(
                id: "ev-1",
                title: "Dentist",
                calendarTitle: "Personal",
                startTime: Date().addingTimeInterval(3600),
                endTime: Date().addingTimeInterval(5400)
            )
        ]
        let calPlugin = CalendarPlugin(state: calState)

        // Isolated Todos plugin
        let todoState = TodoPluginState(storage: ScopedPluginStorage(pluginId: "todo_p6", defaults: defaults))
        todoState.todos = [
            TodoItem(id: "local-1", title: "Buy coffee beans", listTitle: "Errands", isCompleted: false)
        ]
        let todoPlugin = TodoPlugin(state: todoState)

        // Isolated Clipboard plugin
        let clipService = SystemClipboardSyncService(storageDirectory: tempDir.appendingPathComponent("clip", isDirectory: true))
        let clipState = ClipboardPluginState(
            storage: ScopedPluginStorage(pluginId: "clip_p6", defaults: defaults),
            service: clipService
        )
        clipState.items = [ClipboardItem(type: .text("https://purah.example"))]
        let clipPlugin = ClipboardPlugin(state: clipState)

        bridge.register(notesPlugin)
        bridge.register(calPlugin)
        bridge.register(todoPlugin)
        bridge.register(clipPlugin)

        // Selective context collection only queries enabled pods
        let selectedContext = bridge.collectContext(store: store, enabledPodIds: ["notes", "todo"])
        #expect(Set(selectedContext.map(\.podId)) == Set(["notes", "todo"]))
        #expect(selectedContext.first(where: { $0.podId == "notes" })?.items.joined().contains("Trip Plan") == true)
        #expect(selectedContext.first(where: { $0.podId == "todo" })?.items.joined().contains("Buy coffee beans") == true)

        // Execute Notes action through bridge
        let createNoteRes = bridge.executeAction(
            podId: "notes",
            actionId: "create_note",
            parameters: ["title": "Packing List", "content": "- Passport\n- Charger"],
            store: store
        )
        #expect(createNoteRes.succeeded)
        #expect(notesState.documents.contains(where: { $0.title == "Packing List" }))

        // Execute Todos actions through bridge
        let createTaskRes = bridge.executeAction(
            podId: "todo",
            actionId: "create_task",
            parameters: ["title": "Water plants"],
            store: store
        )
        #expect(createTaskRes.succeeded)
        #expect(todoState.incompleteTodos.contains(where: { $0.title == "Water plants" }))

        let completeTaskRes = bridge.executeAction(
            podId: "todo",
            actionId: "complete_task",
            parameters: ["title": "Buy coffee beans"],
            store: store
        )
        #expect(completeTaskRes.succeeded)
        #expect(todoState.todos.first(where: { $0.id == "local-1" })?.isCompleted == true)

        // Execute Calendar action through bridge (testing environment adds locally without EventKit)
        let createEventRes = bridge.executeAction(
            podId: "calendar",
            actionId: "create_event",
            parameters: ["title": "Dinner", "start": "2026-11-10T19:00:00+08:00"],
            store: store
        )
        #expect(createEventRes.succeeded)
        #expect(calState.events.contains(where: { $0.title == "Dinner" }))

        // Execute Clipboard action through bridge (testing environment updates items without touching general pasteboard)
        let copyRes = bridge.executeAction(
            podId: "clipboard",
            actionId: "copy_text",
            parameters: ["text": "Copied via AI Bridge"],
            store: store
        )
        #expect(copyRes.succeeded)
        #expect(clipState.items.first?.type.summary.contains("Copied via AI Bridge") == true)
    }

    @Test("External JS plugin publishes AI context, declares/executes actions, and invokes host-gated purah.askAI")
    func testExternalJSPluginAIBridgeAndAskAIGate() async throws {
        let suite = TestDefaults.uniqueName("phase6_js_bridge")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-p6-js")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let bridge = PurahPluginAIBridge()

        let jsScript = """
        function getAIContext(ctx) {
            var ml = purah.storage.get('ml') || 500;
            return {
                displayTitle: 'Hydration Tracker',
                summary: ml + ' ml logged today',
                items: ['Today: ' + ml + ' ml / 2000 ml goal']
            };
        }

        function getAIActions(ctx) {
            return [{
                actionId: 'add_water',
                title: 'Log Water',
                description: 'Add water intake in milliliters',
                parametersHint: 'ml (number)',
                requiresApproval: true
            }];
        }

        function executeAIAction(actionId, params, ctx) {
            if (actionId === 'add_water') {
                var amount = parseInt(params.ml || '250', 10);
                var current = purah.storage.get('ml') || 500;
                var next = current + amount;
                purah.storage.set('ml', next);
                return { succeeded: true, message: 'Logged +' + amount + ' ml (total ' + next + ' ml)' };
            }
            return { succeeded: false, message: 'Unknown action' };
        }

        function triggerAskAI(promptText) {
            purah.askAI(promptText, {
                system: 'Be concise',
                privacy: 'localOnly',
                requestId: 'req-js-1',
                onResponse: function(answer, error) {
                    purah.storage.set('lastAnswer', answer || '');
                    purah.storage.set('lastError', error || '');
                }
            });
            return 'dispatched';
        }

        module.exports = {
            getAIContext: getAIContext,
            getAIActions: getAIActions,
            executeAIAction: executeAIAction,
            triggerAskAI: triggerAskAI
        };
        """

        // 1. JS plugin WITH usesAI: true
        let allowedManifest = PurahPluginManifest(
            id: "com.test.js.hydration",
            displayName: "Hydration",
            systemIcon: "drop.fill",
            description: "Hydration JS plugin",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#0A84FF",
            usesAI: true
        )
        let allowedSandbox = JSPluginSandbox(
            pluginId: allowedManifest.id,
            source: jsScript,
            userDefaults: defaults
        )
        let jsPlugin = JSBackedPodPlugin(
            manifest: allowedManifest,
            packageURL: tempDir,
            sandbox: allowedSandbox
        )
        defer { jsPlugin.invalidate() }

        let receivedRequest = LockedBox<PurahABIAIRequest?>(nil)
        jsPlugin.aiAskHandler = { request in
            receivedRequest.set(request)
            return "Drink 250 ml now."
        }

        bridge.register(jsPlugin)

        // Verify context & action discovery through PurahPluginAIBridge
        let contexts = bridge.collectContext(store: store, enabledPodIds: [allowedManifest.id])
        #expect(contexts.count == 1)
        #expect(contexts[0].podId == allowedManifest.id)
        #expect(contexts[0].summary == "500 ml logged today")

        let actions = bridge.declaredActions(for: allowedManifest.id)
        #expect(actions.count == 1)
        #expect(actions[0].actionId == "add_water")
        #expect(actions[0].podId == allowedManifest.id)

        // Execute JS action through bridge and verify mutated state reflects in next context snapshot
        let execResult = bridge.executeAction(
            podId: allowedManifest.id,
            actionId: "add_water",
            parameters: ["ml": "300"],
            store: store
        )
        #expect(execResult.succeeded)
        #expect(execResult.message.contains("800 ml"))

        let updatedContext = try #require(bridge.contextContribution(for: allowedManifest.id, store: store))
        #expect(updatedContext.summary == "800 ml logged today")

        // Verify purah.askAI succeeds when manifest.usesAI == true
        _ = jsPlugin.sandbox.callString("triggerAskAI", extraArgs: ["Should I drink water?"])
        for _ in 0..<200 {
            if receivedRequest.get() != nil,
               jsPlugin.sandbox.storage.string(forKey: "lastAnswer")?.contains("Drink 250 ml now.") == true {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(receivedRequest.get()?.prompt == "Should I drink water?")
        #expect(receivedRequest.get()?.system == "Be concise")
        #expect(receivedRequest.get()?.privacyMode == .localOnly)
        #expect(jsPlugin.sandbox.storage.string(forKey: "lastAnswer")?.contains("Drink 250 ml now.") == true)

        // 2. JS plugin WITHOUT usesAI: false must be blocked by host capability gate
        let deniedManifest = PurahPluginManifest(
            id: "com.test.js.denied",
            displayName: "NoAI",
            systemIcon: "lock.fill",
            description: "No AI capability declared",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#888888",
            usesAI: false
        )
        let deniedSandbox = JSPluginSandbox(
            pluginId: deniedManifest.id,
            source: jsScript,
            userDefaults: defaults
        )
        let deniedPlugin = JSBackedPodPlugin(
            manifest: deniedManifest,
            packageURL: tempDir,
            sandbox: deniedSandbox
        )
        defer { deniedPlugin.invalidate() }

        let calledWhenDenied = LockedBox(false)
        deniedPlugin.aiAskHandler = { _ in
            calledWhenDenied.set(true)
            return "should never run"
        }

        _ = deniedPlugin.sandbox.callString("triggerAskAI", extraArgs: ["Sneaky request"])
        for _ in 0..<200 {
            if deniedPlugin.sandbox.storage.string(forKey: "lastError") != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(calledWhenDenied.get() == false)
        #expect(deniedPlugin.sandbox.storage.string(forKey: "lastError")?.contains("did not declare AI use") == true)
    }

    private final class CABITestBox {
        nonisolated(unsafe) static var contextJSON: UnsafeMutablePointer<CChar>?
        nonisolated(unsafe) static var actionsJSON: UnsafeMutablePointer<CChar>?
        nonisolated(unsafe) static var execResultJSON: UnsafeMutablePointer<CChar>?
        nonisolated(unsafe) static var lastExecutedActionId: String?
        nonisolated(unsafe) static var lastExecutedParamsJSON: String?

        static func reset() {
            if let p = contextJSON { free(p); contextJSON = nil }
            if let p = actionsJSON { free(p); actionsJSON = nil }
            if let p = execResultJSON { free(p); execResultJSON = nil }
            lastExecutedActionId = nil
            lastExecutedParamsJSON = nil
        }
    }

    private static let testCABIGetContext: @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>? = { _ in
        CABITestBox.contextJSON.map { UnsafePointer($0) }
    }

    private static let testCABIGetActions: @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>? = { _ in
        CABITestBox.actionsJSON.map { UnsafePointer($0) }
    }

    private static let testCABIExecuteAction: @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>) -> UnsafePointer<CChar>? = { _, actionPtr, paramsPtr in
        CABITestBox.lastExecutedActionId = String(cString: actionPtr)
        CABITestBox.lastExecutedParamsJSON = String(cString: paramsPtr)
        return CABITestBox.execResultJSON.map { UnsafePointer($0) }
    }

    @Test("External C-ABI Swift plugin publishes AI context and executes actions through PurahPluginAIBridge and AI prompt injection")
    func testExternalCABIPluginAIBridgeAndPromptInjection() async throws {
        CABITestBox.reset()
        defer { CABITestBox.reset() }

        let suite = TestDefaults.uniqueName("phase6_cabi_bridge")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeIsolatedTempDir("purah-p6-cabi")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let bridge = PurahPluginAIBridge()

        let manifest = PurahPluginManifest(
            id: "com.test.cabi.pomodoro",
            displayName: "Pomodoro",
            systemIcon: "timer",
            description: "External C-ABI Pomodoro plugin",
            defaultEdge: .right,
            preferredZone: .glance,
            defaultColorHex: "#FF5500"
        )

        CABITestBox.contextJSON = strdup(#"{"displayTitle":"Pomodoro","summary":"12 min remaining in Focus","items":["Session #3 active"]}"#)
        CABITestBox.actionsJSON = strdup(#"[{"actionId":"pause_timer","title":"Pause Timer","description":"Pause the active Pomodoro session","parametersHint":"reason (optional)","requiresApproval":true}]"#)
        CABITestBox.execResultJSON = strdup(#"{"succeeded":true,"message":"Pomodoro paused."}"#)

        let abiPlugin = DynamicABIPodPlugin(
            manifest: manifest,
            getAIContextFn: Self.testCABIGetContext,
            getAIActionsFn: Self.testCABIGetActions,
            executeAIActionFn: Self.testCABIExecuteAction
        )
        bridge.register(abiPlugin)

        // 1. Direct bridge verification
        let contribution = try #require(bridge.contextContribution(for: manifest.id, store: store))
        #expect(contribution.podId == manifest.id)
        #expect(contribution.summary == "12 min remaining in Focus")

        let result = bridge.executeAction(
            podId: manifest.id,
            actionId: "pause_timer",
            parameters: ["reason": "meeting"],
            store: store
        )
        #expect(result.succeeded)
        #expect(result.message == "Pomodoro paused.")
        #expect(CABITestBox.lastExecutedActionId == "pause_timer")
        #expect(CABITestBox.lastExecutedParamsJSON?.contains("meeting") == true)

        // 2. End-to-end AIAssistantPluginState prompt injection (context + declared actions)
        let capturedRequest = LockedBox<AIExecutionRequest?>(nil)
        let aiState = makeIsolatedAIState(
            defaults: defaults,
            tempDir: tempDir,
            bridge: bridge,
            transport: { request, _, _, onChunk in
                capturedRequest.set(request)
                onChunk?("Paused.")
                return "Paused."
            }
        )
        aiState.boundStore = store
        var prefs = aiState.contextPreferences
        prefs.setPluginEnabled(true, for: manifest.id)
        aiState.contextPreferences = prefs

        let snapshotBlock = aiState.workspaceContextSnapshot(store: store).promptBlock()
        #expect(snapshotBlock.contains("12 min remaining in Focus"))
        #expect(snapshotBlock.contains("Session #3 active"))

        aiState.sendPrompt("Pause my timer", role: AIRolePreset.from(action: .ask))
        for _ in 0..<200 where capturedRequest.get() == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        let req = try #require(capturedRequest.get())
        #expect(req.messages.last?.content.contains("12 min remaining in Focus") == true)
        #expect(req.systemPromptOverride?.contains("com.test.cabi.pomodoro") == true)
        #expect(req.systemPromptOverride?.contains("pause_timer") == true)
    }
}
