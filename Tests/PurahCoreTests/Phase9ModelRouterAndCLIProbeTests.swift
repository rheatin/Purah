// Tests/PurahCoreTests/Phase9ModelRouterAndCLIProbeTests.swift
import Testing
import Foundation
import Darwin
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 9.1 · Universal CLI Probe, Loopback HTTP Profiles & AIModelRouter", .serialized)
struct Phase9ModelRouterAndCLIProbeTests {

    // MARK: - 1. Pure Two-Stage Contract Discovery Across CLI Families

    @Test("Pure discoverContract parses Claude, Codex, Pi, and OpenCode/Optimus --help outputs")
    func testPureDiscoverContractAcrossFamilies() {
        // 1. Claude-style top-level --help (wrapped --output-format line)
        let claudeHelp = """
        Usage: claude [options] [prompt]

        Options:
          -p, --print                      Print response and exit (non-interactive)
          --output-format <format>         Output format (only works with --print): "text",
                                           "json", or "stream-json"
          --verbose                        Override verbose mode setting from config
          -r, --resume [sessionId]         Resume a conversation by session ID
          --model <model>                  Model for the current session
          --mcp-config <configs...>        Load MCP servers from JSON files or strings
        """
        let claudeContract = CLITemplateProbe.discoverContract(
            binaryName: "claude",
            topLevelHelp: claudeHelp
        )
        #expect(claudeContract.subcommand == nil)
        #expect(claudeContract.streamProtocol == .claudeStreamJSON)
        #expect(claudeContract.sessionIDSource == .claudeStreamJSON)
        #expect(claudeContract.freshTemplate == "--output-format stream-json --verbose -p {prompt}")
        #expect(claudeContract.resumedTemplate == "--resume {session} --output-format stream-json --verbose -p {prompt}")
        #expect(claudeContract.modelFlag == "--model")
        #expect(claudeContract.mcpConfigFlag == "--mcp-config")
        #expect(claudeContract.summaryBadges == ["json-stream", "session", "model", "mcp"])

        // 2. Codex-style two-stage --help (`codex --help` + `codex exec --help`)
        let codexTopHelp = """
        Usage: codex [OPTIONS] [PROMPT]

        Commands:
          exec        Run Codex non-interactively
          login       Manage login
        """
        let codexExecHelp = """
        Run Codex non-interactively

        Usage: codex exec [OPTIONS] [PROMPT]

        Commands:
          resume      Resume a previous interactive or exec session

        Options:
          -i, --image <FILE>...            Attach image(s) to initial prompt
          -m, --model <MODEL>              Model the agent should use
              --json                       Print events to stdout as JSONL
              --skip-git-repo-check        Allow running Codex outside a Git repository
        """
        let codexContract = CLITemplateProbe.discoverContract(
            binaryName: "codex",
            topLevelHelp: codexTopHelp,
            subcommand: "exec",
            subcommandHelp: codexExecHelp
        )
        #expect(codexContract.subcommand == "exec")
        #expect(codexContract.streamProtocol == .codexJSONLines)
        #expect(codexContract.sessionIDSource == .codexJSONLines)
        #expect(codexContract.freshTemplate == "exec --json --skip-git-repo-check {prompt}")
        #expect(codexContract.resumedTemplate == "exec resume {session} --json --skip-git-repo-check {prompt}")
        #expect(codexContract.modelFlag == "--model")
        #expect(codexContract.fileAttachmentFlag == "--image")
        #expect(codexContract.summaryBadges == ["json-stream", "session", "file", "model"])

        // 3. Pi-style top-level --help (plain text + caller-supplied session-id)
        let piHelp = """
        Usage: pi [options] [prompt]

        Options:
          -p, --print                      Run non-interactively and print output
          --session-id <uuid>              Explicit session identifier to use or continue
          --model <name>                   Override model identifier
        """
        let piContract = CLITemplateProbe.discoverContract(
            binaryName: "pi",
            topLevelHelp: piHelp
        )
        #expect(piContract.subcommand == nil)
        #expect(piContract.streamProtocol == .plainText)
        #expect(piContract.sessionIDSource == .callerSupplied)
        #expect(piContract.freshTemplate == "-p {prompt}")
        #expect(piContract.resumedTemplate == "--session-id {session} -p {prompt}")
        #expect(piContract.modelFlag == "--model")
        #expect(piContract.summaryBadges == ["session", "model"])

        // 4. OpenCode-style without --thinking (`run --format json {prompt}`)
        let opencodeTopHelp = """
        Commands:
          opencode run [message..]     run opencode with a message
          opencode acp                 start ACP server
        """
        let opencodeRunHelp = """
        Positionals:
          message  message to send                                              [array]

        Options:
          -s, --session      session id to continue                            [string]
          -m, --model        model to use in the format of provider/model      [string]
              --format       format: default (formatted) or json (raw JSON)    [string]
          -f, --file         file(s) to attach to message                       [array]
        """
        let opencodeContract = CLITemplateProbe.discoverContract(
            binaryName: "opencode",
            topLevelHelp: opencodeTopHelp,
            subcommand: "run",
            subcommandHelp: opencodeRunHelp
        )
        #expect(opencodeContract.subcommand == "run")
        #expect(opencodeContract.supportsThinkingFlag == false)
        #expect(opencodeContract.supportsACPSubcommand == true)
        #expect(opencodeContract.streamProtocol == .opencodeNDJSON)
        #expect(opencodeContract.sessionIDSource == .opencodeJSONSession)
        #expect(opencodeContract.freshTemplate == "run --format json {prompt}")
        #expect(opencodeContract.resumedTemplate == "run --session {session} --format json {prompt}")
        #expect(opencodeContract.modelFlag == "--model")
        #expect(opencodeContract.fileAttachmentFlag == "--file")
        #expect(opencodeContract.summaryBadges == ["json-stream", "session", "file", "model", "acp"])
    }

