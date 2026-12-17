// Tests/PurahCoreTests/Phase9InputFirstUXAndSettingsTests.swift
import Testing
import Foundation
import SwiftUI
@testable import PurahCore
@testable import PurahUI

private final class LockedPayloads<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ item: T) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    var snapshot: [T] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

@Suite("Phase 9.5 · Input-First Role Suggestions, Optimistic Vision Fallback & Settings Simplification", .serialized)
@MainActor
struct Phase9InputFirstUXAndSettingsTests {

    private var allSixBuiltInRoles: [AIRolePreset] {
        [
            AIRolePreset.from(action: .ask, isEnabled: true),
            AIRolePreset.from(action: .translate, isEnabled: true),
            AIRolePreset.from(action: .polish, isEnabled: true),
            AIRolePreset.from(action: .fixGrammar, isEnabled: true),
            AIRolePreset.from(action: .explainCode, isEnabled: true),
            AIRolePreset.from(action: .summarize, isEnabled: true)
        ]
    }

    @Test("RoleIntentSuggester scores empty, slash-command, code, long article, short prose, and custom roles deterministically")
    func testRoleIntentSuggesterScoring() {
        let roles = allSixBuiltInRoles

        // 1. Empty or < 4 trimmed characters -> []
        #expect(RoleIntentSuggester.suggestedRoles(for: "", enabledRoles: roles).isEmpty)
        #expect(RoleIntentSuggester.suggestedRoles(for: "   ", enabledRoles: roles).isEmpty)
        #expect(RoleIntentSuggester.suggestedRoles(for: "hi", enabledRoles: roles).isEmpty)

        // 2. Leading slash command -> [] (slash popup handles commands)
        #expect(RoleIntentSuggester.suggestedRoles(for: "/translate Bonjour", enabledRoles: roles).isEmpty)
        #expect(RoleIntentSuggester.suggestedRoles(for: "/write-swift", enabledRoles: roles).isEmpty)

        // 3. Swift & Python code snippets -> ranks `explain` first, never includes `ask`
        let swiftSnippet = """
        func resolveCapabilities(for model: String) -> Bool {
            let trimmed = model.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty
        }
        """
        let swiftSuggested = RoleIntentSuggester.suggestedRoles(for: swiftSnippet, enabledRoles: roles, limit: 3)
        #expect(swiftSuggested.count == 3)
        #expect(swiftSuggested.first?.id == AIQuickActionType.explainCode.id)
        #expect(swiftSuggested[1].id == AIQuickActionType.summarize.id)
        #expect(!swiftSuggested.contains(where: { $0.id == AIQuickActionType.ask.id }))

        let pythonSnippet = """
        def compute_checksum(payload: bytes) -> str:
            return hashlib.sha256(payload).hexdigest()
        """
        let pythonSuggested = RoleIntentSuggester.suggestedRoles(for: pythonSnippet, enabledRoles: roles, limit: 3)
        #expect(pythonSuggested.first?.id == AIQuickActionType.explainCode.id)

        // 4. Multi-paragraph / long article -> ranks `summarize`, `translate`, `polish`
        let article = """
        Quarterly architecture review notes from the platform reliability team.
        First, connection pooling across regional edge gateways reduced tail latency by 38 percent during peak traffic windows.
        Second, migrating background telemetry flushes onto bounded batch queues eliminated idle wakeups on battery power.
        Third, rollout verification will continue across staging clusters next Tuesday morning.
        """
        let articleSuggested = RoleIntentSuggester.suggestedRoles(for: article, enabledRoles: roles, limit: 3)
        #expect(articleSuggested.map(\.id) == [
            AIQuickActionType.summarize.id,
            AIQuickActionType.translate.id,
            AIQuickActionType.polish.id
        ])

        // 5. Short non-code sentence -> ranks `translate`, `polish`, `grammar`
        let shortSentence = "Could you review our launch announcement draft before noon?"
        let shortSuggested = RoleIntentSuggester.suggestedRoles(for: shortSentence, enabledRoles: roles, limit: 3)
        #expect(shortSuggested.map(\.id) == [
            AIQuickActionType.translate.id,
            AIQuickActionType.polish.id,
            AIQuickActionType.fixGrammar.id
        ])

        // 6. Custom user-created role boosts on title word match and remains reachable at baseline
        let customSQLRole = AIRolePreset(
            id: "role-sql-tuner",
            title: "SQL Query Tuner",
            systemIcon: "cylinder.split.1x2",
            systemPrompt: "Optimize SQL queries.",
            isTransform: false,
            isEnabled: true,
            isBuiltIn: false
        )
        let withCustom = roles + [customSQLRole]
        let sqlMatched = RoleIntentSuggester.suggestedRoles(
            for: "Please optimize this slow postgres query plan for orders",
            enabledRoles: withCustom,
            limit: 3
        )
        #expect(sqlMatched.first?.id == "role-sql-tuner")

        let baselineCustomOnly = RoleIntentSuggester.suggestedRoles(
            for: "Hello world draft",
            enabledRoles: [AIRolePreset.from(action: .ask), customSQLRole],
            limit: 3
        )
        #expect(baselineCustomOnly.map(\.id) == ["role-sql-tuner"])
    }

    @Test("Optimistic HTTP vision capability resolves .inlineImage for custom model IDs and automatically falls back to local OCR on HTTP 400 and 422")
    func testOptimisticHTTPVisionAndAutomaticOCRFallback() async throws {
        // 1. Custom router model ID `auto/hy4flash-free` resolves optimistically to `.inlineImage`
        let caps = AIProviderCapabilities.resolve(
            provider: .httpOpenAI,
            cliExecutable: .claude,
            model: "auto/hy4flash-free",
            baseURL: "https://openrouter.ai/api/v1"
        )
        #expect(caps.supportsVision == true)
        #expect(caps.visualTransport == .inlineImage)

        // 2. OpenAI-compatible presets default maxTokens to nil (omitting `"max_tokens"`), while Anthropic defaults to 8192
        #expect(AIHTTPProviderProfile.defaultOpenAI().maxTokens == nil)
        #expect(AIHTTPProviderProfile.openRouterPreset().maxTokens == nil)
        #expect(AIHTTPProviderProfile.deepSeekPreset().maxTokens == nil)
        #expect(AIHTTPProviderProfile.localOllamaPreset().maxTokens == nil)
        #expect(AIHTTPProviderProfile.defaultAnthropic().maxTokens == 8192)
        #expect(AIHTTPProviderProfile.customAnthropicPreset().maxTokens == 8192)

        // Legacy JSON with explicit maxTokens still decodes cleanly
        let legacyJSON = #"{"id":"legacy-1","name":"Legacy","protocolKind":"openai_compatible","baseURL":"https://api.openai.com/v1","model":"gpt-4o","maxTokens":4096}"#
        let decodedLegacy = try JSONDecoder().decode(AIHTTPProviderProfile.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.maxTokens == 4096)

        // 3. Automatic retry on HTTP 400 and HTTP 422 re-encodes with `modelAcceptsImages: false` (using local OCR text) and omits max_tokens when nil
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_p95_ocr_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageURL = tempDir.appendingPathComponent("window-capture.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9]).write(to: imageURL)

        for statusToReject in [400, 422] {
            let capturedBodies = LockedPayloads<[String: Any]>()
            let transport: AIAssistantService.HTTPDataTransport = { request in
                let rawBody = request.httpBody ?? Data()
                let parsed = (try? JSONSerialization.jsonObject(with: rawBody) as? [String: Any]) ?? [:]
                capturedBodies.append(parsed)
                let attemptNumber = capturedBodies.snapshot.count
                if attemptNumber == 1 {
                    let errPayload = #"{"error":{"message":"Upstream model auto/hy4flash-free does not support image_url content blocks"}}"#
                    let http = HTTPURLResponse(
                        url: request.url!,
                        statusCode: statusToReject,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "application/json"]
                    )!
                    return (Data(errPayload.utf8), http)
                }
                let sse = """
                data: {"model":"auto/hy4flash-free","choices":[{"delta":{"content":"Fallback OCR answer"}}]}

                data: [DONE]
                """
                let ok = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]
                )!
                return (Data(sse.utf8), ok)
            }

            let service = AIAssistantService(httpDataTransport: transport)
            let attachment = AIAttachmentItem(
                name: "window-capture.jpg",
                kind: .image,
                filePath: imageURL.path,
                textPreview: "Fatal error: Index out of range at MainView.swift:42",
                byteSize: 8
            )
            let userMsg = AIChatMessage(
                role: .user,
                content: "Window Screenshot: Attached inline as an image.\n\nWhat crashed?",
                attachments: [attachment]
            )

            let reply = try await service.streamChat(
                messages: [userMsg],
                provider: .httpOpenAI,
                apiKey: "sk-router",
                endpoint: "https://openrouter.ai/api/v1",
                model: "auto/hy4flash-free",
                maxTokens: nil
            )
            #expect(reply == "Fallback OCR answer")

            let calls = capturedBodies.snapshot
            #expect(calls.count == 2, "Expected 1 initial multimodal request + 1 automatic OCR fallback retry for HTTP \(statusToReject)")

            // Attempt 1 sent multimodal `image_url` array and omitted `max_tokens`
            #expect(calls[0]["max_tokens"] == nil)
            let firstMsgs = try #require(calls[0]["messages"] as? [[String: Any]])
            let firstUserParts = try #require(firstMsgs.last?["content"] as? [[String: Any]])
            #expect(firstUserParts.contains(where: { ($0["type"] as? String) == "image_url" }))

            // Attempt 2 sent plain string content with local Vision OCR text and zero `image_url` blocks
            let secondMsgs = try #require(calls[1]["messages"] as? [[String: Any]])
            let secondUserText = try #require(secondMsgs.last?["content"] as? String)
            #expect(secondUserText.contains("Fatal error: Index out of range at MainView.swift:42"))
            #expect(!secondUserText.contains("Attached inline as an image."))
        }
    }

    @Test("Input-first state defaults to Assistant, runs transform vs non-transform role suggestions, and returns cleanly from Transform card")
    func testInputFirstAssistantDefaultAndRoleSuggestionExecution() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_p95_state_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p95_input_first")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_p95", defaults: defaults)
        // Even if legacy storage had `selectedRoleId = "translate"`, fresh state ALWAYS opens in `ask`
        storage.set("translate", forKey: "selectedRoleId")

        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p95", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p95", customStorage: fileStorage)
        let fakeService = AIAssistantService(transport: { req, _, _, onChunk in
            let last = req.messages.last?.content ?? ""
            let out = last.contains("Bonjour") ? "Hello there" : "Explained closure capture"
            onChunk?(out)
            return out
        })

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            aiService: fakeService
        )
        #expect(state.selectedRoleId == AIQuickActionType.ask.id)

        // 1. Clicking a Non-Transform suggested role (`explain`) sends on continuous Assistant timeline & clears composer
        state.currentInputText = "let closure = { [weak self] in self?.run() }"
        state.applySuggestedRole(AIRolePreset.from(action: .explainCode))
        for _ in 0..<60 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(state.selectedRoleId == AIQuickActionType.ask.id)
        #expect(state.currentInputText.isEmpty)
        #expect(state.activeSession?.messages.count == 2)
        #expect(state.workflowMessages.isEmpty)

        // 2. Clicking a Transform suggested role (`translate`) opens Stateless Transform Card & runs immediately
        state.currentInputText = "Bonjour tout le monde"
        state.applySuggestedRole(AIRolePreset.from(action: .translate))
        for _ in 0..<60 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(state.selectedRoleId == AIQuickActionType.translate.id)
        #expect(state.workflowMessages.count == 2)
        #expect(state.latestAssistantMessage(for: "translate")?.content == "Hello there")
        #expect(state.activeSession?.messages.count == 2, "Transform suggestion must not pollute Assistant timeline")

        // 3. Clicking `Back to Assistant` clears transient transform card and returns to `ask`
        state.returnToAssistantTimeline()
        #expect(state.selectedRoleId == AIQuickActionType.ask.id)
        #expect(state.workflowMessages.isEmpty)

        // 4. Smoke-instantiate settings & drawer views (including collapsed Local Skills & Transform Workbench)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let settingsView = AIAssistantPluginSettingsView(state: state, store: store)
        let drawerView = AIAssistantDrawerView(state: state, store: store)
        let workbenchView = AIAssistantRoleWorkbenchView(
            role: AIRolePreset.from(action: .polish),
            state: state,
            store: store,
            showRoleSwitcher: true,
            cardHeight: 280
        )
        _ = settingsView.body
        _ = drawerView.body
        _ = workbenchView.body
    }

    @Test("Zero Unicode emojis across all Phase 9.5 modified Swift files and localization tables")
    func testZeroUnicodeEmojisAcrossModifiedFilesAndLocalization() throws {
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

        let modifiedSwiftFiles = [
            "Sources/PurahCore/Models/AIAssistantModels.swift",
            "Sources/PurahCore/Models/AIRoleAndProviderPolicy.swift",
            "Sources/PurahCore/Services/AIAssistantService.swift",
            "Sources/PurahCore/Services/AIAttachmentEncoder.swift",
            "Sources/PurahCore/Services/AmbientPerceptionService.swift",
            "Sources/PurahCore/Services/RoleIntentSuggester.swift",
            "Sources/PurahUI/Plugins/BuiltIn/AIAssistantPlugin.swift",
            "Sources/PurahUI/Plugins/States/AIAssistantPluginState.swift",
            "Sources/PurahUI/DrawerPanels/AIAssistantDrawerView.swift",
            "Sources/PurahUI/DrawerPanels/AIAssistantThreadView.swift",
            "Sources/PurahUI/DrawerPanels/AIAssistantRoleWorkbenchView.swift"
        ]

        var violations: [String] = []
        for relative in modifiedSwiftFiles {
            let url = repoRoot.appendingPathComponent(relative)
            let content = try String(contentsOf: url, encoding: .utf8)
            for (idx, line) in content.components(separatedBy: .newlines).enumerated() {
                if line.unicodeScalars.contains(where: isBannedEmojiScalar) {
                    violations.append("\(relative):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(violations.isEmpty, "Unicode emojis are forbidden in Swift sources: \(violations)")

        let newKeys = [
            "ai.skills.local.summaryBadge",
            "ai.skills.local.expandHelp",
            "ai.skills.local.collapseHelp",
            "ai.skills.local.searchPlaceholder",
            "ai.skills.local.sourceAll",
            "ai.skills.local.noMatchingSkills",
            "ai.skills.local.showMore",
            "ai.thread.suggestedRolesHelp",
            "ai.workflow.backToAssistantHelp"
        ]

        let loc = TestDefaults.makeLocalizationManager("p95_emoji_check")
        for lang in [AppLanguage.english, .chinese, .traditionalChinese] {
            loc.currentLanguage = lang
            for key in newKeys {
                let value = loc.localized(key)
                #expect(value != key, "Untranslated key \(key) in \(lang.rawValue)")
                #expect(
                    !value.unicodeScalars.contains(where: isBannedEmojiScalar),
                    "Unicode emoji found in \(lang.rawValue) key \(key): \(value)"
                )
            }
        }
    }
}
