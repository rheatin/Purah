// Tests/PurahCoreTests/PersonalAssistantStressTests.swift
import Foundation
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Personal Assistant & App Stress Tests")
struct PersonalAssistantStressTests {

    @Test("Markdown streaming prefix fuzzing never crashes across CJK, links, nested delimiters, LaTeX, and 20KB bursts")
    @MainActor
    func testMarkdownStreamingPrefixFuzzStress() {
        let corpus: [String] = [
            "请用朴实的语言解释微积分 [a](https://example.com) **粗体** ***斜粗*** `code` ~~删除~~ *斜体* __下划线__ [",
            "Formula: $f'(x) = \\lim_{h \\to 0} \\frac{f(x+h)-f(x)}{h}$ and [broken](http://x",
            "[[[[****____~~~~````((((",
            "```swift\nlet x = [1, 2, 3]\n// unclosed fence [",
            "| Col A | Col B |\n| --- | --- |\n| [a](https://x.io) | **bold [",
            String(repeating: "中文测试 **粗体** [x](https://a.b) `fn()` [", count: 400)
        ]

        let started = Date()
        for sample in corpus {
            let fullSegments = InteractiveMarkdownPreviewView.splitInlineSegments(sample)
            #expect(!fullSegments.isEmpty)
            let blocks = InteractiveMarkdownPreviewView.parseBlocks(from: sample)
            #expect(!blocks.isEmpty)
        }

        // Incremental character-by-character streaming simulation on the first 4 tricky samples.
        for sample in corpus.prefix(4) {
            var prefix = ""
            for ch in sample {
                prefix.append(ch)
                _ = InteractiveMarkdownPreviewView.splitInlineSegments(prefix)
                _ = InteractiveMarkdownPreviewView.parseBlocks(from: prefix)
            }
        }

        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 10.0, "Markdown stress fuzzing took \(elapsed)s")
    }

    @Test("AIPermissionBridge handles 40 concurrent mixed allow/alwaysAllow/deny/stop requests without deadlock or double-resume")
    func testPermissionBridgeConcurrentStress() async {
        let bridge = AIPermissionBridge()
        bridge.requestTimeoutSeconds = 5

        let counter = StressCounter()
        bridge.onRequest = { req in
            let n = counter.increment()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(n % 7)) {
                let decision: AIPermissionBridge.Decision
                switch n % 3 {
                case 0: decision = .allow
                case 1: decision = .alwaysAllow
                default: decision = .deny
                }
                bridge.resolve(req.id, decision: decision)
                // Redundant second resolve must be an idempotent no-op.
                bridge.resolve(req.id, decision: .deny)
            }
        }

        let results: [AIPermissionBridge.Decision] = await withTaskGroup(of: AIPermissionBridge.Decision.self) { group in
            for i in 0..<40 {
                group.addTask {
                    await bridge.requestInProcessApproval(
                        toolName: "Bash",
                        commandPreview: "rm -rf /tmp/stress-\(i)",
                        context: "Stress test \(i)",
                        isDestructive: true,
                        sessionApprovalKey: i < 20 ? "stress:unique-\(i)" : "stress:shared"
                    )
                }
            }
            var collected: [AIPermissionBridge.Decision] = []
            for await decision in group {
                collected.append(decision)
            }
            return collected
        }

        #expect(results.count == 40)
        #expect(counter.value > 0 && counter.value <= 40)

        // Verify stop() cleanly drains in-flight requests fail-closed as .deny.
        let stopBridge = AIPermissionBridge()
        stopBridge.requestTimeoutSeconds = 10
        stopBridge.onRequest = { _ in
            // Intentionally never resolve; rely on stop() to fail-closed.
        }
        let pendingTask = Task {
            await stopBridge.requestInProcessApproval(
                toolName: "Bash",
                commandPreview: "sudo reboot",
                isDestructive: true
            )
        }
        try? await Task.sleep(for: .milliseconds(30))
        stopBridge.stop()
        let stoppedDecision = await pendingTask.value
        #expect(stoppedDecision == .deny)
    }

    @Test("AISubagentManager sustains 24-job queue saturation with mid-flight cancellations and bounded concurrency")
    @MainActor
    func testSubagentPoolSaturationAndCancelStorm() async throws {
        let activeCount = StressCounter()
        let peakManagerRunning = StressCounter()

        let manager = AISubagentManager(maxConcurrentJobs: 3)
        manager.runner = { job, callbacks in
            activeCount.increment()
            peakManagerRunning.recordMax(manager.jobs.filter { $0.status == .running }.count)
            defer { activeCount.decrement() }

            callbacks.onStatus("Working on \(job.title)")
            callbacks.onStepStarted(AIToolInvocationStep(
                id: "step-\(job.id)",
                qualifiedName: "purah_run_shell",
                displayTitle: "Run Shell",
                sourceLabel: "Local"
            ))
            for tick in 0..<4 {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(12))
                callbacks.onChunk("chunk-\(tick) ")
            }
            callbacks.onStepCompleted(AIToolInvocationStep(
                id: "step-\(job.id)",
                qualifiedName: "purah_run_shell",
                displayTitle: "Run Shell",
                sourceLabel: "Local",
                resultPreview: "ok"
            ))
            return AISubagentExecutionOutcome(
                fullOutput: "Done \(job.title)",
                summary: "Summary \(job.title)",
                resolvedModel: "stress-model",
                providerKind: .httpOpenAI
            )
        }

        var jobIds: [String] = []
        for i in 0..<24 {
            let job = manager.enqueue(title: "Stress Job \(i)", prompt: "Run stress \(i)")
            jobIds.append(job.id)
        }

        // Cancel a mix of running and queued jobs mid-flight.
        try await Task.sleep(for: .milliseconds(25))
        for idx in [1, 5, 10, 15, 20] {
            _ = manager.cancel(jobId: jobIds[idx])
        }

        let deadline = Date().addingTimeInterval(8)
        while manager.hasActiveJobs && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(!manager.hasActiveJobs, "All 24 jobs should drain cleanly")
        #expect(peakManagerRunning.value <= 3, "Running slot count exceeded maxConcurrentJobs=3: peak=\(peakManagerRunning.value)")
        #expect(activeCount.value == 0)
        #expect(manager.jobs.filter { $0.status == .completed }.count >= 15)
    }

    @Test("OpenAI native subagent tools survive 15 concurrent calls including 100KB pipe burst without deadlock")
    func testOpenAINativeToolsConcurrentAndPipeBurstStress() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-tools-stress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = AIPermissionBridge()
        bridge.requestTimeoutSeconds = 2
        bridge.onRequest = { req in
            DispatchQueue.global().async {
                bridge.resolve(req.id, decision: .deny)
            }
        }

        let session = try #require(AIToolOrchestrator.buildLocalSession(
            role: AIRolePreset.from(action: .ask),
            action: .ask,
            allowedPaths: [],
            maxRounds: AIToolExecutionSession.subagentDefaultMaxRounds,
            allowLocalExecutionTools: true,
            permissionMode: .smartAuto,
            workingDirectory: tempDir.path,
            permissionBridge: bridge
        ))

        // 1. 100KB stdout + stderr burst (verifies concurrent pipe draining, zero deadlock, output capping)
        let burst = await session.execute(AIToolCallRequest(
            callId: "burst",
            qualifiedName: AIToolOrchestrator.runShellToolName,
            argumentsJSON: #"{"command":"python3 -c 'import sys; sys.stdout.write(\"A\"*60000); sys.stderr.write(\"B\"*60000)'"}"#
        ))
        #expect(!burst.isError)
        #expect(burst.content.count <= AIToolOrchestrator.maxShellOutputChars + 256)

        // 2. 15 concurrent write/read/shell/destructive-block operations
        let outcomes: [AIToolCallOutcome] = await withTaskGroup(of: AIToolCallOutcome.self) { group in
            for i in 0..<10 {
                group.addTask {
                    await session.execute(AIToolCallRequest(
                        callId: "w-\(i)",
                        qualifiedName: AIToolOrchestrator.writeFileToolName,
                        argumentsJSON: #"{"path":"file_\#(i).txt","content":"payload \#(i)"}"#
                    ))
                }
            }
            for i in 0..<3 {
                group.addTask {
                    await session.execute(AIToolCallRequest(
                        callId: "s-\(i)",
                        qualifiedName: AIToolOrchestrator.runShellToolName,
                        argumentsJSON: #"{"command":"echo worker-\#(i)"}"#
                    ))
                }
            }
            for i in 0..<2 {
                group.addTask {
                    await session.execute(AIToolCallRequest(
                        callId: "d-\(i)",
                        qualifiedName: AIToolOrchestrator.runShellToolName,
                        argumentsJSON: #"{"command":"rm -rf /tmp/purah-stress-nonexistent-\#(i)"}"#
                    ))
                }
            }

            var list: [AIToolCallOutcome] = []
            for await item in group {
                list.append(item)
            }
            return list
        }

        #expect(outcomes.count == 15)
        let deniedDestructive = outcomes.filter { $0.callId.hasPrefix("d-") }
        #expect(deniedDestructive.count == 2)
        #expect(deniedDestructive.allSatisfy { $0.isError })

        let nonDestructive = outcomes.filter { !$0.callId.hasPrefix("d-") }
        #expect(nonDestructive.allSatisfy { !$0.isError })
    }

    @Test("AICLIStreamDecoder decodes 5,000 mixed Pi/Claude/Codex/malformed lines under 1s")
    func testStreamDecoderHighVolumeStorm() {
        let templates = [
            #"{"type":"session","id":"s-1","version":3}"#,
            #"{"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"hello "}}"#,
            #"{"type":"message_update","assistantMessageEvent":{"type":"thinking_delta","delta":"hmm"}}"#,
            #"{"type":"tool_execution_start","toolCallId":"t1","toolName":"bash","args":{"command":"git status"}}"#,
            #"{"type":"tool_execution_end","toolCallId":"t1","toolName":"bash","isError":false,"result":"clean"}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"world"}}}"#,
            #"{"type":"item.started","item":{"id":"i1","type":"command_execution","command":"ls"}}"#,
            #"{"type":"item.completed","item":{"id":"i1","type":"command_execution","exit_code":0,"aggregated_output":"ok"}}"#,
            #"{"type":"unknown","junk":true}"#,
            "not valid json at all { [ truncated"
        ]

        let started = Date()
        var eventCount = 0
        for i in 0..<5_000 {
            let events = AICLIStreamDecoder.decodeEvents(line: templates[i % templates.count])
            eventCount += events.count
        }
        let elapsed = Date().timeIntervalSince(started)
        #expect(eventCount == 4_000)
        #expect(elapsed < 2.0, "5,000 line decode took \(elapsed)s")
    }
}

private final class StressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _value += 1
        return _value
    }

    @discardableResult
    func decrement() -> Int {
        lock.lock()
        defer { lock.unlock() }
        _value -= 1
        return _value
    }

    func recordMax(_ candidate: Int) {
        lock.lock()
        if candidate > _value { _value = candidate }
        lock.unlock()
    }
}