    // MARK: - 2. Real Two-Stage Executable Probe & End-to-End CLI Execution

    @Test("Two-stage probeCapabilities discovers corp-optimus-fork contract and drives NDJSON + resume + file + model + MCP")
    @MainActor
    func testTwoStageProbeAndExecutionOnUnknownCorporateFork() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_phase9_cli_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let logFile = dir.appendingPathComponent("invocations.log")
        let screenshotFile = dir.appendingPathComponent("window-l2.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: screenshotFile)

        let binaryURL = dir.appendingPathComponent("corp-optimus-fork")
        let script = """
        #!/bin/zsh
        if [[ "$1" == "--help" || "$1" == "-h" ]]; then
          cat <<'EOF'
        corp-optimus-fork 2.4.0

        Commands:
          corp-optimus-fork run [message..]     Run agent non-interactively
          corp-optimus-fork acp                 Start Agent Client Protocol server

        Options:
          -h, --help     Show help
        EOF
          exit 0
        fi

        if [[ "$1" == "run" && ( "$2" == "--help" || "$2" == "-h" ) ]]; then
          cat <<'EOF'
        corp-optimus-fork run [message..]

        Options:
              --format <fmt>         Output format: default or json
              --thinking             Emit reasoning blocks in output
          -s, --session <id>         Continue an existing session
          -f, --file <path>          Attach file or screenshot to turn
          -m, --model <model>        Override provider/model
              --mcp-config <path>    Load MCP server definitions from JSON
        EOF
          exit 0
        fi

        print -r -- "===CLI_INVOCATION===" >> "\(logFile.path)"
        print -r -- "$*" >> "\(logFile.path)"

        if [[ "$*" == *"--session ses_corp_77"* ]]; then
          print -r -- '{"type":"step_start","sessionID":"ses_corp_77"}'
          print -r -- '{"type":"text","sessionID":"ses_corp_77","part":{"text":"Resumed corporate answer."}}'
        else
          print -r -- '{"type":"step_start","sessionID":"ses_corp_77"}'
          print -r -- '{"type":"reasoning","sessionID":"ses_corp_77","part":{"text":"Checking attached screenshot"}}'
          print -r -- '{"type":"text","sessionID":"ses_corp_77","part":{"text":"Fresh corporate answer."}}'
        fi
        """
        try script.write(to: binaryURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)

        // Ensure zero hardcoded entry in knownFamilies matches `corp-optimus-fork`.
        #expect(CLITemplateProbe.knownFamily(for: binaryURL.path) == nil)

        let probed = await CLICapabilityProbe.probeCapabilities(executablePath: binaryURL.path)
        let contract = probed.contract
        #expect(probed.inference.didTimeOut == false)
        #expect(contract.subcommand == "run")
        #expect(contract.freshTemplate == "run --thinking --format json {prompt}")
        #expect(contract.resumedTemplate == "run --session {session} --thinking --format json {prompt}")
        #expect(contract.streamProtocol == .opencodeNDJSON)
        #expect(contract.sessionIDSource == .opencodeJSONSession)
        #expect(contract.modelFlag == "--model")
        #expect(contract.fileAttachmentFlag == "--file")
        #expect(contract.mcpConfigFlag == "--mcp-config")
        #expect(contract.supportsThinkingFlag == true)
        #expect(contract.supportsACPSubcommand == true)
        #expect(contract.summaryBadges == ["json-stream", "session", "file", "model", "mcp", "acp"])

        // Verify tolerant backward-compatible decoding of legacy CLIHarness JSON without discoveredContract
        let legacyHarnessJSON = #"{"path":"/tmp/old","arguments":"-p {prompt}","argumentsAreInferred":true}"#
        let decodedLegacy = try JSONDecoder().decode(CLIHarness.self, from: Data(legacyHarnessJSON.utf8))
        #expect(decodedLegacy.discoveredContract == nil)
        #expect(decodedLegacy.argumentsAreInferred == true)

        // Wire into isolated AIAssistantPluginState and run Turn 1 (with L2 screenshot, model, and MCP) + Turn 2 (resumed)
        let suiteName = TestDefaults.uniqueName("phase9_corp_cli")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let storage = ScopedPluginStorage(pluginId: "ai_phase9_cli", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_phase9_cli", customBaseDirectory: dir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_phase9_cli", customStorage: fileStorage)

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: InMemorySecretStore(),
            aiService: AIAssistantService()
        )
        state.selectedProvider = .localCLI
        state.selectedCLI = .custom
        state.customCLIPath = binaryURL.path
        state.setCustomCLIArguments(contract.freshTemplate, inferred: true, contract: contract)
        state.cliModel = "corp/claude-sonnet-4"
        state.mcpServers = [
            AIMCPServerConfig(name: "corp-search", command: "/usr/bin/env", arguments: "node mcp.js", isEnabled: true)
        ]

