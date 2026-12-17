// Tests/PurahCoreTests/Phase8AmbientPerceptionTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

@Suite("Phase 8.1 Ambient Perception & Role/Provider Policy Tests")
@MainActor
struct Phase8AmbientPerceptionTests {

    private final class MemoryStorage: PurahPluginStorage, @unchecked Sendable {
        var strings: [String: String] = [:]
        var bools: [String: Bool] = [:]
        var ints: [String: Int] = [:]
        var doubles: [String: Double] = [:]
        var blobs: [String: Data] = [:]

        init(strings: [String: String] = [:]) {
            self.strings = strings
        }

        func string(forKey key: String) -> String? {
            if let s = strings[key] { return s }
            if let b = bools[key] { return b ? "true" : "false" }
            return nil
        }
        func set(_ value: String?, forKey key: String) { strings[key] = value }
        func double(forKey key: String) -> Double { doubles[key] ?? 0 }
        func set(_ value: Double, forKey key: String) { doubles[key] = value }
        func bool(forKey key: String) -> Bool { bools[key] ?? false }
        func set(_ value: Bool, forKey key: String) { bools[key] = value }
        func int(forKey key: String) -> Int { ints[key] ?? 0 }
        func set(_ value: Int, forKey key: String) { ints[key] = value }
        func codable<T: Codable>(forKey key: String, as type: T.Type) -> T? {
            guard let data = blobs[key] else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
        func setCodable<T: Codable>(_ value: T?, forKey key: String) {
            blobs[key] = value.flatMap { try? JSONEncoder().encode($0) }
        }
        func removeObject(forKey key: String) {
            strings.removeValue(forKey: key)
            bools.removeValue(forKey: key)
            ints.removeValue(forKey: key)
            doubles.removeValue(forKey: key)
            blobs.removeValue(forKey: key)
        }
    }

    private struct FakeSecrets: SecretStore {
        var values: [String: String] = [:]
        func secret(forKey key: String) -> String? { values[key] }
        func setSecret(_ value: String?, forKey key: String) {}
    }

