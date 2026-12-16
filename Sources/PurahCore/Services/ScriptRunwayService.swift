// Sources/PurahCore/Services/ScriptRunwayService.swift
import Foundation
import Observation
import os

public enum ScriptCommandType: String, Codable, Sendable {
    case shell
    case appleScript
    case shortcut
}

public struct ScriptActionItem: Identifiable, Codable, Sendable {
    public let id: String
    public var name: String
    public var systemIcon: String
    public var commandType: ScriptCommandType
    public var scriptContent: String
    public var description: String
    public var showNotification: Bool

    /// How long this action may run before it is terminated.
    ///
    /// `nil` keeps the historical 15-second default, so every action saved
    /// before this field existed behaves exactly as it did. `0` means no
    /// timeout — the Stop button still terminates the whole process tree —
    /// and a positive value is that many seconds. A real developer script
    /// (`swift test`, `brew upgrade`, a backup) needs far more than 15.
    public var timeoutSeconds: Int?

    /// Optional per-action working directory (`~` is expanded at launch time).
    /// `nil` or empty preserves the default inherited working directory.
    public var workingDirectory: String?

    /// The default every action without an explicit choice uses.
    public static let defaultTimeoutSeconds = 15

    /// The timeout to apply, in seconds. `nil` means "run until it finishes".
    public var effectiveTimeoutSeconds: TimeInterval? {
        guard let timeoutSeconds else { return TimeInterval(Self.defaultTimeoutSeconds) }
        if timeoutSeconds > 0 { return TimeInterval(timeoutSeconds) }
        // A negative value is not a duration; the default is safer than either
        // running forever or terminating instantly.
        return timeoutSeconds == 0 ? nil : TimeInterval(Self.defaultTimeoutSeconds)
    }

    public var normalizedWorkingDirectory: String? {
        guard let raw = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return (raw as NSString).expandingTildeInPath
    }

    public var command: String { scriptContent }

    public init(
        id: String,
        name: String,
        systemIcon: String,
        commandType: ScriptCommandType,
        scriptContent: String,
        description: String,
        showNotification: Bool = true,
        timeoutSeconds: Int? = nil,
        workingDirectory: String? = nil
    ) {
        self.id = id
        self.name = name
        self.systemIcon = systemIcon
        self.commandType = commandType
        self.scriptContent = scriptContent
        self.description = description
        self.showNotification = showNotification
        self.timeoutSeconds = timeoutSeconds
        let trimmedDir = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.workingDirectory = (trimmedDir?.isEmpty == false) ? trimmedDir : nil
    }

    enum CodingKeys: String, CodingKey {
        case id, name, systemIcon, commandType, scriptContent, description, showNotification, timeoutSeconds, workingDirectory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        systemIcon = try container.decode(String.self, forKey: .systemIcon)
        commandType = try container.decode(ScriptCommandType.self, forKey: .commandType)
        scriptContent = try container.decode(String.self, forKey: .scriptContent)
        description = try container.decode(String.self, forKey: .description)
        showNotification = try container.decodeIfPresent(Bool.self, forKey: .showNotification) ?? true
        timeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds)
        let rawDir = try container.decodeIfPresent(String.self, forKey: .workingDirectory)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        workingDirectory = (rawDir?.isEmpty == false) ? rawDir : nil
    }
}

/// Bounded log record captured for each Script Runway execution.
public struct ScriptRunRecord: Identifiable, Codable, Equatable, Sendable {
    public static let maximumOutputBytes = 16 * 1024
    public static let maximumRecordsPerAction = 10

    public let id: UUID
    public let actionId: String
    public let actionName: String
    public let timestamp: Date
    public let exitCode: Int32
    public let durationSeconds: TimeInterval
    public let output: String
    public let wasTruncated: Bool
    public let succeeded: Bool

