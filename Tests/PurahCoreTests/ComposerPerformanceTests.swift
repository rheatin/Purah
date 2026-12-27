// Tests/PurahCoreTests/ComposerPerformanceTests.swift
import Testing
import Foundation
import Observation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

private final class CountingSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var _readCount: Int = 0

    func secret(forKey key: String) -> String? {
        lock.lock()
        _readCount += 1
        let val = values[key]
        lock.unlock()
        return val
    }

    func setSecret(_ value: String?, forKey key: String) {
        lock.lock()
        if let value, !value.isEmpty {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
        lock.unlock()
    }

    var readCount: Int {
        lock.lock()
        let count = _readCount
        lock.unlock()
        return count
    }

    func resetReadCount() {
        lock.lock()
        _readCount = 0
        lock.unlock()
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool = false

    func mark() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isSet: Bool {
        lock.lock()
        let current = value
        lock.unlock()
        return current
    }
}

private nonisolated func isRunningOffMainThread() -> Bool {
    !Thread.isMainThread
}

@MainActor
private final class MockComposerVoiceBackend: AIVoiceBackend {
    func startRecording(
        onPartialTranscript: @escaping @MainActor (String) -> Void,
        onAudioLevel: @escaping @MainActor (Float) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async throws {
        onAudioLevel(0.65)
        onPartialTranscript("Testing live dictation")
    }

    func stopRecording(whisperEndpoint: AIVoiceWhisperEndpoint?) async throws -> String {
        "Testing live dictation"
    }

    func cancelRecording() async {}
}

@Suite("AI Assistant Composer Performance & Timeline Observation Isolation")
@MainActor
struct ComposerPerformanceTests {

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-composer-perf-tests", isDirectory: true)
            .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedState(
        prefix: String,
        secretStore: any SecretStore = CountingSecretStore()
    ) throws -> (state: AIAssistantPluginState, store: PurahWorkspaceStore, defaults: UserDefaults, suiteName: String, tempDir: URL) {
        let tempDir = try makeTempDir(prefix)
        let suiteName = TestDefaults.uniqueName(prefix)
        let defaults = TestDefaults.make(suiteName)

        let storage = ScopedPluginStorage(pluginId: "ai_\(prefix)", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_\(prefix)", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_\(prefix)", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        let voiceService = AIVoiceInputService(backend: MockComposerVoiceBackend())
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: secretStore,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore,
            voiceInputService: voiceService
        )
        state.boundStore = store
        return (state, store, defaults, suiteName, tempDir)
    }

    // MARK: - 1. Slash Trigger Zero-Churn & Provider Capability Caching

    @Test("checkSlashTrigger across 200 sequential non-slash keystrokes performs zero redundant state churn in < 50ms")
    func testSlashTriggerZeroChurnAndFastOnNonSlashKeystrokes() throws {
        let secretSpy = CountingSecretStore()
        let env = try makeIsolatedState(prefix: "slash_perf", secretStore: secretSpy)
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }
        let state = env.state

        #expect(state.isSlashMenuVisible == false)

        let invalidationFlag = LockedFlag()
        withObservationTracking {
            _ = state.isSlashMenuVisible
            _ = state.slashQuery
            _ = state.slashTokenRange
            _ = state.selectedSlashIndex
            _ = state.slashTarget
        } onChange: {
            invalidationFlag.mark()
        }

        let sampleSentence = "Draft a concise Swift 6 performance optimization summary for the ambient bezel composer dock without introducing regressions or disk reads on keystrokes during rapid editing sessions in Purah workspace."
        let chars = Array(sampleSentence)
        #expect(chars.count >= 200)

        var typed = ""
        typed.reserveCapacity(200)

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<200 {
                typed.append(chars[i])
                state.checkSlashTrigger(in: typed, cursorLocation: (typed as NSString).length, editing: .composer)
            }
        }

        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        #expect(invalidationFlag.isSet == false, "Non-slash typing must produce ZERO @Observable writes on slash state")
        #expect(state.isSlashMenuVisible == false)
        #expect(elapsedMs < 50.0, "200 non-slash keystrokes took \(elapsedMs)ms (expected < 50ms)")

        // Verify slash trigger still activates & dismisses properly when user actually types '/'.
        let slashText = "hello /tr"
        state.checkSlashTrigger(in: slashText, cursorLocation: (slashText as NSString).length, editing: .composer)
        #expect(state.isSlashMenuVisible == true)
        #expect(state.slashQuery == "tr")
        #expect(!state.filteredSlashCommands.isEmpty)

        state.dismissSlashMenu()
        #expect(state.isSlashMenuVisible == false)
        #expect(state.slashQuery.isEmpty)

        // Verify currentProviderCapabilities caching avoids FileSecretStore reads on repeated renders.
        secretSpy.resetReadCount()
        for _ in 0..<200 {
            _ = state.currentProviderCapabilities
        }
        #expect(secretSpy.readCount == 0, "currentProviderCapabilities must never read SecretStore on keystrokes")

        // Verify switching provider invalidates the cached capability matrix.
        state.selectedProvider = .httpOpenAI
        state.openAIModel = "gpt-4o"
        let openAICaps = state.currentProviderCapabilities
        #expect(openAICaps.visualTransport == .inlineImage)
        #expect(secretSpy.readCount == 0)
    }

    // MARK: - 2. PersonalResonanceEngine 200 Candidates Off-MainActor & Cached

    @Test("PersonalResonanceEngine across 200 candidates runs cleanly off-MainActor with cached embedding and lexical pre-filter in < 100ms")
    func testResonanceEngine200CandidatesOffMainActor() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        var candidates: [PersonalResonanceCandidate] = []
        candidates.reserveCapacity(200)

        // 3 high-signal resonant items (English + CJK)
        candidates.append(
            PersonalResonanceCandidate(
                id: "mem-signing",
                source: .memory,
                title: "SigningIdentity.lock Policy",
                snippet: "Purah pins its local certificate in SigningIdentity.lock so macOS TCC permissions survive updates.",
                timestamp: now.addingTimeInterval(-1_800),
                isPinned: true
            )
        )
        candidates.append(
            PersonalResonanceCandidate(
                id: "note-bezel",
                source: .note,
                title: "Co-Planar Bezel Slide Spec",
                snippet: "Drawers slide co-planar with 8pt rail bars and isolate composer keystrokes from the timeline.",
                timestamp: now.addingTimeInterval(-3_600),
                isPinned: true
            )
        )
        candidates.append(
            PersonalResonanceCandidate(
                id: "note-cjk",
                source: .note,
                title: "输入框性能优化笔记",
                snippet: "将共振检索迁移到后台线程，并隔离时间线视图防止每次按键重绘。",
                timestamp: now.addingTimeInterval(-900),
                isPinned: false
            )
        )

        // 197 diverse background candidates across all source kinds.
        let sources = PersonalResonanceSourceKind.allCases
        for idx in 0..<197 {
            candidates.append(
                PersonalResonanceCandidate(
                    id: "bg-\(idx)",
                    source: sources[idx % sources.count],
                    title: "Archive Topic #\(idx) Quarterly Roadmap",
                    snippet: "Routine operations checklist item \(idx) discussing sprint velocity, backlog hygiene, and calendar coordination.",
                    timestamp: now.addingTimeInterval(-Double(idx + 2) * 3_600),
                    isPinned: idx % 25 == 0,
                    subtitle: "workspace-\(idx % 5)"
                )
            )
        }
        #expect(candidates.count == 200)
        let snapshotCandidates = candidates

        // Prime NLEmbedding cache once so timed measurement validates cached inference + lexical pre-filter.
        let warmQuery = "How does SigningIdentity.lock protect macOS TCC permissions?"
        _ = await Task.detached(priority: .utility) {
            PersonalResonanceEngine.findMatches(query: warmQuery, candidates: Array(snapshotCandidates.prefix(5)), now: now)
        }.value

        let result = await Task.detached(priority: .utility) { () -> (matches: [PersonalResonanceMatch], ranOffMain: Bool, elapsedMs: Double) in
            let offMain = isRunningOffMainThread()
            let clock = ContinuousClock()
            var found: [PersonalResonanceMatch] = []
            let elapsed = clock.measure {
                found = PersonalResonanceEngine.findMatches(
                    query: "How does SigningIdentity.lock keep macOS TCC permissions stable?",
                    candidates: snapshotCandidates,
                    limit: 3,
                    minimumScore: 0.34,
                    now: now
                )
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1e15
            return (found, offMain, ms)
        }.value

        #expect(result.ranOffMain == true, "Resonance search must execute off @MainActor")
        #expect(result.elapsedMs < 100.0, "200-candidate resonance search took \(result.elapsedMs)ms (expected < 100ms)")
        #expect(result.matches.contains(where: { $0.candidate.id == "mem-signing" }))

        // Verify CJK query also matches cleanly off-MainActor.
        let cjkMatches = await Task.detached(priority: .utility) {
            PersonalResonanceEngine.findMatches(
                query: "输入框性能优化怎么隔离时间线重绘？",
                candidates: snapshotCandidates,
                limit: 3,
                minimumScore: 0.34,
                now: now
            )
        }.value
        #expect(cjkMatches.contains(where: { $0.candidate.id == "note-cjk" }))

        // Verify pre-cancelled detached task aborts immediately with empty matches.
        let cancelledTask = Task.detached(priority: .utility) { () -> [PersonalResonanceMatch] in
            withUnsafeCurrentTask { $0?.cancel() }
            return PersonalResonanceEngine.findMatches(
                query: "SigningIdentity.lock TCC permissions",
                candidates: snapshotCandidates,
                limit: 3,
                minimumScore: 0.34,
                now: now
            )
        }
        let cancelledResult = await cancelledTask.value
        #expect(cancelledResult.isEmpty)
    }

    // MARK: - 3. 20-Message Timeline Layout + Composer Isolation & UX Non-Regression

    @Test("AIAssistantThreadView with 20-message timeline (tables, action plan, note_update diff) renders cleanly at 340pt & 420pt without regressing slash, echo, voice, or triage UX")
    func testThreadView20MessageTimelineAndComposerNonRegression() async throws {
        let env = try makeIsolatedState(prefix: "thread_20msg")
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }
        let state = env.state
        let store = env.store

        // Seed 20 rich timeline turns including Markdown tables, a multi-draft Action Plan,
        // and a Living Note `note_update` diff card.
        var messages: [AIChatMessage] = []
        messages.reserveCapacity(20)
        for turn in 0..<8 {
            messages.append(
                AIChatMessage(
                    role: .user,
                    content: "Turn \(turn + 1): Compare latency numbers for composer keystroke path and timeline isolation."
                )
            )
            messages.append(
                AIChatMessage(
                    role: .assistant,
                    content: """
                    ### Latency Breakdown #\(turn + 1)

                    | Stage | Before | After |
                    | --- | --- | --- |
                    | Timeline body | 42ms | 0ms |
                    | Resonance | 180ms (Main) | <10ms (Utility) |
                    | SecretStore | 4ms/key | 0ms (Cached) |

                    - [x] Observation-isolated composer dock
                    - [ ] Confirm smooth 60fps typing
                    """,
                    resolvedModel: "gpt-4o-mini"
                )
            )
        }

        // Turn 17-18: Action Plan Group (2+ drafts)
        messages.append(AIChatMessage(role: .user, content: "Create a 2-step rollout plan for the composer perf fix."))
        messages.append(
            AIChatMessage(
                role: .assistant,
                content: """
                Here is your rollout checklist:

                ```purah-action
                [
                  {
                    "kind": "event",
                    "title": "Composer Perf Verification",
                    "start": "2026-12-24T10:00:00+08:00",
                    "end": "2026-12-24T10:30:00+08:00",
                    "container": "Work"
                  },
                  {
                    "kind": "task",
                    "title": "Tag release build after typing check",
                    "start": "2026-12-24T17:00:00+08:00",
                    "container": "Work"
                  }
                ]
                ```
                """,
                resolvedModel: "gpt-4o-mini"
            )
        )

        // Turn 19-20: Single `note_update` draft with word-level diff
        messages.append(AIChatMessage(role: .user, content: "Update the performance spec note with the new targets."))
        messages.append(
            AIChatMessage(
                role: .assistant,
                content: """
                Proposed spec update:

                ```purah-action
                {
                  "kind": "note_update",
                  "targetId": "perf-spec-note",
                  "title": "Composer Performance Spec",
                  "notes": "# Composer Performance Spec\\n- Isolate timeline from currentInputText\\n- Run PersonalResonanceEngine off MainActor with cached NLEmbedding"
                }
                ```
                """,
                resolvedModel: "gpt-4o-mini"
            )
        )
        #expect(messages.count == 20)

        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].messages = messages
        }

        // Seed memory for resonance echo pill
        _ = state.addManualMemory(
            category: .project,
            content: "Purah composer dock isolates currentInputText from the timeline LazyVStack.",
            isPinned: true
        )

        // 1. Mutate currentInputText -> Echo Pill + Preview
        state.currentInputText = "How does Purah composer dock isolate currentInputText from the timeline?"
        state.refreshResonanceMatches(for: state.currentInputText)
        #expect(!state.activeResonanceMatches.isEmpty, "Echo pill resonance matches must remain functional")
        state.attachAllActiveResonance()
        state.isResonancePreviewExpanded = true

        // 2. Render full 20-message thread at 340pt Dark & 420pt Light
        try verifyLayoutBounds(
            AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: 340,
                cardHeight: 420,
                initialComposerExpanded: true
            ),
            size: CGSize(width: 340, height: 420),
            isDark: true
        )
        try verifyLayoutBounds(
            AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: 420,
                cardHeight: 440,
                initialComposerExpanded: true
            ),
            size: CGSize(width: 420, height: 440),
            isDark: false
        )

        // 3. Slash command popup non-regression
        state.currentInputText = "/ask"
        state.checkSlashTrigger(in: state.currentInputText, cursorLocation: 4, editing: .composer)
        #expect(state.isSlashMenuVisible == true)
        #expect(!state.filteredSlashCommands.isEmpty)
        try verifyLayoutBounds(
            AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: 340,
                cardHeight: 420,
                initialComposerExpanded: true
            ),
            size: CGSize(width: 340, height: 420),
            isDark: true
        )
        state.dismissSlashMenu()

        // 4. Zero-prompt triage strip non-regression
        state.currentInputText = ""
        state.stagedAttachments = [
            AIAttachmentItem(
                name: "architecture.swift",
                kind: .code,
                filePath: "/tmp/architecture.swift",
                textPreview: "struct Sample { let id: Int }"
            )
        ]
        state.refreshDropTriage(runOCR: false)
        #expect(!state.triageSuggestions.isEmpty, "Triage strip suggestions must populate for staged attachments")
        try verifyLayoutBounds(
            AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: 340,
                cardHeight: 420,
                initialComposerExpanded: true
            ),
            size: CGSize(width: 340, height: 420),
            isDark: true
        )

        // 5. Voice recording banner non-regression
        await state.startVoiceDictation()
        #expect(state.voiceInputService.isRecording == true)
        try verifyLayoutBounds(
            AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: 340,
                cardHeight: 420,
                initialComposerExpanded: true
            ),
            size: CGSize(width: 340, height: 420),
            isDark: true
        )
        await state.cancelVoiceDictation()
        #expect(state.voiceInputService.isRecording == false)
    }

    // MARK: - 4. Hover-to-Open Markdown Cache, Mega-Message Folding & Char-Budgeted Windowing

    @Test("InteractiveMarkdownPreviewView.parseBlocks caches 40KB markdown cleanly via bounded NSCache with compact collision-safe keys")
    func testMarkdownParseBlocksBoundedNSCache() {
        InteractiveMarkdownPreviewView.resetParseBlockCacheForTesting()

        let megaMarkdown = Self.makeMegaMarkdown(targetChars: 40_364)
        #expect(megaMarkdown.count == 40_364)

        let shortKey = InteractiveMarkdownPreviewView.parseBlockCacheKey(for: "# Short heading\n- item 1") as String
        #expect(shortKey == "# Short heading\n- item 1")

        let longKey = InteractiveMarkdownPreviewView.parseBlockCacheKey(for: megaMarkdown) as String
        #expect(longKey.hasPrefix("len:"))
        #expect(longKey.count < 160, "Long markdown cache key must stay compact (got \(longKey.count) chars)")

        // Two long strings sharing exact length, prefix, and suffix but differing in the middle must not collide.
        var mutatedChars = Array(megaMarkdown)
        let midIdx = mutatedChars.count / 2
        mutatedChars[midIdx] = (mutatedChars[midIdx] == "X") ? "Y" : "X"
        let mutatedMarkdown = String(mutatedChars)
        #expect(mutatedMarkdown.count == megaMarkdown.count)
        let mutatedKey = InteractiveMarkdownPreviewView.parseBlockCacheKey(for: mutatedMarkdown) as String
        #expect(mutatedKey != longKey, "FNV-64 hash must distinguish middle-character mutations")

        // Cold parse populates NSCache; repeated parses hit O(1) cache.
        let coldBlocks = InteractiveMarkdownPreviewView.parseBlocks(from: megaMarkdown)
        #expect(!coldBlocks.isEmpty)

        let clock = ContinuousClock()
        var warmBlocks: [InteractiveMarkdownPreviewView.PreviewBlock] = []
        let warmElapsed = clock.measure {
            for _ in 0..<20 {
                warmBlocks = InteractiveMarkdownPreviewView.parseBlocks(from: megaMarkdown)
            }
        }
        let warmMs = Double(warmElapsed.components.seconds) * 1_000.0
            + Double(warmElapsed.components.attoseconds) / 1e15

        #expect(warmBlocks == coldBlocks)
        #expect(warmMs < 25.0, "20 cached 40KB parseBlocks hits took \(warmMs)ms (expected < 25ms)")

        let mutatedBlocks = InteractiveMarkdownPreviewView.parseBlocks(from: mutatedMarkdown)
        #expect(mutatedBlocks != coldBlocks)
    }

    @Test("Mega-message preview snaps cleanly to whitespace/newline boundaries and balances unclosed code fences")
    func testMegaMessagePreviewSnappingAndFenceBalancing() {
        // Short message is untouched.
        let short = "Short reply with `code`."
        #expect(AIAssistantThreadView.megaMessagePreview(for: short) == short)

        // Paragraph boundary snapping: should snap cleanly to a newline without chopping a word.
        let line = "This is a clean markdown paragraph line with enough words to test snapping.\n"
        let longProse = String(repeating: line, count: 80) // ~6,080 chars
        let prosePreview = AIAssistantThreadView.megaMessagePreview(for: longProse)
        #expect(prosePreview.count <= AIAssistantThreadView.megaMessagePreviewLength)
        #expect(prosePreview.hasSuffix("testing snapping.") || prosePreview.hasSuffix("test snapping."))
        #expect(!prosePreview.hasSuffix("```"))

        // Unclosed triple-backtick fence inside preview gets cleanly closed.
        let intro = String(repeating: "Intro summary line for analysis.\n", count: 60) // ~1,980 chars
        let codeLines = String(repeating: "let value = computeLatencyMetric(sample: 42)\n", count: 80)
        let fencedMega = "\(intro)\n```swift\n\(codeLines)```\nTrailing conclusion."
        #expect(fencedMega.count > AIAssistantThreadView.megaMessageCollapseThreshold)

        let fencedPreview = AIAssistantThreadView.megaMessagePreview(for: fencedMega)
        #expect(fencedPreview.hasSuffix("\n```"), "Unclosed code fence in preview must be auto-closed with \\n```")
        let fenceOccurrences = fencedPreview.components(separatedBy: "```").count - 1
        #expect(fenceOccurrences % 2 == 0, "Preview must have balanced triple-backtick fences (got \(fenceOccurrences))")

        let parsed = InteractiveMarkdownPreviewView.parseBlocks(from: fencedPreview)
        let hasCodeBlock = parsed.contains { block in
            if case .codeBlock(_, let lang, _) = block { return lang == "swift" }
            return false
        }
        #expect(hasCodeBlock, "Balanced preview must parse cleanly into a Swift codeBlock")

        // Balanced fences before the cut point should NOT gain an extra closing fence.
        let balancedPrefix = "```swift\nlet a = 1\n```\n" + String(repeating: "Normal paragraph text line.\n", count: 160)
        let balancedPreview = AIAssistantThreadView.megaMessagePreview(for: balancedPrefix)
        let balancedFences = balancedPreview.components(separatedBy: "```").count - 1
        #expect(balancedFences == 2, "Already balanced preview must keep exact 2 fences (got \(balancedFences))")
    }

    @Test("Character-budgeted timeline windowing bounds initial mounted chars on a 30-message 74KB thread while always keeping latest 2 messages")
    func testCharacterBudgetedTimelineWindowing() {
        let messages = Self.makeMacBookAir74KBThread()
        #expect(messages.count == 30)
        let totalChars = messages.reduce(0) { $0 + $1.content.count }
        #expect(totalChars >= 70_000)

        let window = AIAssistantThreadView.windowedTimelineMessages(
            from: messages,
            showAll: false,
            hasScrollTarget: false
        )
        #expect(window.displayed.count >= AIAssistantThreadView.eagerTimelineMinimumMessages)
        #expect(window.displayed.count <= AIAssistantThreadView.eagerTimelineWindowLimit)
        #expect(window.hiddenCount == messages.count - window.displayed.count)
        #expect(window.hiddenCount > 0, "74KB 30-message thread must fold earlier messages behind showEarlier pill")
        #expect(window.displayed.last?.id == messages.last?.id)

        let effectiveMountedChars = window.displayed.reduce(0) { partial, msg in
            partial + min(msg.content.count, AIAssistantThreadView.megaMessagePreviewLength)
        }
        #expect(
            effectiveMountedChars <= AIAssistantThreadView.eagerTimelineCharBudget,
            "Initial mounted char budget exceeded: \(effectiveMountedChars) > \(AIAssistantThreadView.eagerTimelineCharBudget)"
        )

        // Expanding all or jumping to a scroll target reveals the entire 30-message thread.
        let expanded = AIAssistantThreadView.windowedTimelineMessages(from: messages, showAll: true, hasScrollTarget: false)
        #expect(expanded.displayed.count == 30)
        #expect(expanded.hiddenCount == 0)

        let targeted = AIAssistantThreadView.windowedTimelineMessages(from: messages, showAll: false, hasScrollTarget: true)
        #expect(targeted.displayed.count == 30)
        #expect(targeted.hiddenCount == 0)

        // Even when the latest 2 messages are huge, minimum 2 messages remain visible.
        let twoMassive = [
            AIChatMessage(role: .user, content: String(repeating: "u", count: 20_000)),
            AIChatMessage(role: .assistant, content: String(repeating: "a", count: 40_364))
        ]
        let minWindow = AIAssistantThreadView.windowedTimelineMessages(from: twoMassive, showAll: false, hasScrollTarget: false)
        #expect(minWindow.displayed.count == 2)
        #expect(minWindow.hiddenCount == 0)

        // Short thread with 20 small messages still honors eagerTimelineWindowLimit (4).
        let shortMessages = (0..<20).map { i in
            AIChatMessage(role: i.isMultiple(of: 2) ? .user : .assistant, content: "Short turn \(i) message.")
        }
        let shortWindow = AIAssistantThreadView.windowedTimelineMessages(from: shortMessages, showAll: false, hasScrollTarget: false)
        #expect(shortWindow.displayed.count == AIAssistantThreadView.eagerTimelineWindowLimit)
        #expect(shortWindow.displayed.count == 4)
        #expect(shortWindow.hiddenCount == 16)
    }

    @Test("Steady Frame-0 timeline window bounds mount to <= 4 messages and 6,000 effective chars with bottom initial scroll anchor and zero post-open hydration")
    func testSteadyTimelineWindowAndNoPostOpenHydration() throws {
        let messages = Self.makeMacBookAir74KBThread()
        #expect(messages.count == 30)

        #expect(AIAssistantThreadView.eagerTimelineWindowLimit == 4)
        #expect(AIAssistantThreadView.eagerTimelineCharBudget == 6_000)
        #expect(AIAssistantThreadView.eagerTimelineMinimumMessages == 2)

        let steady = AIAssistantThreadView.windowedTimelineMessages(
            from: messages,
            showAll: false,
            hasScrollTarget: false
        )
        #expect(steady.displayed.count >= AIAssistantThreadView.eagerTimelineMinimumMessages)
        #expect(steady.displayed.count <= AIAssistantThreadView.eagerTimelineWindowLimit)
        #expect(steady.hiddenCount == messages.count - steady.displayed.count)
        #expect(steady.displayed.last?.id == messages.last?.id)

        let steadyChars = steady.displayed.reduce(0) { partial, msg in
            partial + min(msg.content.count, AIAssistantThreadView.megaMessagePreviewLength)
        }
        #expect(steadyChars <= AIAssistantThreadView.eagerTimelineCharBudget)

        let lastMega = messages.last!.content
        let preview = AIAssistantThreadView.megaMessagePreview(for: lastMega)
        #expect(preview.count <= AIAssistantThreadView.megaMessagePreviewLength + 4) // allows closing "\n```" fence

        // Explicit showAll or scroll target bypasses the 4-message cap.
        let targeted = AIAssistantThreadView.windowedTimelineMessages(
            from: messages,
            showAll: false,
            hasScrollTarget: true
        )
        #expect(targeted.displayed.count == 30)
        #expect(targeted.hiddenCount == 0)

        // Short 20-message thread mounts 4 messages (2 full Q&A exchanges) with 16 folded behind showEarlier.
        let shortMessages = (0..<20).map { i in
            AIChatMessage(role: i.isMultiple(of: 2) ? .user : .assistant, content: "Short turn \(i) message.")
        }
        let shortSteady = AIAssistantThreadView.windowedTimelineMessages(
            from: shortMessages,
            showAll: false,
            hasScrollTarget: false
        )
        #expect(shortSteady.displayed.count == 4)
        #expect(shortSteady.hiddenCount == 16)

        // Guard against re-introducing two-phase post-open hydration or conditional textSelection identity swaps.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let threadSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/AIAssistantThreadView.swift"),
            encoding: .utf8
        )
        let notesSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/QuickNoteDrawerView.swift"),
            encoding: .utf8
        )
        #expect(!threadSource.contains("isTimelineHydrated"), "Post-open hydration state must remain removed to prevent timeline jump/flash")
        #expect(!notesSource.contains("PurahConditionalTextSelectionModifier"), "Conditional textSelection identity swap must remain removed")
        #expect(threadSource.contains("defaultScrollAnchor(.bottom"), "Timeline must anchor initial scroll to bottom on Frame 0")
    }

    @Test("AIAssistantPlugin headerAttribution performs zero SecretStore reads across all providers")
    func testHeaderAttributionZeroSecretStoreReads() throws {
        let secretSpy = CountingSecretStore()
        let env = try makeIsolatedState(prefix: "header_no_secret", secretStore: secretSpy)
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }
        let state = env.state
        let plugin = AIAssistantPlugin(state: state)

        state.openAIModel = "gpt-4o-mini"
        state.anthropicModel = "claude-3-7-sonnet"
        state.ollamaModel = "llama3.2"
        state.cliModel = "o4-mini"

        secretSpy.resetReadCount()
        for provider in AIProviderKind.allCases {
            state.selectedProvider = provider
            let attr = plugin.headerAttribution()
            #expect(!attr.label.isEmpty)
            #expect(!attr.fullName.isEmpty)
        }
        #expect(secretSpy.readCount == 0, "Header pill attribution must never read SecretStore (got \(secretSpy.readCount) reads)")
    }

    @Test("AIAssistantThreadView mounts and re-opens a 30-message 74KB thread (with 40,364-char message) inside NSWindow cleanly in < 120ms and preserves Connecting… streaming turn")
    func testHoverOpenAndReopen74KBThreadBenchmark() throws {
        InteractiveMarkdownPreviewView.resetParseBlockCacheForTesting()

        let env = try makeIsolatedState(prefix: "hover_open_74kb")
        defer {
            env.defaults.removePersistentDomain(forName: env.suiteName)
            try? FileManager.default.removeItem(at: env.tempDir)
        }
        let state = env.state
        let store = env.store
        let messages = Self.makeMacBookAir74KBThread()

        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].messages = messages
        }

        let size = CGSize(width: 394, height: 420)
        let appearance = try #require(NSAppearance(named: .darkAqua))

        func measureWindowMount() -> (elapsedMs: Double, fitting: CGSize) {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance

            let rootView = AIAssistantThreadView(
                role: AIRolePreset.from(action: .ask),
                state: state,
                store: store,
                cardWidth: size.width,
                cardHeight: size.height,
                initialComposerExpanded: false
            )
            .environment(\.colorScheme, .dark)
            .environment(\.purahContextMenuEnabled, false)
            .frame(width: size.width, height: size.height)

            let clock = ContinuousClock()
            var fitting = CGSize.zero
            let elapsed = clock.measure {
                let hosting = NSHostingView(rootView: rootView)
                hosting.frame = NSRect(origin: .zero, size: size)
                hosting.appearance = appearance
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
                fitting = hosting.fittingSize
            }
            window.contentView = nil
            window.close()

            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1e15
            return (ms, fitting)
        }

        // First open (cold markdown cache, steady 4-message / 6,000-char window)
        let initial = measureWindowMount()
        #expect(initial.fitting.width.isFinite && initial.fitting.height.isFinite)
        #expect(initial.fitting.width <= size.width + 1.0, "Horizontal overflow on 74KB thread: \(initial.fitting.width)")
        #expect(initial.elapsedMs < 250.0, "Initial hover-open of 74KB thread took \(initial.elapsedMs)ms (expected < 250ms)")

        // Second open (warm NSCache — simulates hover-close then hover-reopen Frame 0)
        let reopen = measureWindowMount()
        #expect(reopen.fitting.width <= size.width + 1.0)
        #expect(reopen.elapsedMs < 120.0, "Frame-0 reopen of 74KB thread took \(reopen.elapsedMs)ms (expected < 120ms)")

        // Re-entry during active "Connecting…" streaming turn keeps latest user + streaming placeholder in steady window.
        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].messages.append(AIChatMessage(role: .user, content: "Follow-up streaming prompt"))
            state.sessions[sIdx].messages.append(AIChatMessage(role: .assistant, content: ""))
        }
        state.isStreaming = true
        state.liveStatusText = "Connecting…"
        let streamingWindow = AIAssistantThreadView.windowedTimelineMessages(
            from: state.activeSession?.messages ?? [],
            showAll: false,
            hasScrollTarget: false
        )
        #expect(streamingWindow.displayed.count >= AIAssistantThreadView.eagerTimelineMinimumMessages)
        #expect(streamingWindow.displayed.count <= AIAssistantThreadView.eagerTimelineWindowLimit)
        #expect(streamingWindow.displayed.dropLast().last?.role == .user)
        #expect(streamingWindow.displayed.last?.role == .assistant)
        let streamingReopen = measureWindowMount()
        #expect(streamingReopen.fitting.width <= size.width + 1.0)
        #expect(streamingReopen.elapsedMs < 120.0, "Streaming Connecting… reopen took \(streamingReopen.elapsedMs)ms (expected < 120ms)")
        state.isStreaming = false
        state.liveStatusText = nil
    }

    private static func makeMegaMarkdown(targetChars: Int) -> String {
        let chunk = """
        ### Performance Diagnostic Section

        - **MainActor** block parsing should hit `NSCache` in O(1) on drawer reopen.
        - 中文与英文混排的 **加粗内容** 与 `inlineCode` 渲染测试。

        ```swift
        func renderPreview(_ input: String) -> Int {
            return input.utf8.count
        }
        ```

        | Metric | Cold | Warm |
        | --- | --- | --- |
        | Parse | 42ms | 0.05ms |

        """
        var result = ""
        result.reserveCapacity(targetChars + chunk.count)
        while result.count < targetChars {
            result.append(chunk)
        }
        if result.count > targetChars {
            let cut = result.index(result.startIndex, offsetBy: targetChars)
            result = String(result[..<cut])
        }
        return result
    }

    private static func makeMacBookAir74KBThread() -> [AIChatMessage] {
        var messages: [AIChatMessage] = []
        messages.reserveCapacity(30)

        // 28 earlier turns (~1,200 chars each = ~33,600 chars)
        let fillerUser = String(repeating: "Review the latency breakdown and summarize next steps. ", count: 14) // ~770 chars
        let fillerAssistant = """
        ### Summary Notes

        1. Keep the timeline eager `VStack` so `.move(edge:)` slide-ins always materialize rows.
        2. Bound initial mounted characters via `eagerTimelineCharBudget` and fold mega-messages cleanly.
        3. Reuse parsed Markdown blocks across drawer close/open via bounded `NSCache`.

        """ + String(repeating: "Additional technical context and benchmark observations for the ambient edge-rail drawer. ", count: 14)

        for i in 0..<28 {
            if i.isMultiple(of: 2) {
                messages.append(AIChatMessage(role: .user, content: "Turn \(i + 1): \(fillerUser)"))
            } else {
                messages.append(AIChatMessage(role: .assistant, content: "Turn \(i + 1)\n\(fillerAssistant)", resolvedModel: "gpt-4o"))
            }
        }

        // Turn 29 (user) + Turn 30 (40,364-char mega assistant reply) -> total ~74,760 chars across 30 messages.
        messages.append(AIChatMessage(role: .user, content: "Provide the complete detailed architecture audit and code trace."))
        messages.append(
            AIChatMessage(
                role: .assistant,
                content: makeMegaMarkdown(targetChars: 40_364),
                resolvedModel: "gpt-4o"
            )
        )
        return messages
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
}