        // Attach L2 active window screenshot context
        state.isScreenContextAttached = true
        state.liveScreenContext = AmbientScreenContext(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "PurahWorkspace.swift",
            ocrText: "func build()",
            capturedImagePath: screenshotFile.path,
            level: .visualL2
        )

        #expect(state.currentProviderCapabilities.supportsNativeMCP == true)

        // Turn 1: fresh invocation
        state.sendPrompt("Inspect this build error", role: AIRolePreset.from(action: .ask), bypassFileCheck: true)
        for _ in 0..<100 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(state.isStreaming == false)

        let turn1Assistant = try #require(state.activeSession?.messages.last(where: { $0.role == .assistant }))
        #expect(turn1Assistant.content == "Fresh corporate answer.")
        #expect(turn1Assistant.reasoningContent == "Checking attached screenshot")
        #expect(state.activeSession?.cliSessionId == "ses_corp_77")

        // Turn 2: follow-up in same session -> must resume via `--session ses_corp_77`
        state.sendPrompt("Now propose the fix", role: AIRolePreset.from(action: .ask), includeHistory: true, bypassFileCheck: true)
        for _ in 0..<100 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(state.isStreaming == false)

        let turn2Assistant = try #require(state.activeSession?.messages.last(where: { $0.role == .assistant }))
        #expect(turn2Assistant.content == "Resumed corporate answer.")

        let loggedInvocations = try String(contentsOf: logFile, encoding: .utf8)
            .components(separatedBy: "===CLI_INVOCATION===\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        #expect(loggedInvocations.count == 2)
        #expect(loggedInvocations[0].contains("--file \(screenshotFile.path)"))
        #expect(loggedInvocations[0].contains("--model corp/claude-sonnet-4"))
        #expect(loggedInvocations[0].contains("--mcp-config"))
        #expect(loggedInvocations[0].contains("--thinking --format json"))
        #expect(loggedInvocations[1].contains("--model corp/claude-sonnet-4"))
        #expect(loggedInvocations[1].contains("--session ses_corp_77"))
    }

    // MARK: - 3. Keyless Loopback OpenAI-Compatible HTTP Profile