    public init(
        id: UUID = UUID(),
        actionId: String,
        actionName: String,
        timestamp: Date = Date(),
        exitCode: Int32,
        durationSeconds: TimeInterval,
        output: String,
        wasTruncated: Bool,
        succeeded: Bool
    ) {
        self.id = id
        self.actionId = actionId
        self.actionName = actionName
        self.timestamp = timestamp
        self.exitCode = exitCode
        self.durationSeconds = max(durationSeconds, 0)
        self.output = output
        self.wasTruncated = wasTruncated
        self.succeeded = succeeded
    }

    /// Keeps the trailing `maxBytes` of UTF-8 output (aligned to a valid UTF-8
    /// character boundary) so long build logs preserve the final summary/error.
    public nonisolated static func boundedOutput(
        from raw: String,
        alreadyTruncated: Bool = false,
        maxBytes: Int = maximumOutputBytes
    ) -> (text: String, wasTruncated: Bool) {
        let utf8 = raw.utf8
        guard maxBytes > 0, utf8.count > maxBytes else {
            return (raw, alreadyTruncated)
        }
        let dropCount = utf8.count - maxBytes
        var idx = utf8.index(utf8.startIndex, offsetBy: dropCount)
        while idx < utf8.endIndex && (utf8[idx] & 0b1100_0000) == 0b1000_0000 {
            idx = utf8.index(after: idx)
        }
        let tail = String(decoding: utf8[idx...], as: UTF8.self)
        return (tail, true)
    }
}

@Observable
@MainActor
public final class ScriptRunwayService {
    public static let shared = ScriptRunwayService()

    /// Guaranteed baseline PATH when Purah is launched from Finder/Dock and the
    /// login shell probe times out or returns empty.
    public nonisolated static let fallbackLoginShellPATH =
        "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    private nonisolated static let loginShellPATHCache = OSAllocatedUnfairLock<String?>(initialState: nil)

    public var actions: [ScriptActionItem] = []
    public private(set) var lastExecutedActionId: String?

    /// Set of currently running action IDs, enabling concurrent execution of
    /// independent scripts while still preventing duplicate overlapping runs of
    /// the same action.
    public private(set) var runningActionIds: Set<String> = []

    /// Backward-compatible aggregate running state.
    public var isRunning: Bool {
        !runningActionIds.isEmpty
    }

    public var lastOutput: String?
    public var liveStreamingOutput: String = ""
    public private(set) var liveStreamingOutputByActionId: [String: String] = [:]
    public private(set) var lastOutputByActionId: [String: String] = [:]
    public private(set) var runHistoryByActionId: [String: [ScriptRunRecord]] = [:]

    @ObservationIgnored private var activeProcesses: [String: Process] = [:]
    @ObservationIgnored private var actionRunIDs: [String: Int] = [:]
    @ObservationIgnored private var stoppedActionRunIDs: [String: Int] = [:]
    @ObservationIgnored private var nextRunID: Int = 0

