// Sources/PurahCore/Services/AISubagentManager.swift
import Foundation
import Observation

// MARK: - Subagent Job Model

/// Live and completed state for a single isolated background subagent task.
public struct AISubagentJob: Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var prompt: String
    public var attachments: [AIAttachmentItem]
    public var workingDirectory: String?
    public var status: AISubagentStatus
    public var createdAt: Date
    public var startedAt: Date?
    public var completedAt: Date?
    public var liveStatusText: String
    public var outputPreview: String
    public var fullOutput: String
    public var summary: String
    public var errorMessage: String?
    public var toolSteps: [AIToolInvocationStep]
    public var resolvedModel: String?
    public var providerKind: AIProviderKind?
    /// Session that dispatched this job, so the result lands where the person
    /// asked for it even if they switched sessions while it ran.
    public var originSessionId: String? = nil
    /// Role active at dispatch time, so the result card keeps its role label.
    public var originRoleId: String? = nil

    public init(
        id: String = "sub_" + UUID().uuidString.prefix(6).lowercased(),
        title: String,
        prompt: String,
        attachments: [AIAttachmentItem] = [],
        workingDirectory: String? = nil,
        status: AISubagentStatus = .queued,
        createdAt: Date = Date(),
        startedAt: Date? = nil,
        completedAt: Date? = nil,
        liveStatusText: String = "",
        outputPreview: String = "",
        fullOutput: String = "",
        summary: String = "",
        errorMessage: String? = nil,
        toolSteps: [AIToolInvocationStep] = [],
        resolvedModel: String? = nil,
        providerKind: AIProviderKind? = nil,
        originSessionId: String? = nil,
        originRoleId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.attachments = attachments
        self.workingDirectory = workingDirectory
        self.status = status
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.liveStatusText = liveStatusText
        self.outputPreview = outputPreview
        self.fullOutput = fullOutput
        self.summary = summary
        self.errorMessage = errorMessage
        self.toolSteps = toolSteps
        self.resolvedModel = resolvedModel
        self.providerKind = providerKind
        self.originSessionId = originSessionId
        self.originRoleId = originRoleId
    }

    public var isActive: Bool {
        status == .queued || status == .running
    }

    public var durationMs: Int {
        guard let startedAt else { return 0 }
        let end = completedAt ?? Date()
        return max(0, Int(end.timeIntervalSince(startedAt) * 1_000))
    }

    public func toResultPayload() -> AISubagentResultPayload {
        let resolvedFullOutput = fullOutput.isEmpty ? (errorMessage ?? "") : fullOutput
        let resolvedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AISubagentManager.summarizeOutput(resolvedFullOutput)
            : summary
        return AISubagentResultPayload(
            jobId: id,
            title: title,
            prompt: prompt,
            status: status,
            summary: resolvedSummary,
            fullOutput: resolvedFullOutput,
            toolSteps: toolSteps,
            durationMs: durationMs,
            resolvedModel: resolvedModel,
            providerKind: providerKind
        )
    }
}

// MARK: - Worker Callbacks & Outcome

/// Thread-safe progress hooks supplied to a background subagent runner.
public struct AISubagentWorkerCallbacks: Sendable {
    public let onStatus: @Sendable (String) -> Void
    public let onChunk: @Sendable (String) -> Void
    public let onStepStarted: @Sendable (AIToolInvocationStep) -> Void
    public let onStepCompleted: @Sendable (AIToolInvocationStep) -> Void
    public let onMetadata: @Sendable (String?, AIProviderKind?) -> Void

    public init(
        onStatus: @escaping @Sendable (String) -> Void = { _ in },
        onChunk: @escaping @Sendable (String) -> Void = { _ in },
        onStepStarted: @escaping @Sendable (AIToolInvocationStep) -> Void = { _ in },
        onStepCompleted: @escaping @Sendable (AIToolInvocationStep) -> Void = { _ in },
        onMetadata: @escaping @Sendable (String?, AIProviderKind?) -> Void = { _, _ in }
    ) {
        self.onStatus = onStatus
        self.onChunk = onChunk
        self.onStepStarted = onStepStarted
        self.onStepCompleted = onStepCompleted
        self.onMetadata = onMetadata
    }
}

/// Terminal output returned by a background subagent runner upon normal completion.
public struct AISubagentExecutionOutcome: Sendable, Equatable {
    public let fullOutput: String
    public let summary: String
    public let resolvedModel: String?
    public let providerKind: AIProviderKind?