    @Test("Loopback OpenAI-compatible HTTP profile succeeds over real local socket with empty API key")
    @MainActor
    func testLoopbackOpenAIHTTPProfileStreamsKeyless() async throws {
        let preset = AIHTTPProviderProfile.localOllamaPreset()
        #expect(preset.protocolKind == .openAICompatible)
        #expect(preset.baseURL == "http://127.0.0.1:11434/v1")
        #expect(preset.model == "llama3.2")

        #expect(AIAssistantService.requiresAPIKey(provider: .httpOpenAI, endpoint: "http://127.0.0.1:11434/v1") == false)
        #expect(AIAssistantService.requiresAPIKey(provider: .httpOpenAI, endpoint: "http://localhost:8080/v1") == false)
        #expect(AIAssistantService.requiresAPIKey(provider: .httpOpenAI, endpoint: "https://api.openai.com/v1") == true)

        // Spin up a real ephemeral loopback HTTP server on 127.0.0.1:<port>
        let server = try EphemeralLoopbackSSEServer(
            sseChunks: [
                #"data: {"model":"llama3.2-local","choices":[{"delta":{"content":"Keyless "}}]}"#,
                #"data: {"model":"llama3.2-local","choices":[{"delta":{"content":"loopback OK"}}]}"#,
                "data: [DONE]"
            ]
        )
        defer { server.stop() }

        let service = AIAssistantService() // Production URLSession path (httpDataTransport == nil)
        let endpoint = "http://127.0.0.1:\(server.port)/v1"

        let servedBox = LockedValue<String?>(nil)
        let output = try await service.streamChat(
            messages: [AIChatMessage(role: .user, content: "ping local")],
            provider: .httpOpenAI,
            apiKey: "",
            endpoint: endpoint,
            model: "llama3.2",
            onServedModel: { servedBox.set($0) }
        )

        #expect(output == "Keyless loopback OK")
        #expect(servedBox.get() == "llama3.2-local")
        let requestHead = server.capturedRequestHeader()
        #expect(!requestHead.lowercased().contains("authorization:"), "Empty API key must not emit an Authorization header")
    }

    // MARK: - 4. Three-Slot AIModelRouter Resolution & End-to-End State Routing