    /// Where the action list lives. Injected so a test can own a scratch suite
    /// instead of reading (and rewriting) the person's saved scripts.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.actions = Self.defaultActions()
        loadActions()
    }

    public func isRunning(actionId: String) -> Bool {
        runningActionIds.contains(actionId)
    }

    public func runHistory(for actionId: String) -> [ScriptRunRecord] {
        runHistoryByActionId[actionId] ?? []
    }

    public func latestRunRecord(for actionId: String) -> ScriptRunRecord? {
        runHistoryByActionId[actionId]?.first
    }

    public func clearRunHistory(for actionId: String? = nil) {
        if let actionId {
            runHistoryByActionId.removeValue(forKey: actionId)
        } else {
            runHistoryByActionId.removeAll()
        }
    }

    private func appendRunRecord(_ record: ScriptRunRecord) {
        var list = runHistoryByActionId[record.actionId] ?? []
        list.insert(record, at: 0)
        if list.count > ScriptRunRecord.maximumRecordsPerAction {
            list = Array(list.prefix(ScriptRunRecord.maximumRecordsPerAction))
        }
        runHistoryByActionId[record.actionId] = list
    }

    // MARK: - Login-Shell PATH Resolution

    public nonisolated static func resetCachedLoginShellPATH() {
        loginShellPATHCache.withLock { $0 = nil }
    }

    /// Deduplicates `:`-separated PATH entries while preserving precedence:
    /// login-shell PATH -> inherited process PATH -> macOS Homebrew/system fallback.
    public nonisolated static func mergePATH(
        loginPATH: String?,
        existingPATH: String?,
        fallback: String = fallbackLoginShellPATH
    ) -> String {
        var seen: Set<String> = []
        var merged: [String] = []
        for raw in [loginPATH, existingPATH, fallback] {
            guard let raw else { continue }
            for entry in raw.split(separator: ":") {
                let cleaned = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty, !seen.contains(cleaned) else { continue }
                seen.insert(cleaned)
                merged.append(cleaned)
            }
        }
        return merged.joined(separator: ":")
    }

    /// Resolves and caches the user's login-shell `PATH` once asynchronously off
    /// `@MainActor` (with a bounded timeout and guaranteed Homebrew/system fallback).
    public nonisolated static func resolveLoginShellPATH(
        shellPath: String? = nil,
        timeout: TimeInterval = 1.2,
        probe: (@Sendable (String, TimeInterval) async -> String?)? = nil
    ) async -> String {
        let existing = ProcessInfo.processInfo.environment["PATH"]
        if probe == nil, let cached = loginShellPATHCache.withLock({ $0 }) {
            return cached
        }

        let isTesting = NSClassFromString("XCTest") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.arguments.contains(where: {
                $0.contains("swiftpm-testing-helper") || $0.contains("xctest")
            })

        let resolvedShell: String = {
            let candidate = shellPath ?? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            if let safe = ProcessLaunchSanitizer.executablePath(candidate),
               FileManager.default.isExecutableFile(atPath: safe) {
                return safe
            }
            return "/bin/zsh"
        }()

        let probedPATH: String?
        if let probe {
            probedPATH = await probe(resolvedShell, timeout)
        } else if isTesting {
            // Avoid spawning the developer's interactive login dotfiles during unit tests;
            // explicit `probe:` injections still test login-shell merging deterministically.
            probedPATH = nil
        } else {
            probedPATH = await probeLoginShellPATHOffMain(shell: resolvedShell, timeout: timeout)
        }

        let merged = mergePATH(loginPATH: probedPATH, existingPATH: existing, fallback: fallbackLoginShellPATH)
        if probe == nil {
            loginShellPATHCache.withLock { $0 = merged }
        }
        return merged
    }

    private nonisolated static func probeLoginShellPATHOffMain(
        shell: String,
        timeout: TimeInterval
    ) async -> String? {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            // Fish uses `string join : $PATH`, POSIX/zsh/bash use `printf '%s' "$PATH"`.
            let shellName = (shell as NSString).lastPathComponent
            if shellName == "fish" {
                process.arguments = ["-l", "-c", "string join : $PATH"]
            } else {
                process.arguments = ["-l", "-c", "printf '%s' \"$PATH\""]
            }
            let outPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                return nil
            }

            let timedOut = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await withCheckedContinuation { continuation in
                        final class Once: @unchecked Sendable {
                            var done = false
                            let lock = NSLock()
                        }
                        let once = Once()
                        let finish: @Sendable () -> Void = {
                            once.lock.lock()
                            defer { once.lock.unlock() }
                            if !once.done {
                                once.done = true
                                continuation.resume()
                            }
                        }
                        process.terminationHandler = { _ in finish() }
                        if !process.isRunning { finish() }
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(max(timeout, 0.05)))
                    if process.isRunning {
                        ScriptRunwayService.terminateTree(process)
                        return true
                    }
                    return false
                }
                let first = await group.next() ?? false
                group.cancelAll()
                return first
            }

            guard !timedOut, process.terminationStatus == 0 else {
                return nil
            }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Take the last non-empty line in case a profile script printed a motd.
            let lastLine = output
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .last(where: { !$0.isEmpty })
            guard let lastLine, lastLine.contains("/") else { return nil }
            return lastLine
        }.value
    }

    public func addAction(_ action: ScriptActionItem) {
        actions.append(action)
        saveActions()
    }

    public func removeAction(id: String) {
        actions.removeAll { $0.id == id }
        runHistoryByActionId.removeValue(forKey: id)
        liveStreamingOutputByActionId.removeValue(forKey: id)
        lastOutputByActionId.removeValue(forKey: id)
        saveActions()
    }

    public func updateAction(_ action: ScriptActionItem) {
        if let index = actions.firstIndex(where: { $0.id == action.id }) {
            actions[index] = action
            saveActions()
        }
    }

    public func action(for id: String) -> ScriptActionItem? {
        actions.first { $0.id == id }
    }

    public func resetToDefaults() {
        actions = Self.defaultActions()
        saveActions()
    }

    public func loadActions() {
        guard let data = defaults.data(forKey: Self.actionsDefaultsKey),
              let saved = try? JSONDecoder().decode([ScriptActionItem].self, from: data),
              !saved.isEmpty else {
            return
        }
        self.actions = saved
    }

    public func saveActions() {
        if let data = try? JSONEncoder().encode(actions) {
            defaults.set(data, forKey: Self.actionsDefaultsKey)
        }
    }

    static let actionsDefaultsKey = "purah.runway.actions"

    public nonisolated static func tailNonEmptyLines(from text: String, maxLines: Int = 4) -> String {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    public func stopRunningScript(actionId: String? = nil) {
        let targetIds: [String] = {
            if let actionId {
                return [actionId]
            }
            return Array(runningActionIds.union(activeProcesses.keys))
        }()

        for id in targetIds {
            if let activeRunID = actionRunIDs[id] {
                stoppedActionRunIDs[id] = activeRunID
            }
            nextRunID += 1
            actionRunIDs[id] = nextRunID

            // The shell is not the command. `zsh -c 'a; b'` forks, and a SIGTERM
            // to zsh leaves the running command behind — so "Stop" used to report
            // success while the script kept going. Kill the whole tree.
            if let process = activeProcesses.removeValue(forKey: id), process.isRunning {
                Self.terminateTree(process)
            }
            runningActionIds.remove(id)
            lastOutputByActionId[id] = "Stopped by user"
            liveStreamingOutputByActionId[id] = "Stopped by user"
        }

        if actionId == nil || lastExecutedActionId == actionId {
            lastOutput = "Stopped by user"
            liveStreamingOutput = "Stopped by user"
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
    }

    /// Sends SIGTERM to a process and everything it started, children first,
    /// then SIGKILL to whatever is still there a second later.
    ///
    /// SIGTERM is a request. A command that traps or ignores it kept running,
    /// which also kept the output pipe open — and the reader waited for an EOF
    /// that never came, so "Stop" left the run wedged.
    nonisolated static func terminateTree(_ process: Process) {
        let pid = process.processIdentifier
        for child in descendantPIDs(of: pid).reversed() {
            kill(child, SIGTERM)
        }
        kill(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            guard process.isRunning else { return }
            for child in descendantPIDs(of: pid).reversed() {
                kill(child, SIGKILL)
            }
            kill(pid, SIGKILL)
        }
    }

    nonisolated static func descendantPIDs(of pid: pid_t) -> [pid_t] {
        var result: [pid_t] = []
        var pending: [pid_t] = [pid]
        while let parent = pending.popLast() {
            var buffer = [pid_t](repeating: 0, count: 256)
            let count = buffer.withUnsafeMutableBytes { raw in
                proc_listchildpids(parent, raw.baseAddress, Int32(raw.count))
            }
            guard count > 0 else { continue }
            for child in buffer.prefix(Int(count)) where child > 0 {
                result.append(child)
                pending.append(child)
            }
        }
        return result
    }

    private struct ShellRunOutcome: Sendable {
        let success: Bool
        let tailMessage: String
        let fullOutput: String
        let wasTruncated: Bool
        let exitCode: Int32
    }

    public func executeAction(
        _ action: ScriptActionItem,
        onStreamUpdate: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> (success: Bool, message: String) {
        guard !runningActionIds.contains(action.id) else {
            return (false, "Stop the running script first.")
        }

        let startedAt = Date()
        nextRunID += 1
        let runID = nextRunID
        actionRunIDs[action.id] = runID
        stoppedActionRunIDs.removeValue(forKey: action.id)
        runningActionIds.insert(action.id)
        lastExecutedActionId = action.id
        liveStreamingOutputByActionId[action.id] = ""
        liveStreamingOutput = ""

        defer {
            // A superseded run must not clear the state of a newer run of the same action.
            if actionRunIDs[action.id] == runID {
                activeProcesses.removeValue(forKey: action.id)
                runningActionIds.remove(action.id)
            }
        }

        // Validate optional per-action working directory before launching.
        var workingDirectoryURL: URL? = nil
        if let expandedDir = action.normalizedWorkingDirectory {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expandedDir, isDirectory: &isDir),
                  isDir.boolValue else {
                let errMsg = "Working directory not found: \(expandedDir)"
                let record = ScriptRunRecord(
                    actionId: action.id,
                    actionName: action.name,
                    timestamp: startedAt,
                    exitCode: 1,
                    durationSeconds: Date().timeIntervalSince(startedAt),
                    output: errMsg,
                    wasTruncated: false,
                    succeeded: false
                )
                appendRunRecord(record)
                lastOutputByActionId[action.id] = errMsg
                liveStreamingOutputByActionId[action.id] = errMsg
                if lastExecutedActionId == action.id {
                    lastOutput = errMsg
                    liveStreamingOutput = errMsg
                }
                return (false, errMsg)
            }
            workingDirectoryURL = URL(fileURLWithPath: expandedDir, isDirectory: true)
        }

        let resolvedPATH = await Self.resolveLoginShellPATH()

        let outcome: ShellRunOutcome
        let timeout = action.effectiveTimeoutSeconds
        // Composed here, on the main actor: the command itself runs off-actor,
        // where the localization tables may not be read.
        let notices = Self.runNotices(for: action)
        switch action.commandType {
        case .shell:
            outcome = await runShell(
                actionId: action.id,
                command: action.scriptContent,
                workingDirectoryURL: workingDirectoryURL,
                resolvedPATH: resolvedPATH,
                timeout: timeout,
                timeoutNotice: notices.timeout,
                truncationNotice: notices.truncation,
                runID: runID,
                onStreamUpdate: onStreamUpdate
            )
        case .appleScript:
            outcome = await runAppleScript(
                actionId: action.id,
                script: action.scriptContent,
                workingDirectoryURL: workingDirectoryURL,
                resolvedPATH: resolvedPATH,
                timeout: timeout,
                timeoutNotice: notices.timeout,
                truncationNotice: notices.truncation,
                runID: runID,
                onStreamUpdate: onStreamUpdate
            )
        case .shortcut:
            outcome = await runShortcut(
                actionId: action.id,
                name: action.scriptContent,
                workingDirectoryURL: workingDirectoryURL,
                resolvedPATH: resolvedPATH,
                timeout: timeout,
                timeoutNotice: notices.timeout,
                truncationNotice: notices.truncation,
                runID: runID,
                onStreamUpdate: onStreamUpdate
            )
        }

        let duration = Date().timeIntervalSince(startedAt)
        let stopMessage = "Stopped by user"
        if stoppedActionRunIDs[action.id] == runID {
            let record = ScriptRunRecord(
                actionId: action.id,
                actionName: action.name,
                timestamp: startedAt,
                exitCode: -1,
                durationSeconds: duration,
                output: outcome.fullOutput.isEmpty ? stopMessage : "\(outcome.fullOutput)\n\(stopMessage)",
                wasTruncated: outcome.wasTruncated,
                succeeded: false
            )
            appendRunRecord(record)
            return (false, stopMessage)
        }

        let bounded = ScriptRunRecord.boundedOutput(
            from: outcome.fullOutput.isEmpty ? outcome.tailMessage : outcome.fullOutput,
            alreadyTruncated: outcome.wasTruncated
        )
        let record = ScriptRunRecord(
            actionId: action.id,
            actionName: action.name,
            timestamp: startedAt,
            exitCode: outcome.exitCode,
            durationSeconds: duration,
            output: bounded.text,
            wasTruncated: bounded.wasTruncated,
            succeeded: outcome.success
        )
        appendRunRecord(record)

        // A superseded run of the same action must not overwrite a newer run's output.
        guard actionRunIDs[action.id] == runID else {
            return (outcome.success, outcome.tailMessage)
        }

        lastOutputByActionId[action.id] = outcome.tailMessage
        liveStreamingOutputByActionId[action.id] = outcome.tailMessage
        if lastExecutedActionId == action.id {
            lastOutput = outcome.tailMessage
            liveStreamingOutput = outcome.tailMessage
        }
        return (outcome.success, outcome.tailMessage)
    }

    /// The two sentences a run may end with, resolved while on the main actor.
    @MainActor
    private static func runNotices(for action: ScriptActionItem) -> (timeout: String, truncation: String) {
        let seconds = Int(action.effectiveTimeoutSeconds ?? 0)
        return (
            String(format: "runway.timeoutNotice".localized, seconds),
            "runway.outputTruncated".localized
        )
    }

    private func runShell(
        actionId: String,
        command: String,
        executable: String = "/bin/zsh",
        argv: [String]? = nil,
        workingDirectoryURL: URL? = nil,
        resolvedPATH: String,
        timeout: TimeInterval?,
        timeoutNotice: String,
        truncationNotice: String,
        runID: Int,
        onStreamUpdate: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> ShellRunOutcome {
        let sanitizedCommand = ProcessLaunchSanitizer.argument(command)
        let sanitizedArgv = argv.map(ProcessLaunchSanitizer.argumentList)
        guard let sanitizedExecutable = ProcessLaunchSanitizer.executablePath(executable) else {
            return ShellRunOutcome(
                success: false,
                tailMessage: "interpreter path is invalid",
                fullOutput: "interpreter path is invalid",
                wasTruncated: false,
                exitCode: 127
            )
        }

        let head = sanitizedCommand.split(separator: " ").first.map(String.init) ?? ""
        DiagnosticLogger.shared.info(
            "ScriptRunway",
            "Executing shell command (\(sanitizedCommand.count) chars, head: \(head))"
        )
        let task = Process()
        task.launchPath = sanitizedExecutable
        // `argv` lets a caller run a tool directly. Shelling out to do it means
        // quoting whatever the tool takes, and a shortcut named `Daily "Standup"`
        // then fails with a shell error instead of running.
        task.arguments = sanitizedArgv ?? ["-c", sanitizedCommand]
        if let workingDirectoryURL {
            task.currentDirectoryURL = workingDirectoryURL
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = resolvedPATH
        task.environment = env

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        self.activeProcesses[actionId] = task

        final class StreamAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()
            private var lastEmit = Date.distantPast
            private var droppedEarlierOutput = false

            /// Only the tail is ever shown or returned, so an old script that
            /// prints megabytes must not keep all of them in memory.
            private static let window = 64 * 1024
            private static let emitInterval: TimeInterval = 0.1

            /// Whether the buffer dropped older bytes. The final message says
            /// so instead of presenting a partial log as the whole run.
            var wasTruncated: Bool {
                lock.lock()
                defer { lock.unlock() }
                return droppedEarlierOutput
            }

            func append(_ data: Data) -> String {
                lock.lock()
                defer { lock.unlock() }
                buffer.append(data)
                if buffer.count > Self.window {
                    buffer.removeFirst(buffer.count - Self.window)
                    droppedEarlierOutput = true
                }
                // Lossy on purpose: one invalid byte (a script that cats a
                // binary) made the strict decoder return "" forever after.
                return String(decoding: buffer, as: UTF8.self)
            }

            /// True at most ten times a second, so a chatty script cannot turn
            /// every chunk into a main-actor hop.
            func shouldEmit() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                let now = Date()
                guard now.timeIntervalSince(lastEmit) >= Self.emitInterval else { return false }
                lastEmit = now
                return true
            }

            func fullText() -> String {
                lock.lock()
                defer { lock.unlock() }
                return String(decoding: buffer, as: UTF8.self)
            }
        }

        let accumulator = StreamAccumulator()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let fullString = accumulator.append(chunk)
            guard accumulator.shouldEmit() else { return }
            let tail = ScriptRunwayService.tailNonEmptyLines(from: fullString, maxLines: 4)
            guard !tail.isEmpty else { return }
            Task { @MainActor [weak self] in
                // Output from a run that has been superseded or stopped belongs
                // to nobody's panel.
                guard let self = self,
                      self.actionRunIDs[actionId] == runID,
                      self.stoppedActionRunIDs[actionId] != runID else { return }
                self.liveStreamingOutputByActionId[actionId] = tail
                self.lastOutputByActionId[actionId] = tail
                if self.lastExecutedActionId == actionId {
                    self.liveStreamingOutput = tail
                    self.lastOutput = tail
                }
                onStreamUpdate?(tail)
            }
        }

        return await Task.detached(priority: .userInitiated) {
            do {
                try task.run()

                let didTimeout = await withTaskGroup(of: Bool.self) { group in
                    group.addTask {
                        await withCheckedContinuation { continuation in
                            final class ResumeState: @unchecked Sendable {
                                var hasResumed = false
                                let lock = NSLock()
                            }
                            let state = ResumeState()
                            let resumeOnce: @Sendable () -> Void = {
                                state.lock.lock()
                                defer { state.lock.unlock() }
                                if !state.hasResumed {
                                    state.hasResumed = true
                                    continuation.resume()
                                }
                            }
                            task.terminationHandler = { _ in
                                resumeOnce()
                            }
                            if !task.isRunning {
                                resumeOnce()
                            }
                        }
                        return false
                    }
                    // No limit: the process's own termination is the only thing
                    // that can end the wait, which is what "No limit" promises.
                    if let timeout {
                        group.addTask {
                            try? await Task.sleep(for: .seconds(timeout))
                            if task.isRunning {
                                // Same reason as Stop: the shell is not the command.
                                ScriptRunwayService.terminateTree(task)
                                return true
                            }
                            return false
                        }
                    }
                    let first = await group.next() ?? false
                    group.cancelAll()
                    return first
                }

                pipe.fileHandleForReading.readabilityHandler = nil
                // `readDataToEndOfFile` waits for every writer to close. A
                // command that backgrounded a child leaves that child holding
                // this pipe open after the script is gone, so there is no EOF
                // to wait for and the run never finishes. Drain what is there,
                // with a deadline.
                let fd = pipe.fileHandleForReading.fileDescriptor
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                let drainDeadline = Date().addingTimeInterval(1)
                var buffer = [UInt8](repeating: 0, count: 8192)
                while Date() < drainDeadline {
                    let count = read(fd, &buffer, buffer.count)
                    if count > 0 {
                        _ = accumulator.append(Data(buffer[0..<count]))
                    } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK) {
                        break
                    } else {
                        usleep(10_000)
                    }
                }

                let rawOutput = accumulator.fullText()
                if didTimeout {
                    let seconds = Int(timeout ?? 0)
                    DiagnosticLogger.shared.error("ScriptRunway", "Shell command timed out after \(seconds)s (\(command.count) chars, head: \(head))")
                    let fullTimeoutText = rawOutput.isEmpty ? timeoutNotice : "\(rawOutput)\n\(timeoutNotice)"
                    return ShellRunOutcome(
                        success: false,
                        tailMessage: timeoutNotice,
                        fullOutput: fullTimeoutText,
                        wasTruncated: accumulator.wasTruncated,
                        exitCode: 124
                    )
                }

                let tailOutput = ScriptRunwayService.tailNonEmptyLines(from: rawOutput, maxLines: 4)
                let exitCode = task.terminationStatus
                let success = (exitCode == 0)
                let body = success
                    ? (tailOutput.isEmpty ? "Success" : tailOutput)
                    : (tailOutput.isEmpty ? "Failed (exit code \(exitCode))" : tailOutput)
                // A flooded log is a tail, not the whole run. Say so, or the
                // last four lines read as the complete output.
                let msg = accumulator.wasTruncated ? truncationNotice + "\n" + body : body
                DiagnosticLogger.shared.info("ScriptRunway", "Shell command result: \(success ? "Success" : "Failed")")
                return ShellRunOutcome(
                    success: success,
                    tailMessage: msg,
                    fullOutput: rawOutput.isEmpty ? body : rawOutput,
                    wasTruncated: accumulator.wasTruncated,
                    exitCode: exitCode
                )
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                DiagnosticLogger.shared.error("ScriptRunway", "Process error: \(error.localizedDescription)")
                let errMsg = "Process error: \(error.localizedDescription)"
                return ShellRunOutcome(
                    success: false,
                    tailMessage: errMsg,
                    fullOutput: errMsg,
                    wasTruncated: false,
                    exitCode: 1
                )
            }
        }.value
    }

    private func runAppleScript(
        actionId: String,
        script: String,
        workingDirectoryURL: URL?,
        resolvedPATH: String,
        timeout: TimeInterval?,
        timeoutNotice: String,
        truncationNotice: String,
        runID: Int,
        onStreamUpdate: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> ShellRunOutcome {
        DiagnosticLogger.shared.info("ScriptRunway", "Executing AppleScript via osascript (\(script.count) chars)")
        return await runShell(
            actionId: actionId,
            command: script,
            executable: "/usr/bin/osascript",
            argv: ["-e", script],
            workingDirectoryURL: workingDirectoryURL,
            resolvedPATH: resolvedPATH,
            timeout: timeout,
            timeoutNotice: timeoutNotice,
            truncationNotice: truncationNotice,
            runID: runID,
            onStreamUpdate: onStreamUpdate
        )
    }

    private func runShortcut(
        actionId: String,
        name: String,
        workingDirectoryURL: URL?,
        resolvedPATH: String,
        timeout: TimeInterval?,
        timeoutNotice: String,
        truncationNotice: String,
        runID: Int,
        onStreamUpdate: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> ShellRunOutcome {
        // Straight to `shortcuts` with the name as one argument: no shell, so
        // no quoting. The `command` string is only what the log line shows.
        return await runShell(
            actionId: actionId,
            command: "/usr/bin/shortcuts run \(name)",
            executable: "/usr/bin/shortcuts",
            argv: ["run", name],
            workingDirectoryURL: workingDirectoryURL,
            resolvedPATH: resolvedPATH,
            timeout: timeout,
            timeoutNotice: timeoutNotice,
            truncationNotice: truncationNotice,
            runID: runID,
            onStreamUpdate: onStreamUpdate
        )
    }

    public static func defaultActions() -> [ScriptActionItem] {
        [
            ScriptActionItem(
                id: "flush-dns",
                name: "Flush DNS Cache",
                systemIcon: "network",
                commandType: .shell,
                scriptContent: "dscacheutil -flushcache; killall -HUP mDNSResponder",
                description: "Flush and reset local macOS DNS resolver cache"
            ),
            ScriptActionItem(
                id: "empty-trash",
                name: "Empty Trash",
                systemIcon: "trash.fill",
                commandType: .appleScript,
                scriptContent: "tell application \"Finder\" to empty trash",
                description: "Permanently empty all items in Trash"
            ),
            ScriptActionItem(
                id: "toggle-dark",
                name: "Toggle Dark Mode",
                systemIcon: "circle.lefthalf.filled",
                commandType: .appleScript,
                scriptContent: "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode",
                description: "Switch between macOS Dark and Light appearance"
            ),
            ScriptActionItem(
                id: "relaunch-finder",
                name: "Relaunch Finder",
                systemIcon: "arrow.clockwise",
                commandType: .shell,
                scriptContent: "killall Finder",
                description: "Relaunch Finder process to refresh desktop state"
            )
        ]
    }
}