    public init(
        fullOutput: String,
        summary: String = "",
        resolvedModel: String? = nil,
        providerKind: AIProviderKind? = nil
    ) {
        self.fullOutput = fullOutput
        self.summary = summary
        self.resolvedModel = resolvedModel
        self.providerKind = providerKind
    }
}

// MARK: - Bounded Subagent Worker Pool

/// Coordinates isolated background subagent jobs with bounded concurrency (`maxConcurrentJobs`)
/// and FIFO queueing so the Main Assistant stays conversational and non-blocking.
@Observable
@MainActor
public final class AISubagentManager {
    public typealias Runner = @MainActor (AISubagentJob, AISubagentWorkerCallbacks) async throws -> AISubagentExecutionOutcome

    public static let defaultMaxConcurrentJobs: Int = 3
    public static let maxRetainedFinishedJobs: Int = 20

    public let maxConcurrentJobs: Int
    public private(set) var jobs: [AISubagentJob] = []

    @ObservationIgnored
    public var runner: Runner? {
        didSet {
            pumpQueue()
        }
    }

    @ObservationIgnored
    public var onJobFinished: (@MainActor (AISubagentJob) -> Void)?

    @ObservationIgnored
    private var runningTasks: [String: Task<Void, Never>] = [:]

    @ObservationIgnored
    private var activeAccumulators: [String: WorkerAccumulator] = [:]

    @ObservationIgnored
    private var lastPreviewUpdateAt: [String: Date] = [:]

    @ObservationIgnored
    private let previewThrottleInterval: TimeInterval = 0.08

    public init(
        maxConcurrentJobs: Int = AISubagentManager.defaultMaxConcurrentJobs,
        runner: Runner? = nil
    ) {
        self.maxConcurrentJobs = max(1, maxConcurrentJobs)
        self.runner = runner
    }

    /// Active jobs (`.running` and `.queued`) in their original enqueue order.
    public var activeJobs: [AISubagentJob] {
        jobs.filter(\.isActive)
    }

    public var runningCount: Int {
        jobs.reduce(0) { $0 + ($1.status == .running ? 1 : 0) }
    }

    public var queuedCount: Int {
        jobs.reduce(0) { $0 + ($1.status == .queued ? 1 : 0) }
    }

    public var hasActiveJobs: Bool {
        jobs.contains(where: \.isActive)
    }

    /// Enqueues a new background subagent job and starts it immediately if capacity permits.
    @discardableResult
    public func enqueue(
        title: String,
        prompt: String,
        attachments: [AIAttachmentItem] = [],
        workingDirectory: String? = nil,
        originSessionId: String? = nil,
        originRoleId: String? = nil,
        now: Date = Date()
    ) -> AISubagentJob {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty
            ? AISubagentIntentClassifier.deriveTitle(from: trimmedPrompt)
            : trimmedTitle

        let resolvedWorkDir: String? = {
            guard let raw = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            return raw
        }()

        let jobId = generateUniqueJobId()
        let job = AISubagentJob(
            id: jobId,
            title: resolvedTitle,
            prompt: trimmedPrompt,
            attachments: attachments,
            workingDirectory: resolvedWorkDir,
            status: .queued,
            createdAt: now,
            liveStatusText: "Queued",
            originSessionId: originSessionId,
            originRoleId: originRoleId
        )
        jobs.append(job)
        pumpQueue()

        return jobs.first(where: { $0.id == jobId }) ?? job
    }

    /// Cancels a running or queued job by ID, records `completedAt`, and pumps the next queued job.
    @discardableResult
    public func cancel(jobId: String) -> Bool {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].isActive else {
            return false
        }

        jobs[idx].status = .cancelled
        jobs[idx].completedAt = Date()
        jobs[idx].liveStatusText = "Cancelled"
        lastPreviewUpdateAt.removeValue(forKey: jobId)
        activeAccumulators.removeValue(forKey: jobId)?.close()

        if let task = runningTasks.removeValue(forKey: jobId) {
            task.cancel()
        }