    @Test("AIModelRouter resolves mainAssistant, fastWorkflow, and backgroundMemory including pure-CLI corporate fallback")
    @MainActor
    func testAIModelRouterSlotResolutionAndStateWiring() async throws {
        let suiteName = TestDefaults.uniqueName("phase9_router")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let storage = ScopedPluginStorage(pluginId: "ai_router", defaults: defaults)
        let secrets = InMemorySecretStore()

        let openAIProfile = AIHTTPProviderProfile.defaultOpenAI(
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4.1"
        )
        let anthropicProfile = AIHTTPProviderProfile.defaultAnthropic(
            baseURL: "https://api.anthropic.com/v1",
            model: "claude-sonnet-4-20250514"
        )
        let cliMain = AISettingsSnapshot(
            provider: .localCLI,
            cli: .claude,
            customCLIPath: "/bin/sh"
        )

        // Case A: Pure-CLI corporate Mac (no Apple Intelligence, no HTTP keys, no loopback profile)
        let pureCLIMemory = AIModelRouter.resolveSnapshot(
            for: .backgroundMemory,
            main: cliMain,
            routes: [:],
            profiles: [openAIProfile, anthropicProfile],
            storage: storage,
            secretStore: secrets,
            isAppleIntelligenceAvailable: false
        )
        #expect(pureCLIMemory == nil, "Pure-CLI environment without Apple Intelligence or HTTP credentials must return nil")

        // Case B: CLI main + Apple Intelligence available -> routes backgroundMemory to .appleIntelligence
        let appleFallbackMemory = AIModelRouter.resolveSnapshot(
            for: .backgroundMemory,
            main: cliMain,
            routes: [:],
            profiles: [openAIProfile, anthropicProfile],
            storage: storage,
            secretStore: secrets,
            isAppleIntelligenceAvailable: true
        )
        #expect(appleFallbackMemory?.provider == .appleIntelligence)

        // Case C: CLI main + Apple Intelligence unavailable + keyless loopback Ollama profile -> uses loopback HTTP profile
        let ollamaProfile = AIHTTPProviderProfile.localOllamaPreset(id: "local-ollama", model: "qwen2.5:7b")
        let loopbackFallbackMemory = AIModelRouter.resolveSnapshot(
            for: .backgroundMemory,
            main: cliMain,
            routes: [:],
            profiles: [openAIProfile, anthropicProfile, ollamaProfile],
            storage: storage,
            secretStore: secrets,
            isAppleIntelligenceAvailable: false
        )
        #expect(loopbackFallbackMemory?.provider == .httpOpenAI)
        #expect(loopbackFallbackMemory?.endpoint == "http://127.0.0.1:11434/v1")
        #expect(loopbackFallbackMemory?.model == "qwen2.5:7b")
        #expect(loopbackFallbackMemory?.maxTokens == 512)

        // Case D: Explicit fastWorkflow override with modelOverride + fallback when profile lacks key
        let unkeyedFast = AIModelRouter.resolveSnapshot(
            for: .fastWorkflow,
            main: cliMain,
            routes: [.fastWorkflow: .httpProfile(profileId: openAIProfile.id, modelOverride: "gpt-4.1-nano")],
            profiles: [openAIProfile],
            storage: storage,
            secretStore: secrets,
            isAppleIntelligenceAvailable: false
        )
        #expect(unkeyedFast == cliMain, "Unkeyed remote profile on fastWorkflow must safely fall back to main")

        secrets.setSecret("sk-corp-fast", forKey: openAIProfile.secretKey)
        let keyedFast = AIModelRouter.resolveSnapshot(
            for: .fastWorkflow,
            main: cliMain,
            routes: [.fastWorkflow: .httpProfile(profileId: openAIProfile.id, modelOverride: "gpt-4.1-nano")],
            profiles: [openAIProfile],
            storage: storage,
            secretStore: secrets,
            isAppleIntelligenceAvailable: false
        )
        #expect(keyedFast?.provider == .httpOpenAI)
        #expect(keyedFast?.model == "gpt-4.1-nano")
        #expect(keyedFast?.apiKey == "sk-corp-fast")

        // Case E: Explicit .disabled on backgroundMemory forces nil (deterministic-only)
        let disabledMemory = AIModelRouter.resolveSnapshot(
            for: .backgroundMemory,
            main: keyedFast!,
            routes: [.backgroundMemory: .disabled],
            profiles: [openAIProfile],
            storage: storage,
            secretStore: secrets,
            isAppleIntelligenceAvailable: true
        )
        #expect(disabledMemory == nil)

        // Case F: End-to-end AIAssistantPluginState routing across .transform vs .assistant/.interpreter + deterministic memory
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_phase9_state_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let recordedModels = LockedValue<[(provider: AIProviderKind, model: String?)]>([])
        let llmMemoryCalls = LockedValue<Int>(0)

        let fakeService = AIAssistantService(transport: { req, _, onServed, onChunk in
            recordedModels.mutate { $0.append((req.settings.provider, req.settings.model)) }
            onServed?(req.settings.model ?? req.settings.provider.rawValue)
            onChunk?("ok")
            return "ok"
        })
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_phase9_state", customBaseDirectory: tempDir)
        let memStore = PersonalMemoryStore(fileStorage: fileStorage)
        let consolidator = MemoryConsolidator(store: memStore, llmExtractor: { _, _ in
            llmMemoryCalls.mutate { $0 += 1 }
            return #"{"actions":[{"type":"noop"}]}"#
        })
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_phase9_state", customStorage: fileStorage)

        let stateSecrets = InMemorySecretStore()
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: stateSecrets,
            aiService: fakeService,
            memoryStore: memStore,
            memoryConsolidator: consolidator
        )
        state.selectedProvider = .localCLI
        state.selectedCLI = .claude
        let addedFastProfile = state.addHTTPProfile(.localOllamaPreset(id: "fast-local", model: "qwen2.5-1.5b"))
        // Keep main on Local CLI, route fastWorkflow to fast-local, and keep backgroundMemory disabled/pure-CLI
        state.selectedProvider = .localCLI
        state.setRouteSelection(
            .httpProfile(profileId: addedFastProfile.id, modelOverride: "qwen2.5-0.5b-fast"),
            for: .fastWorkflow
        )
        state.setRouteSelection(.disabled, for: .backgroundMemory)

        // 1) Transform role (translate) via streamEphemeralTurn -> uses .fastWorkflow
        _ = try await state.streamEphemeralTurn(
            messages: [AIChatMessage(role: .user, content: "Hello", roleId: "translate")],
            role: AIRolePreset.from(action: .translate),
            systemPromptOverride: nil,
            onChunk: { _ in }
        )
        #expect(recordedModels.get().last?.provider == .httpOpenAI)
        #expect(recordedModels.get().last?.model == "qwen2.5-0.5b-fast")