    private final class CapturedRequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: AIExecutionRequest?
        private var recordedCount: Int = 0
        func set(_ req: AIExecutionRequest) {
            lock.lock()
            stored = req
            recordedCount += 1
            lock.unlock()
        }
        var current: AIExecutionRequest? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return recordedCount
        }
    }

    private func waitForRequestCount(
        _ expectedCount: Int,
        in box: CapturedRequestBox,
        state: AIAssistantPluginState
    ) async throws {
        for _ in 0..<67 {
            if box.count >= expectedCount && !state.isStreaming {
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    // MARK: - 1. AIRoleCapabilityPolicy Tests

    @Test("AIRoleCapabilityPolicy resolves all 6 built-in roles and custom roles cleanly")
    func testRoleCapabilityPolicyMatrix() {
        // Transform built-in roles: all capabilities off
        for action in [AIQuickActionType.translate, .polish, .fixGrammar] {
            let role = AIRolePreset.from(action: action)
            let policy = AIRoleCapabilityPolicy.resolve(for: role)
            #expect(policy.tier == .transform)
            #expect(!policy.attachesWorkspaceContext)
            #expect(!policy.attachesLightScreenContext)
            #expect(!policy.allowsVisualCapture)
            #expect(!policy.allowsToolsAndActionDrafts)
            #expect(!policy.readsLongTermMemory)
            #expect(!policy.writesLongTermMemory)
        }

        // Interpreter built-in roles: workspace + screen + visual + read-only memory
        for action in [AIQuickActionType.explainCode, .summarize] {
            let role = AIRolePreset.from(action: action)
            let policy = AIRoleCapabilityPolicy.resolve(for: role)
            #expect(policy.tier == .interpreter)
            #expect(policy.attachesWorkspaceContext)
            #expect(policy.attachesLightScreenContext)
            #expect(policy.allowsVisualCapture)
            #expect(!policy.allowsToolsAndActionDrafts)
            #expect(policy.readsLongTermMemory)
            #expect(!policy.writesLongTermMemory)
        }

        // Ask built-in role + nil + custom non-transform role: full assistant tier
        let askPolicy = AIRoleCapabilityPolicy.resolve(for: AIRolePreset.from(action: .ask))
        let nilPolicy = AIRoleCapabilityPolicy.resolve(for: nil)
        let customAssistant = AIRoleCapabilityPolicy.resolve(for: AIRolePreset(
            id: "role-architect",
            title: "Architect",
            systemIcon: "cpu",
            systemPrompt: "Design cleanly.",
            isTransform: false
        ))
        for policy in [askPolicy, nilPolicy, customAssistant] {
            #expect(policy.tier == .assistant)
            #expect(policy.attachesWorkspaceContext)
            #expect(policy.attachesLightScreenContext)
            #expect(policy.allowsVisualCapture)
            #expect(policy.allowsToolsAndActionDrafts)
            #expect(policy.readsLongTermMemory)
            #expect(policy.writesLongTermMemory)
        }

        // Custom transform role stays strictly transform
        let customTransform = AIRoleCapabilityPolicy.resolve(for: AIRolePreset(
            id: "role-emoji-stripper",
            title: "Plain Text",
            systemIcon: "textformat",
            systemPrompt: "Strip formatting.",
            isTransform: true
        ))
        #expect(customTransform == .transform)
    }

    // MARK: - 2. AIProviderCapabilities Tests

    @Test("AIProviderCapabilities resolves all 5 providers, all 4 CLIs, and loopback vs remote URLs")
    func testProviderCapabilitiesMatrix() {
        // OpenAI vision vs non-vision & remote vs loopback
        let openAIVisionRemote = AIProviderCapabilities.resolve(
            provider: .httpOpenAI,
            cliExecutable: .claude,
            model: "gpt-4o",
            baseURL: "https://api.openai.com/v1"
        )
        #expect(openAIVisionRemote.supportsVision)
        #expect(openAIVisionRemote.supportsNativeMCP)
        #expect(openAIVisionRemote.supportsInAppToolLoop)
        #expect(openAIVisionRemote.supportsBackgroundMemoryExtraction)
        #expect(!openAIVisionRemote.isLocalPrivacySafe)
        #expect(openAIVisionRemote.visualTransport == .inlineImage)

        let openAITextLocal = AIProviderCapabilities.resolve(
            provider: .httpOpenAI,
            cliExecutable: .claude,
            model: "auto/hy4flash-free",
            baseURL: "http://127.0.0.1:8000/v1"
        )
        #expect(openAITextLocal.supportsVision)
        #expect(openAITextLocal.supportsNativeMCP)
        #expect(openAITextLocal.supportsInAppToolLoop)
        #expect(openAITextLocal.supportsBackgroundMemoryExtraction)
        #expect(openAITextLocal.isLocalPrivacySafe)
        #expect(openAITextLocal.visualTransport == .inlineImage)

        // Anthropic remote vs loopback
        let anthropicRemote = AIProviderCapabilities.resolve(
            provider: .httpAnthropic,
            cliExecutable: .claude,
            model: "claude-sonnet-4-20250514",
            baseURL: "https://api.anthropic.com/v1"
        )
        #expect(anthropicRemote.supportsVision)
        #expect(anthropicRemote.supportsNativeMCP)
        #expect(anthropicRemote.supportsInAppToolLoop)
        #expect(anthropicRemote.supportsBackgroundMemoryExtraction)
        #expect(!anthropicRemote.isLocalPrivacySafe)
        #expect(anthropicRemote.visualTransport == .inlineImage)

        let anthropicLoopback = AIProviderCapabilities.resolve(
            provider: .httpAnthropic,
            cliExecutable: .claude,
            model: "claude-sonnet-4-20250514",
            baseURL: "http://localhost:8080/v1"
        )
        #expect(anthropicLoopback.isLocalPrivacySafe)

        // Ollama default (nil), loopback IPv4/IPv6, and remote LAN host
        let ollamaDefault = AIProviderCapabilities.resolve(
            provider: .httpOllama,
            cliExecutable: .claude,
            model: "llama3.2",
            baseURL: nil
        )
        #expect(ollamaDefault.supportsVision)
        #expect(ollamaDefault.supportsNativeMCP)
        #expect(ollamaDefault.supportsInAppToolLoop)
        #expect(ollamaDefault.supportsBackgroundMemoryExtraction)
        #expect(ollamaDefault.isLocalPrivacySafe)
        #expect(ollamaDefault.visualTransport == .inlineImage)

        let ollamaIPv6 = AIProviderCapabilities.resolve(
            provider: .httpOllama,
            cliExecutable: .claude,
            model: "llava",
            baseURL: "http://[::1]:11434"
        )
        #expect(ollamaIPv6.isLocalPrivacySafe)

        let ollamaRemote = AIProviderCapabilities.resolve(
            provider: .httpOllama,
            cliExecutable: .claude,
            model: "llama3.2",
            baseURL: "http://192.168.1.42:11434"
        )
        #expect(!ollamaRemote.isLocalPrivacySafe)
        #expect(ollamaRemote.visualTransport == .inlineImage)

        // All 4 CLI executables
        for cli in AICLIExecutable.allCases {
            let caps = AIProviderCapabilities.resolve(
                provider: .localCLI,
                cliExecutable: cli,
                model: "",
                baseURL: nil
            )
            #expect(!caps.supportsVision)
            #expect(caps.supportsNativeMCP == (cli == .claude))
            #expect(!caps.supportsInAppToolLoop)
            #expect(!caps.supportsBackgroundMemoryExtraction)
            #expect(!caps.isLocalPrivacySafe)
            #expect(caps.visualTransport == .filePathAndOCR)
        }

        // Apple Intelligence
        let apple = AIProviderCapabilities.resolve(
            provider: .appleIntelligence,
            cliExecutable: .claude,
            model: "",
            baseURL: nil
        )
        #expect(!apple.supportsVision)
        #expect(!apple.supportsNativeMCP)
        #expect(!apple.supportsInAppToolLoop)
        #expect(apple.supportsBackgroundMemoryExtraction)
        #expect(apple.isLocalPrivacySafe)
        #expect(apple.visualTransport == .ocrOnly)

        // Loopback edge cases
        #expect(AIProviderCapabilities.isLoopbackURL("http://127.0.0.1:11434"))
        #expect(AIProviderCapabilities.isLoopbackURL("http://localhost:11434"))
        #expect(AIProviderCapabilities.isLoopbackURL("http://[::1]:11434"))
        #expect(!AIProviderCapabilities.isLoopbackURL("http://localhost.evil.com:11434"))
        #expect(!AIProviderCapabilities.isLoopbackURL("https://api.openai.com/v1"))
        #expect(!AIProviderCapabilities.isLoopbackURL(nil))
        #expect(!AIProviderCapabilities.isLoopbackURL(""))
    }

    // MARK: - 3. AmbientScreenContext Formatting & Transport Tests

    @Test("AmbientScreenContext.compactDisplayLabel and promptBlock adapt across all transports with truncation & sanitization")
    func testAmbientScreenContextFormatting() {
        let context = AmbientScreenContext(
            appName: "  Safari \n ",
            bundleIdentifier: "com.apple.Safari",
            windowTitle: "GitHub\t—\nPull Request #42",
            browserURL: "https://github.com/org/repo/pull/42",
            selectedText: "  func   greet() {\n\n\n    print(\"hi\")\n  }  ",
            ocrText: "Line 1   extra spaces\n\n\n\nLine 2",
            capturedImagePath: "/tmp/purah-perception/window-abc.jpg",
            level: .visualL2
        )

        #expect(context.compactDisplayLabel == "Safari · GitHub — Pull Request #42")

        // Same title as app collapses to just app name
        let sameTitle = AmbientScreenContext(appName: "Xcode", windowTitle: "Xcode")
        #expect(sameTitle.compactDisplayLabel == "Xcode")

        // .inlineImage: notes inline screenshot, never leaks temp path
        let inlineBlock = context.promptBlock(for: .inlineImage)
        #expect(inlineBlock.contains("Active App: Safari"))
        #expect(inlineBlock.contains("Window Title: GitHub — Pull Request #42"))
        #expect(inlineBlock.contains("URL: https://github.com/org/repo/pull/42"))
        #expect(inlineBlock.contains("Selected Text:"))
        #expect(inlineBlock.contains("Attached inline"))
        #expect(!inlineBlock.contains("/tmp/purah-perception/window-abc.jpg"))

        // .filePathAndOCR: includes both file path and sanitized OCR text
        let cliBlock = context.promptBlock(for: .filePathAndOCR)
        #expect(cliBlock.contains("Window Screenshot File: /tmp/purah-perception/window-abc.jpg"))
        #expect(cliBlock.contains("Window Text (OCR):\nLine 1 extra spaces\n\nLine 2"))

        // .ocrOnly: includes OCR text, omits local image path
        let ocrBlock = context.promptBlock(for: .ocrOnly)
        #expect(ocrBlock.contains("Window Text (OCR):\nLine 1 extra spaces\n\nLine 2"))
        #expect(!ocrBlock.contains("/tmp/purah-perception/window-abc.jpg"))

        // Truncation strictly respects maxChars
        let hugeOCR = String(repeating: "Swift concurrency safety. ", count: 400)
        let hugeContext = AmbientScreenContext(
            appName: "Xcode",
            windowTitle: "main.swift",
            ocrText: hugeOCR,
            capturedImagePath: "/tmp/purah-perception/window-big.jpg",
            level: .visualL2
        )
        let bounded = hugeContext.promptBlock(for: .ocrOnly, maxChars: 300)
        #expect(bounded.count <= 300)
        #expect(bounded.hasSuffix("[End of ambient screen context]"))

        // .none level produces empty prompt block
        let noneContext = AmbientScreenContext(appName: "Xcode", level: .none)
        #expect(noneContext.promptBlock(for: .ocrOnly).isEmpty)

        // Downgrading strips visual capture cleanly back to L1
        let downgraded = context.strippingVisualCapture()
        #expect(downgraded.level == .lightL1)
        #expect(downgraded.ocrText == nil)
        #expect(downgraded.capturedImagePath == nil)
        #expect(downgraded.appName == context.appName)
        #expect(downgraded.windowTitle == context.windowTitle)
    }

    // MARK: - 4. PurahAIService Local Privacy Check Tests

    @Test("PurahAIService allows loopback Ollama under .localOnly and refuses remote HTTP and CLIs")
    func testPurahAIServiceLocalOnlyPrivacy() async throws {
        let stubAssistant = AIAssistantService(transport: { _, _, _, _ in
            "Local answer"
        })

        // Loopback Ollama is allowed
        let loopbackOllama = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.httpOllama.rawValue,
            "ollamaBaseURL": "http://127.0.0.1:11434",
            "ollamaModel": "llama3.2"
        ])
        let answer = try await PurahAIService.ask(
            "Summarize my notes",
            privacy: .localOnly,
            storage: loopbackOllama,
            secretStore: FakeSecrets(),
            assistant: stubAssistant
        )
        #expect(answer == "Local answer")

        // Localhost Ollama is also allowed
        let localhostOllama = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.httpOllama.rawValue,
            "ollamaBaseURL": "http://localhost:11434",
            "ollamaModel": "llama3.2"
        ])
        let localhostAnswer = try await PurahAIService.ask(
            "Summarize my notes",
            privacy: .localOnly,
            storage: localhostOllama,
            secretStore: FakeSecrets(),
            assistant: stubAssistant
        )
        #expect(localhostAnswer == "Local answer")

        // Remote LAN Ollama is refused
        let remoteOllama = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.httpOllama.rawValue,
            "ollamaBaseURL": "http://192.168.1.99:11434",
            "ollamaModel": "llama3.2"
        ])
        await #expect(throws: PurahAIService.Failure.localModelRequired(provider: .httpOllama)) {
            try await PurahAIService.ask(
                "Summarize my notes",
                privacy: .localOnly,
                storage: remoteOllama,
                secretStore: FakeSecrets(),
                assistant: stubAssistant
            )
        }

        // Remote OpenAI is refused
        let remoteOpenAI = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
            "openAIBaseURL": "https://api.openai.com/v1"
        ])
        await #expect(throws: PurahAIService.Failure.localModelRequired(provider: .httpOpenAI)) {
            try await PurahAIService.ask(
                "Summarize my notes",
                privacy: .localOnly,
                storage: remoteOpenAI,
                secretStore: FakeSecrets(),
                assistant: stubAssistant
            )
        }

        // Local CLI is refused
        let localCLI = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.localCLI.rawValue,
            "selectedCLI": AICLIExecutable.claude.rawValue
        ])
        await #expect(throws: PurahAIService.Failure.localModelRequired(provider: .localCLI)) {
            try await PurahAIService.ask(
                "Summarize my notes",
                privacy: .localOnly,
                storage: localCLI,
                secretStore: FakeSecrets(),
                assistant: stubAssistant
            )
        }
    }

    // MARK: - 5. Permissions & Manifest Wiring Tests

    @Test("Accessibility and Screen Recording permissions are TCC-gated and declared on AI manifest")
    func testPerceptionPermissionsWiring() async throws {
        #expect(PluginPermission.accessibility.isTCCRestricted)
        #expect(PluginPermission.accessibility.privacySettingsAnchor == "Privacy_Accessibility")
        #expect(PluginPermission.screenRecording.isTCCRestricted)
        #expect(PluginPermission.screenRecording.privacySettingsAnchor == "Privacy_ScreenCapture")

        let aiManifest = try #require(PurahPluginManifest.builtInCatalog.first { $0.id == "ai" })
        #expect(aiManifest.permissions.contains(.accessibility))
        #expect(aiManifest.permissions.contains(.screenRecording))

        let manager = PermissionManager(
            accessibilityTrustedReader: { false },
            accessibilityRequester: { true },
            screenRecordingPreflightReader: { false },
            screenRecordingRequester: { false }
        )
        #expect(manager.status(for: .accessibility) == .notDetermined)
        #expect(manager.status(for: .screenRecording) == .notDetermined)
        #expect(manager.status(for: .accessibility) != .standardCapability)
        #expect(manager.status(for: .screenRecording) != .standardCapability)

        let axGranted = await manager.requestAccess(for: .accessibility)
        let srGranted = await manager.requestAccess(for: .screenRecording)
        #expect(axGranted == true)
        #expect(srGranted == false)
    }

    // MARK: - 6. AIAssistantPluginState Role Policy & Ambient Injection Tests

    @Test("AIAssistantPluginState injects screen context & visual attachments per AIRoleCapabilityPolicy")
    func testStateAmbientInjectionRespectsRolePolicy() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_phase8_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeImageURL = tempDir.appendingPathComponent("window-test.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: fakeImageURL)

        let captured = CapturedRequestBox()
        let stubService = AIAssistantService(transport: { request, _, _, _ in
            captured.set(request)
            return "Done"
        })
        let storage = MemoryStorage(strings: [
            "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
            "openAIModel": "gpt-4o"
        ])
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_phase8_test",
            customStorage: PurahPluginFileStorage(pluginId: "ai_phase8_test", customBaseDirectory: tempDir)
        )
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: FakeSecrets(values: ["ai.openAIAPIKey": "sk-test"]),
            aiService: stubService
        )

        let l2Context = AmbientScreenContext(
            appName: "Xcode",
            windowTitle: "ContentView.swift",
            ocrText: "struct ContentView: View",
            capturedImagePath: fakeImageURL.path,
            level: .visualL2
        )

        // 1. Transform role: never receives screen context or image attachment
        state.liveScreenContext = l2Context
        state.isScreenContextAttached = true
        state.sendPrompt("Hello world", role: AIRolePreset.from(action: .translate))
        try await waitForRequestCount(1, in: captured, state: state)
        let translateReq = try #require(captured.current)
        let translateUserText = translateReq.messages.last?.content ?? ""
        #expect(!translateUserText.contains("Active App: Xcode"))
        #expect(translateReq.messages.last?.attachments.isEmpty == true)
        // L2 capture stays intact since transform didn't consume it
        #expect(state.liveScreenContext?.level == AmbientPerceptionLevel.visualL2)

        // 2. Ask (assistant) role with inlineImage vision model: gets screen context + image attachment + action draft instructions, then downgrades L2 -> L1
        state.sendPrompt("What error is shown?", role: AIRolePreset.from(action: .ask))
        try await waitForRequestCount(2, in: captured, state: state)
        let askReq = try #require(captured.current)
        let askUserMsg = try #require(askReq.messages.last)
        #expect(askUserMsg.content.contains("Active App: Xcode"))
        #expect(askUserMsg.content.contains("Window Title: ContentView.swift"))
        #expect(askUserMsg.attachments.contains(where: { $0.filePath == fakeImageURL.path }))
        #expect(askReq.systemPromptOverride?.contains(AIActionDraftParser.actionFenceTag) == true)
        #expect(state.liveScreenContext?.level == AmbientPerceptionLevel.lightL1)

        // 3. Muting screen context suppresses injection on next assistant turn
        state.isScreenContextAttached = false
        state.sendPrompt("Second question", role: AIRolePreset.from(action: .ask))
        try await waitForRequestCount(3, in: captured, state: state)
        let mutedReq = try #require(captured.current)
        #expect(!(mutedReq.messages.last?.content.contains("Active App: Xcode") ?? false))
    }
}