        let finishedSnapshot = jobs[idx]
        pruneFinishedJobsIfNeeded()
        pumpQueue()
        onJobFinished?(finishedSnapshot)
        return true
    }

    /// Cancels all active (queued and running) jobs without promoting queued jobs during teardown.
    public func cancelAll() {
        let now = Date()
        var cancelledSnapshots: [AISubagentJob] = []

        for idx in jobs.indices where jobs[idx].isActive {
            let jobId = jobs[idx].id
            jobs[idx].status = .cancelled
            jobs[idx].completedAt = now
            jobs[idx].liveStatusText = "Cancelled"
            lastPreviewUpdateAt.removeValue(forKey: jobId)
            activeAccumulators.removeValue(forKey: jobId)?.close()
            if let task = runningTasks.removeValue(forKey: jobId) {
                task.cancel()
            }
            cancelledSnapshots.append(jobs[idx])
        }

        guard !cancelledSnapshots.isEmpty else { return }
        pruneFinishedJobsIfNeeded()
        for snapshot in cancelledSnapshots {
            onJobFinished?(snapshot)
        }
    }

    /// Removes all completed, failed, and cancelled jobs while keeping active jobs untouched.
    public func clearFinishedJobs() {
        jobs.removeAll { !$0.isActive }
    }

    /// Builds a concise XML summary of active and recent finished background subagents for the
    /// Main Assistant's per-turn context envelope. Returns `nil` when `jobs` is empty.
    public func runtimeContextSummaryBlock(maxCompleted: Int = 3) -> String? {
        guard !jobs.isEmpty else { return nil }

        let currentActive = activeJobs
        let recentFinished: [AISubagentJob] = {
            guard maxCompleted > 0 else { return [] }
            let finished = jobs.filter { !$0.isActive }
            let sorted = finished.sorted { lhs, rhs in
                let lhsDate = lhs.completedAt ?? lhs.createdAt
                let rhsDate = rhs.completedAt ?? rhs.createdAt
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return lhs.id > rhs.id
            }
            return Array(sorted.prefix(maxCompleted))
        }()

        guard !currentActive.isEmpty || !recentFinished.isEmpty else { return nil }

        var lines: [String] = ["<background_subagents>"]
        if !currentActive.isEmpty {
            lines.append("Active:")
            for job in currentActive {
                let statusDetail = job.liveStatusText.trimmingCharacters(in: .whitespacesAndNewlines)
                if statusDetail.isEmpty {
                    lines.append("- [\(job.id)] (\(job.status.rawValue)) \(job.title)")
                } else {
                    lines.append("- [\(job.id)] (\(job.status.rawValue)) \(job.title) — \(statusDetail)")
                }
            }
        }
        if !recentFinished.isEmpty {
            lines.append("Recent finished:")
            for job in recentFinished {
                let rawSummary = job.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = job.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let detail = rawSummary.isEmpty ? fallback : rawSummary
                if detail.isEmpty {
                    lines.append("- [\(job.id)] (\(job.status.rawValue)) \(job.title)")
                } else {
                    lines.append("- [\(job.id)] (\(job.status.rawValue)) \(job.title) — \(detail)")
                }
            }
        }
        lines.append("</background_subagents>")
        return lines.joined(separator: "\n")
    }

    /// Deterministic summary extractor that strips `<think>...</think>` blocks and markdown fences,
    /// takes the first meaningful paragraph, and truncates cleanly up to `maxChars` without cutting mid-word.
    public nonisolated static func summarizeOutput(_ text: String, maxChars: Int = 240) -> String {
        guard maxChars > 0 else { return "" }

        let withoutThink = stripThinkBlocks(from: text)
        let withoutFences = stripFencedCodeBlocks(from: withoutThink)
        var candidate = extractFirstMeaningfulParagraph(from: withoutFences)

        if candidate.isEmpty {
            let fenceLinesStripped = stripFenceDelimiterLinesOnly(from: withoutThink)
            candidate = extractFirstMeaningfulParagraph(from: fenceLinesStripped)
        }
        guard !candidate.isEmpty else { return "" }

        return truncateCleanly(candidate, maxChars: maxChars)
    }

    // MARK: - Queue Execution Internals

    private func pumpQueue() {
        guard let runner else { return }
        while runningCount < maxConcurrentJobs,
              let nextIdx = jobs.firstIndex(where: { $0.status == .queued }) {
            startJob(at: nextIdx, using: runner)
        }
    }

    private func startJob(at index: Int, using runner: @escaping Runner) {
        let jobId = jobs[index].id
        jobs[index].status = .running
        jobs[index].startedAt = Date()
        jobs[index].liveStatusText = "Running…"

        let snapshot = jobs[index]
        let accumulator = WorkerAccumulator()
        activeAccumulators[jobId] = accumulator

        let callbacks = AISubagentWorkerCallbacks(
            onStatus: { [weak self, accumulator] statusText in
                guard accumulator.recordStatus(statusText) else { return }
                Self.dispatchToMain { [weak self] in
                    self?.applyStatus(jobId: jobId, statusText: statusText)
                }
            },
            onChunk: { [weak self, accumulator] chunk in
                guard !chunk.isEmpty, accumulator.appendChunk(chunk) else { return }
                Self.dispatchToMain { [weak self] in
                    self?.applyChunk(jobId: jobId, chunk: chunk)
                }
            },
            onStepStarted: { [weak self, accumulator] step in
                guard accumulator.upsertStep(step) else { return }
                Self.dispatchToMain { [weak self] in
                    self?.applyStepStarted(jobId: jobId, step: step)
                }
            },
            onStepCompleted: { [weak self, accumulator] step in
                guard accumulator.upsertStep(step) else { return }
                Self.dispatchToMain { [weak self] in
                    self?.applyStepCompleted(jobId: jobId, step: step)
                }
            },
            onMetadata: { [weak self, accumulator] model, providerKind in
                guard accumulator.recordMetadata(model: model, providerKind: providerKind) else { return }
                Self.dispatchToMain { [weak self] in
                    self?.applyMetadata(jobId: jobId, resolvedModel: model, providerKind: providerKind)
                }
            }
        )

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let outcome = try await runner(snapshot, callbacks)
                self.finishJob(jobId: jobId, result: .success(outcome))
            } catch is CancellationError {
                self.finishJobCancelledIfStillActive(jobId: jobId)
            } catch {
                if Task.isCancelled {
                    self.finishJobCancelledIfStillActive(jobId: jobId)
                } else {
                    self.finishJob(jobId: jobId, result: .failure(error))
                }
            }
        }
        runningTasks[jobId] = task
    }

    private func applyStatus(jobId: String, statusText: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running else { return }
        let clean = statusText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            jobs[idx].liveStatusText = clean
        }
    }

    /// Ceiling on the retained raw output of one job. The full text of a long
    /// build log is never read back whole — only the summary and the tail are
    /// — so keeping more than this only costs memory.
    public nonisolated static let maximumRetainedOutputBytes = 256 * 1024

    private func applyChunk(jobId: String, chunk: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running else { return }
        jobs[idx].fullOutput.append(chunk)
        // Hysteresis: trimming on every chunk would copy 256 KiB for each 4 KiB
        // the CLI prints. Trimming once the slack is used up keeps the buffer
        // bounded without that write amplification.
        let trimThreshold = Self.maximumRetainedOutputBytes + 32 * 1024
        if jobs[idx].fullOutput.utf8.count > trimThreshold {
            jobs[idx].fullOutput = Self.tailTruncatedOutput(jobs[idx].fullOutput)
        }

        let now = Date()
        let lastUpdate = lastPreviewUpdateAt[jobId] ?? .distantPast
        if jobs[idx].outputPreview.isEmpty || now.timeIntervalSince(lastUpdate) >= previewThrottleInterval {
            jobs[idx].outputPreview = Self.summarizeOutput(jobs[idx].fullOutput, maxChars: 160)
            lastPreviewUpdateAt[jobId] = now
        }
    }

    /// Keeps the tail of an oversized output behind a truncation marker.
    ///
    /// Byte-based so a CJK or emoji-heavy log is bounded the same way an ASCII
    /// one is; the start is advanced past continuation bytes so the retained
    /// slice never begins in the middle of a scalar.
    public nonisolated static func tailTruncatedOutput(_ text: String) -> String {
        let marker = "[... earlier output truncated ...]\n"
        let budget = max(maximumRetainedOutputBytes - marker.utf8.count, 0)
        let utf8 = text.utf8
        guard utf8.count > budget else { return text }
        var start = utf8.index(utf8.endIndex, offsetBy: -budget)
        while start < utf8.endIndex, (utf8[start] & 0xC0) == 0x80 {
            start = utf8.index(after: start)
        }
        return marker + String(decoding: utf8[start...], as: UTF8.self)
    }

    private func applyStepStarted(jobId: String, step: AIToolInvocationStep) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running else { return }
        if let existing = jobs[idx].toolSteps.firstIndex(where: { $0.id == step.id }) {
            jobs[idx].toolSteps[existing] = step
        } else {
            jobs[idx].toolSteps.append(step)
        }
        let label = step.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty {
            jobs[idx].liveStatusText = label
        }
    }

    private func applyStepCompleted(jobId: String, step: AIToolInvocationStep) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running else { return }
        if let existing = jobs[idx].toolSteps.firstIndex(where: { $0.id == step.id }) {
            jobs[idx].toolSteps[existing] = step
        } else {
            jobs[idx].toolSteps.append(step)
        }
    }

    private func applyMetadata(jobId: String, resolvedModel: String?, providerKind: AIProviderKind?) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running else { return }
        if let model = resolvedModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            jobs[idx].resolvedModel = model
        }
        if let providerKind {
            jobs[idx].providerKind = providerKind
        }
    }

    private func finishJob(jobId: String, result: Result<AISubagentExecutionOutcome, Error>) {
        runningTasks.removeValue(forKey: jobId)
        lastPreviewUpdateAt.removeValue(forKey: jobId)
        let accumulated = activeAccumulators.removeValue(forKey: jobId)?.closeAndSnapshot()

        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].status == .running else {
            return
        }

        if let accumulated {
            if !accumulated.toolSteps.isEmpty {
                jobs[idx].toolSteps = accumulated.toolSteps
            }
            if let model = accumulated.resolvedModel, !model.isEmpty {
                jobs[idx].resolvedModel = model
            }
            if let provider = accumulated.providerKind {
                jobs[idx].providerKind = provider
            }
            if jobs[idx].fullOutput.count < accumulated.output.count {
                jobs[idx].fullOutput = accumulated.output
            }
        }

        jobs[idx].completedAt = Date()

        switch result {
        case .success(let outcome):
            let rawOutput = outcome.fullOutput.isEmpty ? jobs[idx].fullOutput : outcome.fullOutput
            let resolvedOutput = Self.tailTruncatedOutput(rawOutput)
            let trimmedSummary = outcome.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedSummary = trimmedSummary.isEmpty
                ? Self.summarizeOutput(resolvedOutput)
                : trimmedSummary

            jobs[idx].fullOutput = resolvedOutput
            jobs[idx].summary = resolvedSummary
            jobs[idx].outputPreview = Self.summarizeOutput(resolvedOutput, maxChars: 160)
            if let model = outcome.resolvedModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                jobs[idx].resolvedModel = model
            }
            if let provider = outcome.providerKind {
                jobs[idx].providerKind = provider
            }
            jobs[idx].status = .completed
            jobs[idx].liveStatusText = "Completed"

        case .failure(let error):
            let message = error.localizedDescription
            jobs[idx].errorMessage = message
            jobs[idx].summary = Self.summarizeOutput(message)
            if jobs[idx].outputPreview.isEmpty {
                jobs[idx].outputPreview = Self.summarizeOutput(message, maxChars: 160)
            }
            jobs[idx].status = .failed
            jobs[idx].liveStatusText = "Failed"
        }

        let finishedSnapshot = jobs[idx]
        pruneFinishedJobsIfNeeded()
        pumpQueue()
        onJobFinished?(finishedSnapshot)
    }

    private func finishJobCancelledIfStillActive(jobId: String) {
        runningTasks.removeValue(forKey: jobId)
        lastPreviewUpdateAt.removeValue(forKey: jobId)
        activeAccumulators.removeValue(forKey: jobId)?.close()

        guard let idx = jobs.firstIndex(where: { $0.id == jobId }),
              jobs[idx].isActive else {
            return
        }

        jobs[idx].status = .cancelled
        jobs[idx].completedAt = Date()
        jobs[idx].liveStatusText = "Cancelled"

        let finishedSnapshot = jobs[idx]
        pruneFinishedJobsIfNeeded()
        pumpQueue()
        onJobFinished?(finishedSnapshot)
    }

    private func pruneFinishedJobsIfNeeded() {
        let finishedIndices = jobs.indices.filter { !jobs[$0].isActive }
        let overflow = finishedIndices.count - Self.maxRetainedFinishedJobs
        guard overflow > 0 else { return }

        let oldestIndices = finishedIndices
            .sorted { lhs, rhs in
                let lhsDate = jobs[lhs].completedAt ?? jobs[lhs].createdAt
                let rhsDate = jobs[rhs].completedAt ?? jobs[rhs].createdAt
                if lhsDate != rhsDate { return lhsDate < rhsDate }
                return lhs < rhs
            }
            .prefix(overflow)

        let removalSet = Set(oldestIndices)
        jobs = jobs.enumerated().compactMap { index, job in
            removalSet.contains(index) ? nil : job
        }
    }

    private func generateUniqueJobId() -> String {
        for _ in 0..<8 {
            let candidate = "sub_" + UUID().uuidString.prefix(6).lowercased()
            if !jobs.contains(where: { $0.id == candidate }) {
                return candidate
            }
        }
        return "sub_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    }

    private nonisolated static func dispatchToMain(_ block: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                block()
            }
        } else {
            Task { @MainActor in
                block()
            }
        }
    }

    // MARK: - Summary Extraction Helpers

    private nonisolated static func stripThinkBlocks(from raw: String) -> String {
        var working = raw
        while let start = working.range(of: "<think>") {
            let after = working[start.upperBound...]
            if let end = after.range(of: "</think>") {
                working.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                working.removeSubrange(start.lowerBound...)
                break
            }
        }
        return working
    }

    private nonisolated static func stripFencedCodeBlocks(from raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        var kept: [String] = []
        var insideFence = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                insideFence.toggle()
                continue
            }
            if !insideFence {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }

    private nonisolated static func stripFenceDelimiterLinesOnly(from raw: String) -> String {
        raw.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n")
    }

    private nonisolated static func extractFirstMeaningfulParagraph(from raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        var paragraphs: [String] = []
        var currentLines: [String] = []

        func flush() {
            guard !currentLines.isEmpty else { return }
            let joined = currentLines.joined(separator: " ")
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !joined.isEmpty {
                paragraphs.append(joined)
            }
            currentLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
                continue
            }
            // Skip pure horizontal rules.
            let strippedRule = trimmed.replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "*", with: "")
                .replacingOccurrences(of: "_", with: "")
                .trimmingCharacters(in: .whitespaces)
            if strippedRule.isEmpty && trimmed.count >= 3 {
                flush()
                continue
            }
            let cleaned = stripLeadingMarkdownHeading(trimmed)
            if !cleaned.isEmpty {
                currentLines.append(cleaned)
            }
        }
        flush()

        return paragraphs.first ?? ""
    }

    private nonisolated static func stripLeadingMarkdownHeading(_ line: String) -> String {
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == "#" {
            idx = line.index(after: idx)
        }
        if idx > line.startIndex, idx < line.endIndex, line[idx] == " " {
            return String(line[idx...]).trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    internal nonisolated static func truncateCleanly(_ text: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        guard text.count > maxChars else { return text }
        guard maxChars > 1 else { return "…" }

        let limit = maxChars - 1
        let cutIndex = text.index(text.startIndex, offsetBy: limit)
        var prefix = String(text[..<cutIndex])

        let nextChar = text[cutIndex]
        let cutMidASCIIWord = (prefix.last?.isASCII == true && (prefix.last?.isLetter == true || prefix.last?.isNumber == true))
            && (nextChar.isASCII && (nextChar.isLetter || nextChar.isNumber))

        if cutMidASCIIWord, let lastSpace = prefix.lastIndex(where: { $0.isWhitespace }) {
            let distance = prefix.distance(from: prefix.startIndex, to: lastSpace)
            if distance >= max(1, (limit * 2) / 5) {
                prefix = String(prefix[..<lastSpace])
            }
        }

        let trimmed = prefix.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:-")))
        let finalPrefix = trimmed.isEmpty ? prefix.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        return finalPrefix + "…"
    }

    // MARK: - Thread-Safe Worker Accumulator

    private struct AccumulatorSnapshot: Sendable {
        let output: String
        let toolSteps: [AIToolInvocationStep]
        let resolvedModel: String?
        let providerKind: AIProviderKind?
    }

    private final class WorkerAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var isClosed = false
        private var output = ""
        private var toolSteps: [AIToolInvocationStep] = []
        private var resolvedModel: String?
        private var providerKind: AIProviderKind?

        func recordStatus(_ status: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return !isClosed && !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        func appendChunk(_ chunk: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !isClosed else { return false }
            output.append(chunk)
            return true
        }

        func upsertStep(_ step: AIToolInvocationStep) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !isClosed else { return false }
            if let existing = toolSteps.firstIndex(where: { $0.id == step.id }) {
                toolSteps[existing] = step
            } else {
                toolSteps.append(step)
            }
            return true
        }

        func recordMetadata(model: String?, providerKind: AIProviderKind?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !isClosed else { return false }
            if let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                self.resolvedModel = model
            }
            if let providerKind {
                self.providerKind = providerKind
            }
            return true
        }

        func close() {
            lock.lock()
            isClosed = true
            lock.unlock()
        }

        func closeAndSnapshot() -> AccumulatorSnapshot {
            lock.lock()
            defer { lock.unlock() }
            isClosed = true
            return AccumulatorSnapshot(
                output: output,
                toolSteps: toolSteps,
                resolvedModel: resolvedModel,
                providerKind: providerKind
            )
        }
    }
}
