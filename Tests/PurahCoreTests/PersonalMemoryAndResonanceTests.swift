// Tests/PurahCoreTests/PersonalMemoryAndResonanceTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

private final class LockedStringListBox: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []

    func append(_ value: String) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }

    var snapshot: [String] {
        lock.lock()
        let copy = values
        lock.unlock()
        return copy
    }
}

@Suite("Wave 1 · Living Memory Book, Digest Distillation & Personal Resonance")
@MainActor
struct PersonalMemoryAndResonanceTests {

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-wave1-tests", isDirectory: true)
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func tmpOutputDirectory() -> URL {
        if let raw = ProcessInfo.processInfo.environment["TMPDIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    // MARK: - 1. PersonalResonanceEngine Tests

    @Test("PersonalResonanceEngine matches English and CJK across Memory, Digest, Note, Clipboard, and Shelf with self-duplicate suppression")
    func testPersonalResonanceEngineScoringAndDuplicateSuppression() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let candidates: [PersonalResonanceCandidate] = [
            PersonalResonanceCandidate(
                id: "mem-1",
                source: .memory,
                title: "Project",
                snippet: "Purah uses SigningIdentity.lock for macOS TCC designated requirement stability",
                timestamp: now.addingTimeInterval(-3_600),
                isPinned: true
            ),
            PersonalResonanceCandidate(
                id: "ep-1",
                source: .episodicDigest,
                title: "Envoy mTLS Gateway Topology",
                snippet: "Configured Envoy mTLS termination with rate limiting on port 8443.",
                timestamp: now.addingTimeInterval(-86_400),
                isPinned: false
            ),
            PersonalResonanceCandidate(
                id: "note-1",
                source: .note,
                title: "轨道布局设计笔记",
                snippet: "边缘轨道默认聚合模式，支持滑动展开抽屉与实时预览。",
                timestamp: now.addingTimeInterval(-1_800),
                isPinned: true,
                subtitle: "design"
            ),
            PersonalResonanceCandidate(
                id: "clip-self",
                source: .clipboard,
                title: "SigningIdentity.lock check",
                snippet: "How does Purah SigningIdentity.lock preserve TCC stability?",
                timestamp: now,
                isPinned: false
            ),
            PersonalResonanceCandidate(
                id: "shelf-1",
                source: .shelf,
                title: "envoy-mtls-config.yaml",
                snippet: "envoy-mtls-config.yaml (gateway-infra)",
                timestamp: now.addingTimeInterval(-600),
                isPinned: false,
                subtitle: "gateway-infra"
            ),
            PersonalResonanceCandidate(
                id: "unrelated-1",
                source: .note,
                title: "Grocery List",
                snippet: "Buy oat milk, sourdough bread, and espresso beans.",
                timestamp: now,
                isPinned: true
            )
        ]

        // 1. English cross-source query excludes exact duplicate clipboard item and unrelated note.
        let englishQuery = "How does Purah SigningIdentity.lock preserve TCC stability?"
        let enMatches = PersonalResonanceEngine.findMatches(
            query: englishQuery,
            candidates: candidates,
            limit: 3,
            minimumScore: 0.34,
            now: now
        )
        #expect(!enMatches.isEmpty)
        #expect(enMatches.contains(where: { $0.candidate.id == "mem-1" }))
        #expect(!enMatches.contains(where: { $0.candidate.id == "clip-self" }), "Exact duplicate clipboard text must be suppressed")
        #expect(!enMatches.contains(where: { $0.candidate.id == "unrelated-1" }))

        // 2. Cross-source Envoy query ranks both episodic digest and drop shelf file.
        let envoyMatches = PersonalResonanceEngine.findMatches(
            query: "Check envoy mTLS config and gateway rate limiting",
            candidates: candidates,
            limit: 3,
            minimumScore: 0.34,
            now: now
        )
        #expect(envoyMatches.contains(where: { $0.candidate.source == .episodicDigest }))
        #expect(envoyMatches.contains(where: { $0.candidate.source == .shelf }))

        // 3. CJK unigram + bigram matching finds the CJK note cleanly.
        let cjkMatches = PersonalResonanceEngine.findMatches(
            query: "帮我查看边缘轨道布局与抽屉预览设计",
            candidates: candidates,
            limit: 3,
            minimumScore: 0.34,
            now: now
        )
        #expect(cjkMatches.first?.candidate.id == "note-1")
        #expect(!cjkMatches.first!.matchedTerms.isEmpty)

        // 4. Threshold filtering blocks unrelated query.
        let noMatches = PersonalResonanceEngine.findMatches(
            query: "quantum entanglement superconductivity",
            candidates: candidates,
            limit: 3,
            minimumScore: 0.34,
            now: now
        )
        #expect(noMatches.isEmpty)

        // 5. Prompt block formatting wraps in <resonant_personal_context> and respects maxChars.
        let block = PersonalResonanceEngine.promptBlock(for: envoyMatches, maxChars: 1_400)
        #expect(block.hasPrefix("<resonant_personal_context>"))
        #expect(block.hasSuffix("</resonant_personal_context>"))
        #expect(block.contains("[episodicDigest]"))
        #expect(block.contains("[shelf]"))
        #expect(PersonalResonanceEngine.promptBlock(for: [], maxChars: 1_400) == "")
    }

    // MARK: - 2. MemoryConsolidator.distillEpisodicDigest Tests

    @Test("MemoryConsolidator.distillEpisodicDigest parses valid fenced/think JSON and safely falls back to nil on malformed JSON")
    func testDistillEpisodicDigestWithMockHTTPTransport() async {
        let session = AIChatSession(id: "sess-digest-1", title: "K8s Ingress Debugging")
        let messages = [
            AIChatMessage(role: .user, content: "Why are our gRPC streams dropping after 60s through Nginx ingress?"),
            AIChatMessage(role: .assistant, content: "Increase proxy-read-timeout and proxy-send-timeout annotations to 3600s.")
        ]

        // Valid JSON wrapped in <think> + ```json fences via mock httpDataTransport.
        let validService = AIAssistantService(httpDataTransport: { request in
            let sse = """
            data: {"model":"gpt-4o-mini","choices":[{"delta":{"content":"<think>summarizing turn</think>\\n```json\\n{\\"title\\": \\"gRPC Ingress Timeout Fix\\", \\"summary\\": \\"Resolved 60s gRPC stream drops by raising Nginx proxy-read-timeout and proxy-send-timeout to 3600s.\\", \\"keywords\\": [\\"grpc\\", \\"nginx\\", \\"timeout\\"]}\\n```"}}]}

            data: [DONE]

            """
            return (
                Data(sse.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            )
        })

        let settings = AISettingsSnapshot(
            provider: .httpOpenAI,
            cli: .claude,
            apiKey: "sk-test-digest",
            endpoint: "https://api.openai.com/v1",
            model: "gpt-4o-mini"
        )

        let distilled = await MemoryConsolidator.distillEpisodicDigest(
            session: session,
            messages: messages,
            digestId: "ep-grpc-1",
            settings: settings,
            assistant: validService
        )
        #expect(distilled != nil)
        #expect(distilled?.id == "ep-grpc-1")
        #expect(distilled?.title == "gRPC Ingress Timeout Fix")
        #expect(distilled?.summary.contains("3600s") == true)
        #expect(distilled?.keywords == ["grpc", "nginx", "timeout"])
        #expect(distilled?.turnCount == 2)

        // Malformed JSON returns nil cleanly without throwing.
        let invalidService = AIAssistantService(httpDataTransport: { request in
            let sse = """
            data: {"model":"gpt-4o-mini","choices":[{"delta":{"content":"Sorry, I cannot output JSON right now {broken"}}]}

            data: [DONE]

            """
            return (
                Data(sse.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            )
        })

        let fallbackNil = await MemoryConsolidator.distillEpisodicDigest(
            session: session,
            messages: messages,
            digestId: "ep-grpc-1",
            settings: settings,
            assistant: invalidService
        )
        #expect(fallbackNil == nil)
    }

    // MARK: - 3. AIAssistantPluginState Memory Toggle, Receipt Undo & Resonance Lifecycle

    @Test("AIAssistantPluginState persists memory toggle, reverts turn memory receipts, and injects/clears attached resonance")
    func testStateMemoryToggleReceiptUndoAndResonanceFlow() async throws {
        let tempDir = try makeTempDir("state_flow")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("wave1_state")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_wave1_state", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_wave1_state", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_wave1_state", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        let secrets = InMemorySecretStore()
        secrets.setSecret("sk-wave1-key", forKey: "ai.openAIAPIKey")

        let capturedPrompts = LockedStringListBox()
        let service = AIAssistantService(httpDataTransport: { request in
            if let body = request.httpBody, let text = String(data: body, encoding: .utf8) {
                capturedPrompts.append(text)
            }
            let sse = """
            data: {"model":"gpt-4o-mini","choices":[{"delta":{"content":"Acknowledged your preference."}}]}

            data: [DONE]

            """
            return (
                Data(sse.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            )
        })

        // 1. Default isLongTermMemoryEnabled is true, then persists false across reload.
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: secrets,
            aiService: service,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        #expect(state.isLongTermMemoryEnabled == true)
        state.isLongTermMemoryEnabled = false

        let reloaded = AIAssistantPluginState(
            storage: storage,
            repository: PurahDiskRepository<AIChatSession>(pluginId: "ai_wave1_state", customStorage: fileStorage),
            secretStore: secrets,
            aiService: service,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        #expect(reloaded.isLongTermMemoryEnabled == false)
        reloaded.isLongTermMemoryEnabled = true

        // 2. Mutual exclusion between Memory Book and History Search overlay.
        reloaded.isShowingHistoryPanel = true
        #expect(reloaded.isShowingHistoryPanel == true)
        reloaded.isShowingMemoryBook = true
        #expect(reloaded.isShowingMemoryBook == true)
        #expect(reloaded.isShowingHistoryPanel == false)
        reloaded.isShowingHistoryPanel = true
        #expect(reloaded.isShowingMemoryBook == false)
        reloaded.isShowingHistoryPanel = false

        // 3. Turn receipt undo reverts added memory item and marks receipt reverted.
        let addedItem = try #require(reloaded.addManualMemory(
            category: .preference,
            content: "Use Swift Testing with @Suite and #expect",
            isPinned: true
        ))
        let receipt = MemoryTurnReceipt(
            addedIds: [addedItem.id],
            summaryLabel: "Use Swift Testing with @Suite and #expect",
            isReverted: false
        )
        let msgId = UUID()
        let sessionId = reloaded.activeSessionId
        if let sIdx = reloaded.sessions.firstIndex(where: { $0.id == sessionId }) {
            reloaded.sessions[sIdx].messages = [
                AIChatMessage(role: .user, content: "Remember I use Swift Testing"),
                AIChatMessage(id: msgId, role: .assistant, content: "Got it.", memoryReceipt: receipt)
            ]
            reloaded.persistSession(reloaded.sessions[sIdx])
        }

        reloaded.undoMemoryReceipt(for: msgId)
        #expect(memoryStore.item(id: addedItem.id) == nil)
        let revertedMsg = reloaded.activeSession?.messages.first(where: { $0.id == msgId })
        #expect(reloaded.personalMemories.isEmpty)
        #expect(revertedMsg?.memoryReceipt?.isReverted == true)

        // 4. Resonance refresh + attach + sendPrompt injects <resonant_personal_context> and clears matches.
        _ = reloaded.addManualMemory(
            category: .project,
            content: "Purah uses SigningIdentity.lock for TCC designated requirements",
            isPinned: true
        )
        reloaded.currentInputText = "How does SigningIdentity.lock protect TCC?"
        reloaded.refreshResonanceMatches(for: reloaded.currentInputText)
        #expect(!reloaded.activeResonanceMatches.isEmpty)

        reloaded.attachAllActiveResonance()
        #expect(reloaded.attachedResonanceMatches.count == reloaded.activeResonanceMatches.count)

        reloaded.selectedProvider = .httpOpenAI
        reloaded.openAIAPIKey = "sk-wave1-key"
        reloaded.sendPrompt(reloaded.currentInputText, role: AIRolePreset.from(action: .ask))
        for _ in 0..<80 where reloaded.isStreaming {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(reloaded.attachedResonanceMatches.isEmpty)
        #expect(reloaded.activeResonanceMatches.isEmpty)
        #expect(reloaded.isResonancePreviewExpanded == false)
        let sentBody = capturedPrompts.snapshot.joined(separator: "\n")
        #expect(sentBody.contains("<resonant_personal_context>"))
        #expect(sentBody.contains("SigningIdentity.lock"))

        // 5. Async chapter episodic digest distillation updates deterministic digest when backgroundMemory resolves HTTP.
        let chapterService = AIAssistantService(httpDataTransport: { request in
            let sse = """
            data: {"model":"gpt-4o-mini","choices":[{"delta":{"content":"{\\"title\\": \\"TCC Signing Policy\\", \\"summary\\": \\"Confirmed SigningIdentity.lock preserves macOS TCC grants across builds.\\", \\"keywords\\": [\\"tcc\\", \\"signing\\"]}"}}]}

            data: [DONE]

            """
            return (
                Data(sse.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            )
        })
        let chapterState = AIAssistantPluginState(
            storage: ScopedPluginStorage(pluginId: "ai_wave1_ch", defaults: defaults),
            repository: PurahDiskRepository<AIChatSession>(pluginId: "ai_wave1_ch", customStorage: fileStorage),
            secretStore: secrets,
            aiService: chapterService,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        chapterState.selectedProvider = .httpOpenAI
        chapterState.openAIAPIKey = "sk-wave1-key"
        if let sIdx = chapterState.sessions.firstIndex(where: { $0.id == chapterState.activeSessionId }) {
            chapterState.sessions[sIdx].messages = [
                AIChatMessage(role: .user, content: "Explain SigningIdentity.lock"),
                AIChatMessage(role: .assistant, content: "It pins the designated requirement for TCC.")
            ]
        }
        let startedNewTopic = chapterState.startNewTopic()
        #expect(startedNewTopic == true)
        await chapterState.waitForPendingMemoryConsolidation()
        #expect(chapterState.episodicDigests.contains(where: { $0.title == "TCC Signing Policy" }))
    }

    // MARK: - 4. UI Layout & Visual Snapshot Test (340pt & 420pt, Dark & Light)

    @Test("Memory Book overlay and Thread Echo Pill + Receipt render without width overflow at 340pt and 420pt in Dark & Light modes")
    func testWave1UILayoutBoundsAndVisualSnapshots() throws {
        let tempDir = try makeTempDir("ui_snapshots")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("wave1_ui_snap")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_wave1_ui", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_wave1_ui", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_wave1_ui", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            memoryStore: memoryStore
        )

        _ = state.addManualMemory(
            category: .preference,
            content: "Prefer concise Swift 6 explanations without boilerplate prose.",
            isPinned: true
        )
        _ = state.addManualMemory(
            category: .project,
            content: "Purah rail bars stay 8pt wide and drawers slide co-planar with barHeight.",
            namespace: PersonalMemoryNamespace.app("com.apple.dt.Xcode")
        )
        _ = state.addManualMemory(
            category: .decision,
            content: "Wave 1 keeps PersonalResonanceEngine 100% on-device with zero network calls."
        )
        memoryStore.saveEpisodicDigest(AISessionEpisodicDigest(
            id: "ep-snap-1",
            title: "Bezel Drawer Motion Polish",
            summary: "Unified drawer entrance springs under PurahMotionPolicy and verified 340pt narrow bounds.",
            keywords: ["drawer", "motion", "340pt"],
            turnCount: 6
        ))
        state.refreshMemorySnapshot()

        let receipt = MemoryTurnReceipt(
            addedIds: ["mem-snap-1"],
            summaryLabel: "Prefer concise Swift 6 explanations",
            isReverted: false
        )
        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].messages = [
                AIChatMessage(role: .user, content: "Remember I prefer concise Swift 6 explanations."),
                AIChatMessage(
                    role: .assistant,
                    content: "Noted — I will keep Swift 6 answers direct and concise.",
                    resolvedModel: "gpt-4o-mini",
                    memoryReceipt: receipt
                )
            ]
        }

        state.currentInputText = "How should bezel drawers animate at 340pt?"
        state.refreshResonanceMatches(for: state.currentInputText)
        state.attachAllActiveResonance()
        state.isResonancePreviewExpanded = true

        let outDir = tmpOutputDirectory()

        // Render & verify Memory Book at 340pt Dark and 420pt Light
        let book340Dark = outDir.appendingPathComponent("wave1_memory_book_340_dark.png")
        let book420Light = outDir.appendingPathComponent("wave1_memory_book_420_light.png")
        let echo340Dark = outDir.appendingPathComponent("wave1_echo_receipt_340_dark.png")

        try renderAndVerify(
            AIMemoryBookOverlayView(state: state, store: store),
            size: CGSize(width: 340, height: 420),
            isDark: true,
            outputURL: book340Dark
        )
        try renderAndVerify(
            AIMemoryBookOverlayView(state: state, store: store),
            size: CGSize(width: 420, height: 460),
            isDark: false,
            outputURL: book420Light
        )

        // Render & verify Thread View (Memory Receipt Chip + Echo Pill + Preview) at 340pt Dark and 420pt Light
        try renderAndVerify(
            AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: 340,
                cardHeight: 420,
                initialComposerExpanded: true
            ),
            size: CGSize(width: 340, height: 420),
            isDark: true,
            outputURL: echo340Dark
        )

        // Also assert 420pt Light layout bounds for Thread View without overflow.
        try verifyLayoutBounds(
            AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: 420,
                cardHeight: 420,
                initialComposerExpanded: true
            ),
            size: CGSize(width: 420, height: 420),
            isDark: false
        )

        #expect(FileManager.default.fileExists(atPath: book340Dark.path))
        #expect(FileManager.default.fileExists(atPath: book420Light.path))
        #expect(FileManager.default.fileExists(atPath: echo340Dark.path))
        print("WAVE1_SNAPSHOT_PNGS: \(book340Dark.path) | \(book420Light.path) | \(echo340Dark.path)")
    }

    private func verifyLayoutBounds<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool
    ) throws {
        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let rootView = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.purahContextMenuEnabled, false)
            .frame(width: size.width, height: size.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance
        hosting.layoutSubtreeIfNeeded()

        let fitting = hosting.fittingSize
        #expect(fitting.width.isFinite && fitting.height.isFinite)
        #expect(fitting.width > 0 && fitting.height > 0)
        #expect(fitting.width <= size.width + 1.0, "Horizontal overflow at \(size.width)pt: fitting.width=\(fitting.width)")
        #expect(hosting.bounds.width == size.width)
        #expect(hosting.bounds.height == size.height)
    }

    private func renderAndVerify<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool,
        outputURL: URL
    ) throws {
        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let rootView = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.purahContextMenuEnabled, false)
            .frame(width: size.width, height: size.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let previousAppearance = NSApp?.appearance
        NSApp?.appearance = appearance
        defer { NSApp?.appearance = previousAppearance }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()

        let fitting = hosting.fittingSize
        #expect(fitting.width.isFinite && fitting.height.isFinite)
        #expect(fitting.width > 0 && fitting.height > 0)
        #expect(fitting.width <= size.width + 1.0, "Horizontal overflow at \(size.width)pt: fitting.width=\(fitting.width)")
        #expect(hosting.bounds.width == size.width)
        #expect(hosting.bounds.height == size.height)

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: outputURL, options: .atomic)
        window.orderOut(nil)
    }
}
