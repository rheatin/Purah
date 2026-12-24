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
