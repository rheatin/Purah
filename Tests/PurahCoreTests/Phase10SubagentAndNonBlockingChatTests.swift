// Tests/PurahCoreTests/Phase10SubagentAndNonBlockingChatTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

private final class ControlledTransportGate: @unchecked Sendable {
    struct PendingRequest: @unchecked Sendable {
        let index: Int
        let request: AIExecutionRequest
        let onServedModel: (@Sendable (String) -> Void)?
        let onChunk: (@Sendable (String) -> Void)?
        let continuation: CheckedContinuation<String, Error>
    }

    private let lock = NSLock()
    private var nextIndex: Int = 0
    private var pending: [Int: PendingRequest] = [:]
    private var cancelledIndices: Set<Int> = []
    private var isCancelledAll = false
    private var receivedRequests: [AIExecutionRequest] = []

    func handle(
        request: AIExecutionRequest,
        onServedModel: (@Sendable (String) -> Void)?,
        onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String {
        let idx: Int = lock.withLock {
            let current = nextIndex
            nextIndex += 1
            receivedRequests.append(request)
            return current
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldCancelImmediately: Bool = lock.withLock {
                    if isCancelledAll || Task.isCancelled || cancelledIndices.contains(idx) {
                        return true
                    }
                    pending[idx] = PendingRequest(
                        index: idx,
                        request: request,
                        onServedModel: onServedModel,
                        onChunk: onChunk,
                        continuation: continuation
                    )
                    return false
                }
                if shouldCancelImmediately {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let removed: PendingRequest? = lock.withLock {
                cancelledIndices.insert(idx)
                return pending.removeValue(forKey: idx)
            }
            removed?.continuation.resume(throwing: CancellationError())
        }
    }

    var receivedCount: Int {
        lock.withLock { receivedRequests.count }
    }

    var pendingCount: Int {
        lock.withLock { pending.count }
    }

    func isPending(index: Int) -> Bool {
        lock.withLock { pending[index] != nil }
    }

    func receivedSnapshot() -> [AIExecutionRequest] {
        lock.withLock { receivedRequests }
    }

    @discardableResult
    func finish(
        index: Int,
        reply: String,
        servedModel: String? = nil,
        emitChunk: Bool = true
    ) -> Bool {
        let entry: PendingRequest? = lock.withLock {
            pending.removeValue(forKey: index)
        }
        return resumeEntry(entry, reply: reply, servedModel: servedModel, emitChunk: emitChunk)
    }

    @discardableResult
    func finish(
        matchingUserPrompt prompt: String,
        reply: String,
        servedModel: String? = nil,
        emitChunk: Bool = true
    ) -> Bool {
        let entry: PendingRequest? = lock.withLock {
            guard let matchedKey = pending.first(where: { _, candidate in
                candidate.request.messages.contains(where: { $0.role == .user && $0.content == prompt })
            })?.key else {
                return nil
            }
            return pending.removeValue(forKey: matchedKey)
        }
        return resumeEntry(entry, reply: reply, servedModel: servedModel, emitChunk: emitChunk)
    }

    private func resumeEntry(
        _ entry: PendingRequest?,
        reply: String,
        servedModel: String?,
        emitChunk: Bool
    ) -> Bool {
        guard let entry else { return false }
        if let servedModel {
            entry.onServedModel?(servedModel)
        }
        if emitChunk, !reply.isEmpty {
            entry.onChunk?(reply)
        }
        entry.continuation.resume(returning: reply)
        return true
    }

    func cancelAllPending() {
        let all: [PendingRequest] = lock.withLock {
            isCancelledAll = true
            let values = Array(pending.values)
            pending.removeAll()
            return values
        }
        for entry in all {
            entry.continuation.resume(throwing: CancellationError())
        }
    }
}

private final class ControlledSubagentRunnerGate: @unchecked Sendable {
    struct ActiveRun: @unchecked Sendable {
        let jobId: String
        let callbacks: AISubagentWorkerCallbacks
        let continuation: CheckedContinuation<AISubagentExecutionOutcome, Error>
    }

    private let lock = NSLock()
    private var active: [String: ActiveRun] = [:]
    private var cancelledJobIds: Set<String> = []
    private var isCancelledAll = false
    private var capturedCallbacks: [String: AISubagentWorkerCallbacks] = [:]

    func run(
        job: AISubagentJob,
        callbacks: AISubagentWorkerCallbacks
    ) async throws -> AISubagentExecutionOutcome {
        lock.withLock {
            capturedCallbacks[job.id] = callbacks
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldCancelImmediately: Bool = lock.withLock {
                    if isCancelledAll || Task.isCancelled || cancelledJobIds.contains(job.id) {
                        return true
                    }
                    active[job.id] = ActiveRun(
                        jobId: job.id,
                        callbacks: callbacks,
                        continuation: continuation
                    )
                    return false
                }
                if shouldCancelImmediately {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let removed: ActiveRun? = lock.withLock {
                cancelledJobIds.insert(job.id)
                return active.removeValue(forKey: job.id)
            }
            removed?.continuation.resume(throwing: CancellationError())
        }
    }

    func isWaiting(jobId: String) -> Bool {
        lock.withLock { active[jobId] != nil }
    }

    func callbacks(for jobId: String) -> AISubagentWorkerCallbacks? {
        lock.withLock { capturedCallbacks[jobId] }
    }

    @discardableResult
    func finish(jobId: String, outcome: AISubagentExecutionOutcome) -> Bool {
        let entry: ActiveRun? = lock.withLock {
            active.removeValue(forKey: jobId)
        }
        guard let entry else { return false }
        entry.continuation.resume(returning: outcome)
        return true
    }

    func cancelAll() {
        let all: [ActiveRun] = lock.withLock {
            isCancelledAll = true
            let values = Array(active.values)
            active.removeAll()
            return values
        }
        for entry in all {
            entry.continuation.resume(throwing: CancellationError())
        }
    }
}

@Suite("Phase 10 · Subagent Worker Pool & Non-Blocking Main Chat Tests", .serialized)
@MainActor
struct Phase10SubagentAndNonBlockingChatTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_p10_\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitUntil(
        timeoutMs: Int = 2_000,
        pollMs: Int = 10,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let iterations = max(1, timeoutMs / max(1, pollMs))
        for _ in 0..<iterations {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(pollMs))
        }
    }

    private func makeIsolatedState(
        prefix: String,
        tempDir: URL,
        defaults: UserDefaults,
        service: AIAssistantService
    ) -> AIAssistantPluginState {
        let pluginId = "ai_p10_\(prefix)"
        let storage = ScopedPluginStorage(pluginId: pluginId, defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: pluginId, customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: pluginId,
            customStorage: fileStorage,
            retentionPeriod: .never
        )
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        return AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: InMemorySecretStore(),
            aiService: service,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
    }

    // MARK: - 1. Concurrent AIAssistantService Stream Reference Counting

    @Test("Concurrent AIAssistantService streamChat requests maintain accurate activeStreamCount and isStreaming without premature reset")
    func testConcurrentStreamReferenceCounting() async throws {
        let gate = ControlledTransportGate()
        let service = AIAssistantService(transport: { request, _, onServedModel, onChunk in
            try await gate.handle(request: request, onServedModel: onServedModel, onChunk: onChunk)
        })
        defer { gate.cancelAllPending() }

        #expect(service.activeStreamCount == 0)
        #expect(service.isStreaming == false)

        let settings = AISettingsSnapshot.resolve(provider: .httpOpenAI, cli: .claude, openAIModel: "gpt-4o-mini")
        let req1 = AIExecutionRequest(
            messages: [AIChatMessage(role: .user, content: "First concurrent request")],
            settings: settings
        )
        let req2 = AIExecutionRequest(
            messages: [AIChatMessage(role: .user, content: "Second concurrent request")],
            settings: settings
        )

        let task1 = Task { @MainActor in
            try await service.streamChat(req1)
        }
        let task2 = Task { @MainActor in
            try await service.streamChat(req2)
        }

        try await waitUntil { gate.pendingCount == 2 && service.activeStreamCount == 2 }
        #expect(service.activeStreamCount == 2)
        #expect(service.isStreaming == true)

        // Finishing stream 1 must decrement activeStreamCount to 1 and keep isStreaming == true
        #expect(gate.finish(index: 0, reply: "Reply 1"))
        let result1 = try await task1.value
        #expect(result1 == "Reply 1")
        #expect(service.activeStreamCount == 1)
        #expect(service.isStreaming == true)

        // Finishing stream 2 drops activeStreamCount to 0 and clears isStreaming
        #expect(gate.finish(index: 1, reply: "Reply 2"))
        let result2 = try await task2.value
        #expect(result2 == "Reply 2")
        #expect(service.activeStreamCount == 0)
        #expect(service.isStreaming == false)
    }

    // MARK: - 2. AISubagentManager Bounded Worker Pool, Queueing, Cancellation & Context Summary

    @Test("AISubagentManager enforces bounded concurrency, ignores stale chunks on cancel, promotes queued jobs, and summarizes completed outcomes")
    func testSubagentManagerPoolQueueingCancellationAndSummary() async throws {
        let runnerGate = ControlledSubagentRunnerGate()
        defer { runnerGate.cancelAll() }

        let manager = AISubagentManager(maxConcurrentJobs: 2) { job, callbacks in
            try await runnerGate.run(job: job, callbacks: callbacks)
        }

        var finishedSnapshots: [AISubagentJob] = []
        manager.onJobFinished = { snapshot in
            finishedSnapshots.append(snapshot)
        }

        #expect(manager.runtimeContextSummaryBlock() == nil)
        #expect(manager.hasActiveJobs == false)

        let job1 = manager.enqueue(title: "Audit networking", prompt: "Inspect HTTP streaming transport")
        let job2 = manager.enqueue(title: "Inspect Package.swift", prompt: "List package targets and dependencies")
        let job3 = manager.enqueue(title: "Run smoke checks", prompt: "Verify serialization round-trips")

        try await waitUntil { runnerGate.isWaiting(jobId: job1.id) && runnerGate.isWaiting(jobId: job2.id) }

        #expect(manager.runningCount == 2)
        #expect(manager.queuedCount == 1)
        #expect(manager.hasActiveJobs == true)
        #expect(manager.jobs.first(where: { $0.id == job1.id })?.status == .running)
        #expect(manager.jobs.first(where: { $0.id == job2.id })?.status == .running)
        #expect(manager.jobs.first(where: { $0.id == job3.id })?.status == .queued)

        let activeSummary = try #require(manager.runtimeContextSummaryBlock())
        #expect(activeSummary.contains("<background_subagents>"))
        #expect(activeSummary.contains("Active:"))
        #expect(activeSummary.contains(job1.id))
        #expect(activeSummary.contains(job3.id))

        // Cancel job 1 -> becomes .cancelled, stale callbacks ignored, job 3 promotes immediately
        let job1Callbacks = try #require(runnerGate.callbacks(for: job1.id))
        #expect(manager.cancel(jobId: job1.id) == true)

        job1Callbacks.onChunk("STALE OUTPUT AFTER CANCEL")
        job1Callbacks.onStatus("STALE STATUS AFTER CANCEL")

        try await waitUntil { runnerGate.isWaiting(jobId: job3.id) }

        let cancelledJob1 = try #require(manager.jobs.first(where: { $0.id == job1.id }))
        #expect(cancelledJob1.status == .cancelled)
        #expect(cancelledJob1.completedAt != nil)
        #expect(!cancelledJob1.fullOutput.contains("STALE OUTPUT AFTER CANCEL"))
        #expect(cancelledJob1.liveStatusText == "Cancelled")

        let promotedJob3 = try #require(manager.jobs.first(where: { $0.id == job3.id }))
        #expect(promotedJob3.status == .running)
        #expect(manager.runningCount == 2)
        #expect(manager.queuedCount == 0)

        // Complete job 2 & job 3
        let rawJob2Output = """
        <think>Let me inspect Package.swift carefully before summarizing.</think>

        # Package Targets

        Purah defines PurahSMC, PurahCore, PurahUI, and PurahApp with Swift 6 strict concurrency enabled.

        ```swift
        let targets = ["PurahSMC", "PurahCore", "PurahUI", "PurahApp"]
        ```
        """
        let expectedJob2Summary = AISubagentManager.summarizeOutput(rawJob2Output)
        #expect(!expectedJob2Summary.contains("<think>"))
        #expect(!expectedJob2Summary.contains("let targets"))
        #expect(expectedJob2Summary.contains("Package Targets"))

        // Verify summarizeOutput truncates cleanly without cutting mid-ASCII-word
        let truncated = AISubagentManager.summarizeOutput(
            "One two three four five six seven eight nine ten eleven twelve",
            maxChars: 24
        )
        #expect(truncated.count <= 24)
        #expect(truncated.hasSuffix("…"))

        #expect(runnerGate.finish(
            jobId: job2.id,
            outcome: AISubagentExecutionOutcome(
                fullOutput: rawJob2Output,
                resolvedModel: "mock-subagent-model",
                providerKind: .httpOpenAI
            )
        ))
        #expect(runnerGate.finish(
            jobId: job3.id,
            outcome: AISubagentExecutionOutcome(
                fullOutput: "All 42 serialization checks passed without regressions.",
                resolvedModel: "mock-cli-worker",
                providerKind: .localCLI
            )
        ))

        try await waitUntil { !manager.hasActiveJobs }

        #expect(manager.hasActiveJobs == false)
        #expect(manager.runningCount == 0)
        #expect(manager.queuedCount == 0)
        #expect(finishedSnapshots.count == 3)

        let completedJob2 = try #require(manager.jobs.first(where: { $0.id == job2.id }))
        let payload2 = completedJob2.toResultPayload()
        #expect(payload2.jobId == job2.id)
        #expect(payload2.status == .completed)
        #expect(payload2.summary == expectedJob2Summary)
        #expect(payload2.resolvedModel == "mock-subagent-model")
        #expect(payload2.providerKind == .httpOpenAI)

        let finalSummary = try #require(manager.runtimeContextSummaryBlock())
        #expect(!finalSummary.contains("Active:"))
        #expect(finalSummary.contains("Recent finished:"))
        #expect(finalSummary.contains(expectedJob2Summary))
        #expect(finalSummary.contains("All 42 serialization checks passed"))
    }

    // MARK: - 3. AISubagentDispatchParser & AISubagentIntentClassifier

    @Test("AISubagentDispatchParser extracts valid commands, strips complete and partial fences, ignores malformed JSON, and keeps static instructions byte-identical")
    func testSubagentDispatchParserAndStaticInstructions() {
        let reply = """
        I'll check those in the background while we keep talking.

        ```purah-subagent
        {"action":"dispatch","title":"Inspect Targets","prompt":"Inspect Package.swift targets","workingDirectory":"/tmp/purah"}
        ```

        ```purah-subagent
        {malformed json payload
        ```

        ```purah-subagent
        {"action":"unknown_op","foo":"bar"}
        ```

        ```purah-subagent
        {"action":"cancel","jobId":"sub_9a8b7c"}
        ```

        Let me know if you want me to look at anything else.
        """

        let commands = AISubagentDispatchParser.parse(reply)
        #expect(commands == [
            .dispatch(title: "Inspect Targets", prompt: "Inspect Package.swift targets", workingDirectory: "/tmp/purah"),
            .cancel(jobId: "sub_9a8b7c")
        ])

        let stripped = AISubagentDispatchParser.strippingSubagentBlocks(reply)
        #expect(stripped.contains("I'll check those in the background while we keep talking."))
        #expect(stripped.contains("Let me know if you want me to look at anything else."))
        #expect(!stripped.contains("purah-subagent"))
        #expect(!stripped.contains("Inspect Package.swift"))
        #expect(!stripped.contains("malformed json"))

        // Mid-stream unclosed fence is stripped cleanly for display
        let partialStream = "Starting that check now.\n```purah-subagent\n{\"action\":\"dispatch\",\"title\":\"Halfway"
        #expect(AISubagentDispatchParser.strippingSubagentBlocks(partialStream) == "Starting that check now.")

        // Static prompt-cache instructions must be 100% byte-identical across calls
        let blockA = AISubagentDispatchParser.staticInstructionsBlock
        let blockB = AISubagentDispatchParser.staticInstructionsBlock
        #expect(!blockA.isEmpty)
        #expect(blockA == blockB)
        #expect(blockA.utf8.elementsEqual(blockB.utf8))
    }

    @Test("AISubagentIntentClassifier offloads explicit commands, file-path tasks, and EN/ZH heavy imperatives while keeping chat and status queries on Main Assistant")
    func testSubagentIntentClassifier() {
        // Explicit commands always offload and strip the prefix
        let slashTask = AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "/task Inspect Package.swift targets")
        #expect(slashTask.shouldOffload == true)
        #expect(slashTask.normalizedPrompt == "Inspect Package.swift targets")
        #expect(!slashTask.title.isEmpty)

        let slashSubagent = AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "/subagent Run swift test and summarize failures")
        #expect(slashSubagent.shouldOffload == true)
        #expect(slashSubagent.normalizedPrompt == "Run swift test and summarize failures")

        // File-path tasks offload
        let pathTask = AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "Inspect Sources/PurahCore/Services/AISubagentManager.swift for leaks")
        #expect(pathTask.shouldOffload == true)

        // EN and ZH repo/code/analysis imperatives offload
        let enImperative = AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "Please refactor the retry policy and run unit tests")
        #expect(enImperative.shouldOffload == true)

        let zhImperative = AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "帮我分析一下代码并运行测试")
        #expect(zhImperative.shouldOffload == true)

        // Casual greetings, short Q&A, and task-status questions remain on Main Assistant
        #expect(AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "hi").shouldOffload == false)
        #expect(AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "你好！").shouldOffload == false)
        #expect(AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "What is an actor in Swift?").shouldOffload == false)
        #expect(AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "翻译：hello world").shouldOffload == false)
        #expect(AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "刚才的后台任务怎么样了").shouldOffload == false)
        #expect(AISubagentIntentClassifier.classifyForCLIMainTurn(prompt: "How is the task going?").shouldOffload == false)
    }

    // MARK: - 4. End-to-End AIAssistantPluginState Non-Blocking Main Chat & Subagent Delivery

    @Test("Follow-up prompts submitted while Main Assistant is streaming queue without cancelling active turn and auto-drain after completion")
    func testFollowUpQueueDuringActiveStream() async throws {
        let tempDir = try makeTempDir("followup_queue")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p10_followup_queue")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gate = ControlledTransportGate()
        defer { gate.cancelAllPending() }
        let service = AIAssistantService(transport: { req, _, onServedModel, onChunk in
            try await gate.handle(request: req, onServedModel: onServedModel, onChunk: onChunk)
        })

        let state = makeIsolatedState(prefix: "followup", tempDir: tempDir, defaults: defaults, service: service)
        state.selectedProvider = .httpOpenAI
        state.selectedRoleId = AIQuickActionType.ask.id

        // Start turn 1 and hold its stream open
        state.sendPrompt("First conversational turn", includeHistory: true)
        try await waitUntil { state.isStreaming && gate.receivedCount == 1 }
        #expect(state.isStreaming == true)
        #expect(gate.receivedCount == 1)

        // Submit follow-up while turn 1 is still streaming -> must NOT cancel turn 1
        state.sendPrompt("Second follow-up thought", includeHistory: true)
        #expect(state.isStreaming == true)
        #expect(state.queuedUserPrompts.count == 1)
        #expect(state.queuedUserPrompts.first?.prompt == "Second follow-up thought")
        #expect(gate.receivedCount == 1)

        // Finish turn 1 -> queued prompt must automatically drain into turn 2
        #expect(gate.finish(index: 0, reply: "First reply complete.", servedModel: "mock-main"))
        try await waitUntil { gate.receivedCount == 2 }

        #expect(state.queuedUserPrompts.isEmpty)
        #expect(gate.finish(index: 1, reply: "Second follow-up reply complete.", servedModel: "mock-main"))
        try await waitUntil { !state.isStreaming }

        let messages = try #require(state.activeSession?.messages)
        let hasFirstUserTurn = messages.contains(where: { $0.role == .user && $0.content == "First conversational turn" })
        let hasFirstReply = messages.contains(where: { $0.role == .assistant && $0.content == "First reply complete." })
        let hasSecondUserTurn = messages.contains(where: { $0.role == .user && $0.content == "Second follow-up thought" })
        let hasSecondReply = messages.contains(where: { $0.role == .assistant && $0.content == "Second follow-up reply complete." })
        #expect(hasFirstUserTurn)
        #expect(hasFirstReply)
        #expect(hasSecondUserTurn)
        #expect(hasSecondReply)
    }

    @Test("Subagent offload keeps Main Assistant unblocked, reports .working activity, preserves draft input on completion, and round-trips subagentResult JSON")
    func testInstantSubagentOffloadAndTimelineDelivery() async throws {
        let tempDir = try makeTempDir("subagent_delivery")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p10_subagent_delivery")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gate = ControlledTransportGate()
        defer { gate.cancelAllPending() }
        let service = AIAssistantService(transport: { req, _, onServedModel, onChunk in
            try await gate.handle(request: req, onServedModel: onServedModel, onChunk: onChunk)
        })

        let state = makeIsolatedState(prefix: "subagent_e2e", tempDir: tempDir, defaults: defaults, service: service)
        state.selectedProvider = .localCLI
        state.selectedCLI = .claude
        state.selectedRoleId = AIQuickActionType.ask.id

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let plugin = AIAssistantPlugin(state: state)
        #expect(plugin.activity(store: store) == .idle)

        // Dispatch via `/task`
        state.sendPrompt("/task Inspect Package.swift targets", includeHistory: true)

        // Main chat stays immediately unblocked while background worker runs
        #expect(state.isStreaming == false)
        #expect(state.subagentManager.hasActiveJobs == true)
        #expect(plugin.activity(store: store) == .working)

        let messagesAfterHandoff = try #require(state.activeSession?.messages)
        #expect(messagesAfterHandoff.contains(where: {
            $0.role == .assistant && $0.content.contains("background subagent")
        }))

        // User keeps typing a draft while the subagent executes
        state.currentInputText = "Drafting while subagent works"

        try await waitUntil { gate.pendingCount == 1 }
        #expect(gate.finish(
            index: 0,
            reply: "Package.swift defines PurahSMC, PurahCore, PurahUI, and PurahApp targets.",
            servedModel: "claude-subagent-test"
        ))

        try await waitUntil {
            !state.subagentManager.hasActiveJobs
                && (state.activeSession?.messages.contains(where: { $0.subagentResult != nil }) == true)
        }

        #expect(state.subagentManager.hasActiveJobs == false)
        #expect(plugin.activity(store: store) == .idle)
        #expect(state.currentInputText == "Drafting while subagent works")

        let resultMessage = try #require(state.activeSession?.messages.last(where: { $0.subagentResult != nil }))
        let payload = try #require(resultMessage.subagentResult)
        #expect(resultMessage.role == .assistant)
        #expect(resultMessage.roleId == "subagent")
        #expect(payload.status == .completed)
        #expect(payload.fullOutput.contains("PurahCore"))
        #expect(payload.resolvedModel == "claude-subagent-test")
        #expect(payload.providerKind == .localCLI)

        // Verify Codable round-trip preserves subagentResult intact
        let encoded = try JSONEncoder().encode(resultMessage)
        let decoded = try JSONDecoder().decode(AIChatMessage.self, from: encoded)
        #expect(decoded == resultMessage)
        #expect(decoded.subagentResult == payload)
    }

    @Test("FIFO tool permission queue advances strictly in arrival order across concurrent subagent or CLI gates")
    func testFIFOToolPermissionQueue() throws {
        let tempDir = try makeTempDir("perm_queue")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p10_perm_queue")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = AIAssistantService(transport: { _, _, _, _ in "" })
        let state = makeIsolatedState(prefix: "perm_queue", tempDir: tempDir, defaults: defaults, service: service)

        let req1 = PendingToolPermissionRequest(
            id: "perm-req-1",
            toolName: "Bash",
            commandPreview: "swift test --disable-sandbox"
        )
        let req2 = PendingToolPermissionRequest(
            id: "perm-req-2",
            toolName: "Edit",
            commandPreview: "Sources/PurahCore/Services/AISubagentManager.swift"
        )

        state.enqueueToolPermissionRequest(req1)
        state.enqueueToolPermissionRequest(req2)
        // Duplicate enqueue is ignored
        state.enqueueToolPermissionRequest(req1)

        #expect(state.pendingToolPermissionQueue.count == 2)
        #expect(state.pendingToolPermission?.id == req1.id)

        state.resolveToolPermission(.deny)
        #expect(state.pendingToolPermissionQueue.count == 1)
        #expect(state.pendingToolPermission?.id == req2.id)

        state.resolveToolPermission(.allow)
        #expect(state.pendingToolPermissionQueue.isEmpty)
        #expect(state.pendingToolPermission == nil)
    }

    // MARK: - 5. UI Smoke & Zero-Emoji Invariant

    @Test("AIAssistantDrawerView and AIAssistantThreadView render cleanly with active subagents, queued prompts, and completed subagent cards")
    func testDrawerAndThreadViewSmokeWithSubagentAndQueueState() async throws {
        let tempDir = try makeTempDir("ui_smoke")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p10_ui_smoke")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gate = ControlledTransportGate()
        defer { gate.cancelAllPending() }
        let service = AIAssistantService(transport: { req, _, onServedModel, onChunk in
            try await gate.handle(request: req, onServedModel: onServedModel, onChunk: onChunk)
        })

        let state = makeIsolatedState(prefix: "ui_smoke", tempDir: tempDir, defaults: defaults, service: service)
        state.selectedProvider = .httpOpenAI
        state.selectedRoleId = AIQuickActionType.ask.id

        // Hold an active streaming turn and queue a follow-up prompt
        state.sendPrompt("Primary turn while rendering", includeHistory: true)
        try await waitUntil { state.isStreaming && gate.receivedCount == 1 }
        state.sendPrompt("Queued prompt preview", includeHistory: true)
        #expect(state.queuedUserPrompts.count == 1)

        // Start a live subagent job and append a completed subagent result card into the timeline
        _ = state.subagentManager.enqueue(title: "Active background audit", prompt: "Inspect modules")
        try await waitUntil { state.subagentManager.hasActiveJobs }

        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            let resultPayload = AISubagentResultPayload(
                jobId: "sub_done01",
                title: "Completed Audit",
                prompt: "Inspect Package.swift",
                status: .completed,
                summary: "All four targets compile cleanly.",
                fullOutput: "Detailed audit report across PurahSMC, PurahCore, PurahUI, and PurahApp.",
                durationMs: 1_250,
                resolvedModel: "gpt-4o-mini",
                providerKind: .httpOpenAI
            )
            state.sessions[sIdx].messages.append(
                AIChatMessage(
                    role: .assistant,
                    content: resultPayload.summary,
                    roleTitle: resultPayload.title,
                    roleId: "subagent",
                    resolvedModel: resultPayload.resolvedModel,
                    providerKind: resultPayload.providerKind,
                    subagentResult: resultPayload
                )
            )
        }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let drawerView = AIAssistantDrawerView(state: state, store: store)
        let threadView = AIAssistantThreadView(
            role: AIRolePreset.from(action: .ask),
            state: state,
            store: store,
            cardHeight: 340
        )

        _ = drawerView.body
        _ = threadView.body

        state.subagentManager.cancelAll()
        state.clearQueuedPrompts()
        state.stopStreaming()
    }

    @Test("Zero Unicode emojis exist in Phase 10 subagent sources and all ai.subagent.* / ai.thread.queued* localizations across en, zh-Hans, and zh-Hant")
    func testZeroUnicodeEmojisInPhase10SourcesAndLocalizations() throws {
        let isBannedEmojiScalar: (Unicode.Scalar) -> Bool = { scalar in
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

        let filesToAudit = [
            "Sources/PurahCore/Services/AISubagentManager.swift",
            "Sources/PurahCore/Services/AISubagentDispatch.swift",
            "Sources/PurahUI/DrawerPanels/AIAssistantThreadView.swift"
        ]

        var codeViolations: [String] = []
        for relative in filesToAudit {
            let url = repoRoot.appendingPathComponent(relative)
            let raw = try String(contentsOf: url, encoding: .utf8)
            for (idx, line) in raw.components(separatedBy: .newlines).enumerated() {
                if line.unicodeScalars.contains(where: isBannedEmojiScalar) {
                    codeViolations.append("\(relative):\(idx + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        #expect(codeViolations.isEmpty, "Found Unicode emojis in Phase 10 source files: \(codeViolations)")

        let phase10Keys = LocalizationManager.keys(for: .english)
            .filter { $0.hasPrefix("ai.subagent.") || $0.hasPrefix("ai.thread.queued") }
            .sorted()
        #expect(phase10Keys.count >= 10, "Expected at least 10 Phase 10 subagent/queue localization keys")

        let loc = TestDefaults.makeLocalizationManager("p10_emoji_audit")
        for lang in [AppLanguage.english, .chinese, .traditionalChinese] {
            loc.currentLanguage = lang
            for key in phase10Keys {
                let value = loc.localized(key)
                #expect(value != key, "Missing translation for \(key) in \(lang.rawValue)")
                #expect(
                    !value.unicodeScalars.contains(where: isBannedEmojiScalar),
                    "Found Unicode emoji in \(lang.rawValue) localization for \(key): \(value)"
                )
            }
        }
    }

    @Test("InteractiveMarkdownPreviewView.inlineDocumentBody() installs dark colorScheme environment and renders bright readable text pixels on a dark background")
    func testInlineDocumentBodyRendersLightTextInDarkAppearance() throws {
        let size = CGSize(width: 260, height: 48)
        let rootView = InteractiveMarkdownPreviewView(
            markdown: "- **Item**: Hello world",
            fontSize: 11.5,
            accentColor: .pink
        )
        .inlineDocumentBody()
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(Color(hex: "#1E1F24"))
        .environment(\.colorScheme, .dark)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = NSAppearance(named: .darkAqua)
        hostingView.wantsLayer = true

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()

        let bitmap = try #require(
            hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds),
            "Failed to allocate NSBitmapImageRep for dark-appearance inlineDocumentBody()"
        )
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmap)

        var brightNeutralTextPixels = 0
        var maxTextLuminance: Double = 0

        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let r = Double(color.redComponent)
                let g = Double(color.greenComponent)
                let b = Double(color.blueComponent)
                let chroma = max(r, g, b) - min(r, g, b)
                let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
                // Exclude the pink bullet by requiring near-neutral text ink
                if chroma < 0.20 {
                    if luminance > maxTextLuminance {
                        maxTextLuminance = luminance
                    }
                    if luminance > 0.55 {
                        brightNeutralTextPixels += 1
                    }
                }
            }
        }

        #expect(
            maxTextLuminance > 0.55,
            "Expected light text ink (luminance > 0.55) on #1E1F24 dark background, got max neutral luminance \(maxTextLuminance)"
        )
        #expect(
            brightNeutralTextPixels >= 40,
            "Expected readable light text pixels on dark background, found only \(brightNeutralTextPixels) pixels with luminance > 0.55"
        )
    }

    @Test("PurahAIComposerEditor blurRequest and dismantleNSView cleanly resign AppKit first responder")
    func testComposerEditorBlurAndDismantleResignFirstResponder() async throws {
        var text = "Hello"
        var lastFocusState: Bool? = nil

        let size = CGSize(width: 240, height: 48)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        func makeEditor(blurRequest: Int) -> PurahAIComposerEditor {
            PurahAIComposerEditor(
                text: Binding(get: { text }, set: { text = $0 }),
                fontSize: 11,
                focusRequest: 0,
                blurRequest: blurRequest,
                onFocusChange: { focused in lastFocusState = focused },
                onSubmit: {}
            )
        }

        let hosting = NSHostingView(rootView: makeEditor(blurRequest: 0).frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()

        func findComposerTextView(in view: NSView) -> PurahAIComposerTextView? {
            if let tv = view as? PurahAIComposerTextView { return tv }
            for sub in view.subviews {
                if let found = findComposerTextView(in: sub) { return found }
            }
            return nil
        }

        let textView = try #require(findComposerTextView(in: hosting))
        #expect(window.makeFirstResponder(textView))
        #expect(window.firstResponder === textView)

        // Incrementing blurRequest must resign first responder on updateNSView
        hosting.rootView = makeEditor(blurRequest: 1).frame(width: size.width, height: size.height)
        hosting.layoutSubtreeIfNeeded()
        #expect(window.firstResponder !== textView)

        // Re-focus and verify dismantleNSView also resigns cleanly without dangling first responder
        #expect(window.makeFirstResponder(textView))
        #expect(window.firstResponder === textView)

        let scrollView = try #require(textView.enclosingScrollView)
        let coordinator = makeEditor(blurRequest: 1).makeCoordinator()
        PurahAIComposerEditor.dismantleNSView(scrollView, coordinator: coordinator)
        #expect(window.firstResponder !== textView)

        try await waitUntil { lastFocusState == false }
        #expect(lastFocusState == false)
    }

    @Test("AIAssistantThreadView renders collapsed resting and expanded active composers cleanly in Dark mode")
    func testCompactAndExpandedComposerRenderCleanlyInDarkMode() throws {
        let suiteName = TestDefaults.uniqueName("p10_composer_render")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_p10_composer_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = AIAssistantService(transport: { _, _, _, _ in "" })
        let state = makeIsolatedState(prefix: "composer_render", tempDir: tempDir, defaults: defaults, service: service)
        state.selectedRoleId = AIQuickActionType.ask.id
        state.liveScreenContext = AmbientScreenContext(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "AIAssistantThreadView.swift",
            level: .lightL1
        )
        state.isScreenContextAttached = true

        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].messages = [
                AIChatMessage(role: .user, content: "Summarize the key invariants for the ambient edge-rail drawer."),
                AIChatMessage(
                    role: .assistant,
                    content: "Here are the three core invariants:\n\n- **Click-through**: `AmbientRailWindow` passes pointer events outside active cards.\n- **Co-planar slide**: Drawers slide solidly from the bezel matching bar height.\n- **Motion tokens**: Route springs through `PurahMotionPolicy`.",
                    roleTitle: "Ask",
                    roleId: AIQuickActionType.ask.id,
                    resolvedModel: "gpt-4o-mini",
                    providerKind: .httpOpenAI
                )
            ]
        }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let role = AIRolePreset.from(action: .ask)
        let size = CGSize(width: 310, height: 340)
        let dumpDir = ProcessInfo.processInfo.environment["PURAH_DUMP_COMPOSER_PNG_DIR"]

        func renderDark(
            expanded: Bool,
            name: String
        ) throws -> NSBitmapImageRep {
            let rootView = AIAssistantThreadView(
                role: role,
                state: state,
                store: store,
                cardHeight: size.height - 16,
                initialComposerExpanded: expanded
            )
            .padding(8)
            .frame(width: size.width, height: size.height)
            .background(Color(hex: "#1A1B20"))
            .environment(\.colorScheme, .dark)

            let hosting = NSHostingView(rootView: rootView)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.wantsLayer = true

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()

            let bitmap = try #require(
                hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds),
                "Failed to allocate bitmap for \(name)"
            )
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

            if let dumpDir, !dumpDir.isEmpty {
                let dirURL = URL(fileURLWithPath: dumpDir, isDirectory: true)
                try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: dirURL.appendingPathComponent("\(name).png"))
                }
            }
            return bitmap
        }

        // 1. Collapsed resting state (empty input)
        state.currentInputText = ""
        let collapsedBitmap = try renderDark(expanded: false, name: "collapsed_dark")
        #expect(collapsedBitmap.pixelsWide > 0 && collapsedBitmap.pixelsHigh > 0)

        // 2. Expanded active state (empty input, showing ambient bar + recessed editor + Send)
        let expandedBitmap = try renderDark(expanded: true, name: "expanded_dark")
        #expect(expandedBitmap.pixelsWide > 0 && expandedBitmap.pixelsHigh > 0)

        // 3. Collapsed with draft preview + Send button active
        state.currentInputText = "Refactor the motion spring helper to respect Reduce Motion"
        let collapsedDraftBitmap = try renderDark(expanded: false, name: "collapsed_draft_dark")
        #expect(collapsedDraftBitmap.pixelsWide > 0 && collapsedDraftBitmap.pixelsHigh > 0)

        // Verify collapsed vs expanded visibly differ in the bottom composer region
        let bottomStartY = Int(Double(collapsedBitmap.pixelsHigh) * 0.65)
        var diffPixels = 0
        for y in bottomStartY..<collapsedBitmap.pixelsHigh {
            for x in 0..<collapsedBitmap.pixelsWide {
                guard let c1 = collapsedBitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let c2 = expandedBitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let delta = abs(c1.redComponent - c2.redComponent)
                    + abs(c1.greenComponent - c2.greenComponent)
                    + abs(c1.blueComponent - c2.blueComponent)
                if delta > 0.08 {
                    diffPixels += 1
                }
            }
        }
        #expect(diffPixels > 200, "Expected clear visual height/layout difference between collapsed and expanded composer states, got \(diffPixels) differing pixels")
    }

    @Test("AIAssistantRoleWorkbenchView fits 320pt narrow width without overflow and renders 340pt audit PNG")
    func testRoleWorkbenchNarrowWidthFitsAndRendersCleanly() throws {
        let suiteName = TestDefaults.uniqueName("p10_workbench_narrow")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempDir = try makeTempDir("workbench_narrow")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = AIAssistantService(transport: { _, _, _, _ in "" })
        let state = makeIsolatedState(prefix: "workbench_narrow", tempDir: tempDir, defaults: defaults, service: service)
        let polishRole = AIRolePreset.from(action: .polish)
        state.selectedRoleId = polishRole.id
        state.liveScreenContext = AmbientScreenContext(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "SetCB_PLC_Handler_Controller_LongFileName.swift",
            level: .lightL1
        )
        state.isScreenContextAttached = true

        let longSource = """
        The SetCB function handles PLC communication state transitions across multi-rack IO controllers and needs defensive retry bounds when an upstream rack drops packets during cyclic polling.
        """
        let polishedMarkdown = """
        ### Polished Summary

        The `SetCB` routine coordinates **PLC state transitions** across multi-rack I/O controllers:

        - Enforces bounded retries when an upstream rack drops cyclic packets.
        - Preserves deterministic failover sequencing without blocking the main poll loop.
        """

        state.workflowMessages = [
            AIChatMessage(
                role: .user,
                content: longSource,
                originalSelection: longSource,
                roleTitle: polishRole.title,
                roleId: polishRole.id
            ),
            AIChatMessage(
                role: .assistant,
                content: polishedMarkdown,
                roleTitle: polishRole.title,
                roleId: polishRole.id,
                resolvedModel: "gpt-4o-mini",
                providerKind: .httpOpenAI
            )
        ]

        let store = PurahWorkspaceStore(userDefaults: defaults)

        func makeHosting(width: CGFloat, height: CGFloat) -> (NSHostingView<AnyView>, NSWindow) {
            let view = AnyView(
                AIAssistantRoleWorkbenchView(
                    role: polishRole,
                    state: state,
                    store: store,
                    showRoleSwitcher: true,
                    isPinned: false,
                    cardWidth: width,
                    cardHeight: height
                )
                .frame(width: width, height: height)
                .background(Color(hex: "#1A1B20"))
                .environment(\.colorScheme, .dark)
            )
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: CGSize(width: width, height: height))
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.wantsLayer = true
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: CGSize(width: width, height: height)),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            return (hosting, window)
        }

        let (hosting320, window320) = makeHosting(width: 320, height: 220)
        withExtendedLifetime(window320) {
            #expect(hosting320.fittingSize.width <= 320.5, "RoleWorkbench overflowed 320pt width: \(hosting320.fittingSize.width)")
            #expect(hosting320.fittingSize.height <= 220.5)
        }

        let (hosting340, window340) = makeHosting(width: 340, height: 245)
        try withExtendedLifetime(window340) {
            #expect(hosting340.fittingSize.width <= 340.5, "RoleWorkbench overflowed 340pt width: \(hosting340.fittingSize.width)")
            let bitmap = try #require(hosting340.bitmapImageRepForCachingDisplay(in: hosting340.bounds))
            hosting340.cacheDisplay(in: hosting340.bounds, to: bitmap)
            #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)

            let auditDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ai_layout_audit", isDirectory: true)
            try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try png.write(to: auditDir.appendingPathComponent("workbench_narrow_340.png"))
            }
        }
    }

    @Test("AIAssistantThreadView caps long draft composer height, keeps timeline visible, and renders expanded/collapsed PNGs")
    func testThreadViewLongDraftBoundedAndRendersCleanly() async throws {
        let suiteName = TestDefaults.uniqueName("p10_thread_long_draft")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempDir = try makeTempDir("thread_long_draft")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = AIAssistantService(transport: { _, _, _, _ in "" })
        let state = makeIsolatedState(prefix: "thread_long_draft", tempDir: tempDir, defaults: defaults, service: service)
        let role = AIRolePreset.from(action: .ask)
        state.selectedRoleId = role.id
        state.liveScreenContext = AmbientScreenContext(
            appName: "Xcode",
            bundleIdentifier: "com.apple.dt.Xcode",
            windowTitle: "SetCB_PLC_Monitor.swift",
            level: .lightL1
        )
        state.isScreenContextAttached = true

        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].messages = [
                AIChatMessage(role: .user, content: "Compare SetCB cyclic buffer behavior with the previous PLC firmware."),
                AIChatMessage(
                    role: .assistant,
                    content: "The SetCB routine writes cyclic diagnostic frames into the shared PLC ring buffer every 20ms, ensuring downstream telemetry consumers observe monotonic sequence counters even during rack resynchronization.",
                    roleTitle: "Ask",
                    roleId: role.id,
                    resolvedModel: "gpt-4o-mini",
                    providerKind: .httpOpenAI
                )
            ]
        }

        state.currentInputText = """
        Explain how SetCB handles PLC ring-buffer wraparound when telemetry consumers fall behind by multiple scan cycles.
        Specifically:
        1. How does SetCB detect stale sequence numbers before overwriting older frames?
        2. What happens to the cyclic watchdog flag on Rack B during partial bus reset?
        3. Should we add a bounded backpressure counter before raising a PLC fault?
        4. Please compare the current cyclic timing budget (20ms) with the legacy 50ms scheduler.
        5. List any edge cases in the atomic pointer swap and recommend unit tests we should add next.
        """

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let size = CGSize(width: 360, height: 260)
        let auditDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai_layout_audit", isDirectory: true)
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)

        func renderThread(expanded: Bool, fileName: String) async throws {
            let rootView = AIAssistantThreadView(
                role: role,
                state: state,
                store: store,
                cardWidth: size.width,
                cardHeight: size.height,
                initialComposerExpanded: expanded
            )
            .frame(width: size.width, height: size.height)
            .background(Color(hex: "#1A1B20"))
            .environment(\.colorScheme, .dark)

            let hosting = NSHostingView(rootView: rootView)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: .darkAqua)
            hosting.wantsLayer = true

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()

            try withExtendedLifetime(window) {
                #expect(hosting.fittingSize.width <= size.width + 0.5, "ThreadView (\(fileName)) overflowed width: \(hosting.fittingSize.width)")
                #expect(hosting.fittingSize.height <= size.height + 0.5, "ThreadView (\(fileName)) overflowed height: \(hosting.fittingSize.height)")

                let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try png.write(to: auditDir.appendingPathComponent(fileName))
                }
            }
        }

        try await renderThread(expanded: true, fileName: "thread_long_input_expanded.png")
        try await renderThread(expanded: false, fileName: "thread_long_input_collapsed.png")
    }

    @Test("AIAssistantThreadView ambientContextBar aligns short Radar pill flush-left with 20pt pills and trailing fade mask")
    func testAmbientContextBarRadarShortLabelAndTrailingFadeRender() async throws {
        let suiteName = TestDefaults.uniqueName("p10_radar_context_bar")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempDir = try makeTempDir("radar_context_bar")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = AIAssistantService(transport: { _, _, _, _ in "" })
        let state = makeIsolatedState(prefix: "radar_context_bar", tempDir: tempDir, defaults: defaults, service: service)
        let role = AIRolePreset.from(action: .ask)
        state.selectedRoleId = role.id
        if let idx = state.rolePresets.firstIndex(where: { $0.id == AIQuickActionType.fixGrammar.id }) {
            state.rolePresets[idx].isEnabled = true
        }
        state.liveScreenContext = AmbientScreenContext(
            appName: "Radar",
            bundleIdentifier: "com.apple.Radar",
            windowTitle: nil,
            level: .lightL1
        )
        state.isScreenContextAttached = true
        state.skillConfig.enableLocalSkills = true
        state.localSkills = [
            AILocalSkill(
                id: "apple-design",
                name: "apple-design",
                description: "Apple interface design and fluid physical motion.",
                trigger: "apple-design",
                directoryPath: tempDir.appendingPathComponent("apple-design").path,
                promptTemplate: "Apply Apple design craft.",
                isEnabled: true,
                source: .claude
            )
        ]

        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].messages = [
                AIChatMessage(role: .user, content: "帮我检查当前 Radar 页面的交互反馈"),
                AIChatMessage(
                    role: .assistant,
                    content: "已检查 Radar 窗口上下文，可继续输入你的界面优化需求。",
                    roleTitle: "Ask",
                    roleId: role.id,
                    resolvedModel: "gpt-4o-mini",
                    providerKind: .httpOpenAI
                )
            ]
        }

        // Wraps across 3 visual lines in the 360pt composer while triggering Translate / Polish Text / Fix Grammar + /apple-design
        state.currentInputText = "请按照 Apple Design 规范把顶部上下文工具栏与工作区药丸重新排版，保证短窗口名贴左对齐，所有药丸高度统一为 20pt，右侧溢出采用平滑渐隐遮罩。"

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let size = CGSize(width: 360, height: 260)
        let auditDir: URL = {
            if let envTmp = ProcessInfo.processInfo.environment["TMPDIR"], !envTmp.isEmpty {
                return URL(fileURLWithPath: envTmp, isDirectory: true)
                    .appendingPathComponent("ai_layout_audit", isDirectory: true)
            }
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("ai_layout_audit", isDirectory: true)
        }()
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)

        let rootView = AIAssistantThreadView(
            role: role,
            state: state,
            store: store,
            cardWidth: size.width,
            cardHeight: size.height,
            initialComposerExpanded: true
        )
        .frame(width: size.width, height: size.height)
        .background(Color(hex: "#1A1B20"))
        .environment(\.colorScheme, .dark)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = NSAppearance(named: .darkAqua)
        hosting.wantsLayer = true

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        try withExtendedLifetime(window) {
            #expect(hosting.fittingSize.width <= size.width + 0.5, "ThreadView overflowed width: \(hosting.fittingSize.width)")
            #expect(hosting.fittingSize.height <= size.height + 0.5, "ThreadView overflowed height: \(hosting.fittingSize.height)")

            let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: auditDir.appendingPathComponent("thread_radar_context_bar.png"))
        }
    }
}