        // 2) Assistant role (ask) via sendPrompt -> uses .mainAssistant (.localCLI), and explicit "Remember that..." still works deterministically with zero LLM memory calls!
        state.sendPrompt("Remember that our internal CLI is named optimus", role: AIRolePreset.from(action: .ask))
        for _ in 0..<50 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
        await state.waitForPendingMemoryConsolidation()

        #expect(recordedModels.get().last?.provider == .localCLI)
        #expect(llmMemoryCalls.get() == 0, "Disabled / CLI-only backgroundMemory must not invoke LLM extractor")
        #expect(state.personalMemories.contains(where: { $0.content.contains("internal CLI is named optimus") }))
    }

    // MARK: - 5. Zero-Emoji Guardrail on Phase 9.1 Strings & Badges

    @Test("All Phase 9.1 localization strings and capability badges contain zero Unicode emojis")
    @MainActor
    func testZeroUnicodeEmojisInPhase9Strings() {
        let phase9Keys = [
            "ai.settings.mode.httpAPI",
            "ai.settings.mode.localCLI",
            "ai.settings.mode.appleIntelligence",
            "ai.settings.protocol",
            "ai.settings.preset.localOllama",
            "ai.settings.apiKeyOptionalLoopback",
            "ai.settings.legacyOllamaBanner",
            "ai.cli.probeHelp",
            "ai.cli.probingHelp",
            "ai.cli.probeHelpTooltip",
            "ai.cli.discoveredTitle",
            "ai.cli.cap.jsonStream",
            "ai.cli.cap.sessionResume",
            "ai.cli.cap.fileAttach",
            "ai.cli.cap.modelFlag",
            "ai.cli.cap.mcp",
            "ai.cli.cap.acp",
            "ai.settings.routing.title",
            "ai.settings.routing.subtitle",
            "ai.settings.routing.slot.main",
            "ai.settings.routing.slot.mainDesc",
            "ai.settings.routing.slot.fast",
            "ai.settings.routing.slot.fastDesc",
            "ai.settings.routing.slot.memory",
            "ai.settings.routing.slot.memoryDesc",
            "ai.settings.routing.followMain",
            "ai.settings.routing.autoMemory",
            "ai.settings.routing.deterministicOnly",
            "ai.settings.routing.modelOverridePlaceholder",
            "ai.settings.routing.selectHelp"
        ]

        let loc = TestDefaults.makeLocalizationManager("phase9_emoji_guard")
        for language in [AppLanguage.english, .chinese, .traditionalChinese] {
            loc.currentLanguage = language
            for key in phase9Keys {
                let value = loc.localized(key)
                #expect(value != key, "Missing translation for \(key) in \(language.rawValue)")
                #expect(!Self.containsEmoji(value), "Emoji forbidden in \(key) (\(language.rawValue)): \(value)")
            }
        }
    }

    private static func containsEmoji(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if scalar.properties.isEmojiPresentation { return true }
            if (0x1F000...0x1FAFF).contains(scalar.value) { return true }
            if (0x2600...0x27BF).contains(scalar.value) { return true }
        }
        return false
    }
}

// MARK: - Test Helpers

private final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        self.value = initial
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func mutate(_ transform: (inout T) -> Void) {
        lock.lock()
        transform(&value)
        lock.unlock()
    }
}

/// Minimal POSIX loopback HTTP SSE responder on `127.0.0.1:0` so `AIAssistantService`
/// exercises its real `URLSession` code path offline with zero mocks.
private final class EphemeralLoopbackSSEServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let headerBox = LockedValue<String>("")
    private var acceptThread: Thread?

    init(sseChunks: [String]) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(fd, 4) == 0 else {
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        let body = sseChunks.joined(separator: "\n\n") + "\n\n"
        let headerStore = self.headerBox
        let thread = Thread {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(fd, $0, &clientLen)
                }
            }
            guard clientFD >= 0 else { return }
            var one: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

            var buf = [UInt8](repeating: 0, count: 8192)
            let n = read(clientFD, &buf, buf.count)
            if n > 0 {
                headerStore.set(String(decoding: buf[0..<n], as: UTF8.self))
            }

            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n\(body)"
            response.withCString { ptr in
                _ = Darwin.write(clientFD, ptr, strlen(ptr))
            }
            shutdown(clientFD, SHUT_RDWR)
            close(clientFD)
        }
        thread.start()
        self.acceptThread = thread
    }

    func capturedRequestHeader() -> String {
        headerBox.get()
    }

    func stop() {
        close(listenFD)
    }
}
