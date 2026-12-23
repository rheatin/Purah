// Sources/PurahUI/Plugins/States/TerminalPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import Combine
import PurahCore

@Observable
@MainActor
public final class TerminalPluginState: Sendable {
    public var fontFamily: String
    public var fontSize: Double
    public var scrollbackLines: Int
    public let storage: any PurahPluginStorage
    @ObservationIgnored public let suggestionService: CommandSuggestionService
    @ObservationIgnored public weak var boundStore: PurahWorkspaceStore?
    @ObservationIgnored private var processRunningCancellable: AnyCancellable?
    @ObservationIgnored private var diagnosticTask: Task<Void, Never>?

    // MARK: - Multi-Turn `???` Diagnostic Session State
    public var diagnosticTurns: [TerminalDiagnosticTurn] = []
    public var isDiagnosticLoading: Bool = false
    public var diagnosticError: String? = nil
    public var isDiagnosticCollapsed: Bool = false
    public var diagnosticFollowUpInput: String = ""
    public var lastDiagnosticCwd: String? = nil
    public var lastDiagnosticPath: String? = nil
    @ObservationIgnored private var lastFailedFollowUpQuery: String? = nil

    public var shellName: String {
        TerminalManager.shared.shellName
    }

    public var isProcessRunning: Bool {
        TerminalManager.shared.isProcessRunning
    }

    /// Whether a command is executing right now, as reported by the shell's
    /// `preexec`/`precmd` pair.
    public private(set) var isCommandRunning: Bool = false

    /// Structured result of the most recent completed command (command, exit code, duration).
    public private(set) var lastCommandCompletion: TerminalCommandCompletion?

    /// True when the latest unacknowledged background command exited with non-zero status.
    public private(set) var hasFailedCompletionAlert: Bool = false

    /// Called from the shell bridge; never a view.
    public func setCommandRunning(_ running: Bool) {
        guard isCommandRunning != running else { return }
        isCommandRunning = running
    }

    public func recordCompletion(_ completion: TerminalCommandCompletion, drawerIsClosed: Bool) {
        lastCommandCompletion = completion
        if drawerIsClosed {
            hasFailedCompletionAlert = !completion.isSuccess
        } else {
            hasFailedCompletionAlert = false
        }
    }

    public func clearCompletionAlertState() {
        hasFailedCompletionAlert = false
    }

    /// The size a fresh install starts at, and what the header's font menu
    /// resets to. Was written out twice; a reset button makes it three.
    public static let defaultFontSize: Double = 11.5
    public static let fontSizeRange: ClosedRange<Double> = 9.0...22.0
    public static let scrollbackPresets: [Int] = [2_000, 5_000, 10_000, 20_000]

    @discardableResult
    public func adjustFontSize(by delta: Double) -> Double {
        let stepped = ((fontSize + delta) * 2.0).rounded() / 2.0
        let clamped = min(max(stepped, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
        fontSize = clamped
        boundStore?._terminalFontSize = clamped
        save()
        return clamped
    }

    @discardableResult
    public func resetFontSize() -> Double {
        fontSize = Self.defaultFontSize
        boundStore?._terminalFontSize = Self.defaultFontSize
        save()
        return fontSize
    }

    public init(
        storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "terminal"),
        suggestionService: CommandSuggestionService = .shared
    ) {
        self.storage = storage
        self.suggestionService = suggestionService
        self.fontFamily = storage.string(forKey: "fontFamily") ?? "Auto (Nerd Font)"
        let savedSize = storage.double(forKey: "fontSize")
        self.fontSize = savedSize > 0 ? savedSize : Self.defaultFontSize
        let savedScrollback = storage.int(forKey: "scrollbackLines")
        self.scrollbackLines = savedScrollback > 0
            ? TerminalManager.clampedScrollbackLines(savedScrollback)
            : TerminalManager.defaultScrollbackLines
    }

    public func load() {
        if let font = storage.string(forKey: "fontFamily"), !font.isEmpty {
            self.fontFamily = font
        }
        let size = storage.double(forKey: "fontSize")
        if size > 0 {
            self.fontSize = size
        }
        let savedScrollback = storage.int(forKey: "scrollbackLines")
        if savedScrollback > 0 {
            self.scrollbackLines = TerminalManager.clampedScrollbackLines(savedScrollback)
        }
    }

    public func save() {
        storage.set(fontFamily, forKey: "fontFamily")
        storage.set(fontSize, forKey: "fontSize")
        storage.set(TerminalManager.clampedScrollbackLines(scrollbackLines), forKey: "scrollbackLines")
    }

    public func restartShell(palette: ThemePalette = ThemePalette.palette(for: .native)) {
        TerminalManager.shared.restartShell(
            fontFamily: fontFamily,
            fontSize: CGFloat(fontSize),
            palette: palette
        )
    }

    public func clearScreen() {
        TerminalManager.shared.clearScreen()
    }

    public func clearActiveTab() {
        clearScreen()
    }

    public func sendInterrupt() {
        TerminalManager.shared.sendInterrupt()
    }

    // MARK: - Warp-style `???` Multi-Turn Diagnostic Session

    public func handleShellDiagnosticRequested(
        query: String,
        lastCommand: String?,
        exitStatus: Int?,
        cwd: String?,
        path: String?
    ) {
        diagnosticTask?.cancel()
        diagnosticTask = nil
        diagnosticTurns = []
        lastFailedFollowUpQuery = nil
        lastDiagnosticCwd = cwd
        lastDiagnosticPath = path
        isDiagnosticLoading = true
        diagnosticError = nil
        isDiagnosticCollapsed = false
    }

    public func handleShellDiagnosticCompleted(
        query: String,
        lastCommand: String?,
        exitStatus: Int?,
        cwd: String?,
        path: String?,
        result: Result<CommandSuggestion, Error>
    ) {
        isDiagnosticLoading = false
        lastDiagnosticCwd = cwd
        lastDiagnosticPath = path
        isDiagnosticCollapsed = false
        switch result {
        case .success(let suggestion):
            diagnosticError = nil
            diagnosticTurns.append(
                TerminalDiagnosticTurn(
                    userQuery: query,
                    lastCommand: lastCommand,
                    exitStatus: exitStatus,
                    suggestion: suggestion
                )
            )
        case .failure(let error):
            diagnosticError = error.localizedDescription
        }
    }

    @discardableResult
    public func startInteractiveDiagnosticFromUI() -> Task<Void, Never> {
        diagnosticTask?.cancel()
        let lastCommand = lastCommandCompletion?.command
        let exitStatus = lastCommandCompletion.map { Int($0.exitCode) }
        let cwd = TerminalManager.shared.activeTabCurrentDirectory ?? NSHomeDirectory()
        let path = ProcessInfo.processInfo.environment["PATH"]

        diagnosticTurns = []
        lastFailedFollowUpQuery = nil
        lastDiagnosticCwd = cwd
        lastDiagnosticPath = path
        isDiagnosticLoading = true
        diagnosticError = nil
        isDiagnosticCollapsed = false

        let service = suggestionService
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let recentOutput = await TerminalShellIntegration.terminalTail?()
            guard !Task.isCancelled else { return }
            do {
                let suggestion = try await service.suggest(
                    mode: .explain,
                    description: "",
                    workingDirectory: cwd,
                    lastCommand: lastCommand,
                    lastExitStatus: exitStatus.map(Int32.init),
                    pathList: path,
                    recentOutput: recentOutput
                )
                guard !Task.isCancelled else { return }
                self.diagnosticTurns.append(
                    TerminalDiagnosticTurn(
                        userQuery: "",
                        lastCommand: lastCommand,
                        exitStatus: exitStatus,
                        suggestion: suggestion
                    )
                )
                self.isDiagnosticLoading = false
                if !suggestion.command.isEmpty {
                    self.stageCommandInTerminal(suggestion.command)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.isDiagnosticLoading = false
                self.diagnosticError = error.localizedDescription
            }
        }
        diagnosticTask = task
        return task
    }

    @discardableResult
    public func sendDiagnosticFollowUp() -> Task<Void, Never>? {
        let trimmed = diagnosticFollowUpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isDiagnosticLoading else { return nil }
        diagnosticFollowUpInput = ""
        return runDiagnosticFollowUp(query: trimmed)
    }

    @discardableResult
    public func retryLastDiagnostic() -> Task<Void, Never>? {
        guard !isDiagnosticLoading else { return nil }
        if let failedFollowUp = lastFailedFollowUpQuery {
            return runDiagnosticFollowUp(query: failedFollowUp)
        }
        return startInteractiveDiagnosticFromUI()
    }

    private func runDiagnosticFollowUp(query: String) -> Task<Void, Never> {
        diagnosticTask?.cancel()
        lastFailedFollowUpQuery = nil
        isDiagnosticLoading = true
        diagnosticError = nil
        isDiagnosticCollapsed = false

        let turnsSnapshot = diagnosticTurns
        let cwd = lastDiagnosticCwd ?? TerminalManager.shared.activeTabCurrentDirectory ?? NSHomeDirectory()
        let path = lastDiagnosticPath ?? ProcessInfo.processInfo.environment["PATH"]
        let lastCommand = turnsSnapshot.last?.lastCommand ?? lastCommandCompletion?.command
        let exitStatus = turnsSnapshot.last?.exitStatus ?? lastCommandCompletion.map { Int($0.exitCode) }
        let service = suggestionService

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let recentOutput = await TerminalShellIntegration.terminalTail?()
            guard !Task.isCancelled else { return }
            do {
                let suggestion = try await service.diagnoseFollowUp(
                    turns: turnsSnapshot,
                    followUp: query,
                    cwd: cwd,
                    path: path,
                    recentOutput: recentOutput
                )
                guard !Task.isCancelled else { return }
                self.diagnosticTurns.append(
                    TerminalDiagnosticTurn(
                        userQuery: query,
                        lastCommand: lastCommand,
                        exitStatus: exitStatus,
                        suggestion: suggestion
                    )
                )
                self.isDiagnosticLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                self.lastFailedFollowUpQuery = query
                self.isDiagnosticLoading = false
                self.diagnosticError = error.localizedDescription
            }
        }
        diagnosticTask = task
        return task
    }

    public func stageCommandInTerminal(_ command: String) {
        let trimmed = command
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        TerminalManager.shared.stageCommandOnPrompt(trimmed)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    @discardableResult
    public func handoffDiagnosticToAIAssistant(store: PurahWorkspaceStore) -> Bool {
        let summary = Self.formattedDiagnosticHandoffPrompt(
            turns: diagnosticTurns,
            cwd: lastDiagnosticCwd ?? TerminalManager.shared.activeTabCurrentDirectory,
            completion: lastCommandCompletion
        )
        guard !summary.isEmpty else { return false }
        return PurahHandoffRouter.deliver(
            .text(summary, sourcePluginId: "terminal"),
            from: "terminal",
            toPluginId: "ai",
            targetId: "ask",
            store: store
        )
    }

    public static func formattedDiagnosticHandoffPrompt(
        turns: [TerminalDiagnosticTurn],
        cwd: String?,
        completion: TerminalCommandCompletion?
    ) -> String {
        guard !turns.isEmpty else { return "" }
        var lines: [String] = ["[\("terminal.diag.handoffBanner".localized)]"]
        if let cwd, !cwd.isEmpty {
            lines.append("Working directory: \(cwd)")
        }
        if let lastCmd = turns.first?.lastCommand ?? completion?.command, !lastCmd.isEmpty {
            let statusPart = (turns.first?.exitStatus ?? completion.map { Int($0.exitCode) })
                .map { " (exit \($0))" } ?? ""
            lines.append("Last command: `\(lastCmd)`\(statusPart)")
        }
        for (idx, turn) in turns.enumerated() {
            lines.append("")
            let q = turn.userQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if idx == 0 && q.isEmpty {
                lines.append("Turn 1 (???):")
            } else {
                lines.append("Turn \(idx + 1): \(q)")
            }
            if !turn.suggestion.explanation.isEmpty {
                lines.append("Diagnosis: \(turn.suggestion.explanation)")
            }
            for (sIdx, step) in turn.suggestion.steps.enumerated() {
                if let cmd = step.command, !cmd.isEmpty {
                    lines.append("\(sIdx + 1). \(step.text) (`\(cmd)`)")
                } else {
                    lines.append("\(sIdx + 1). [Manual] \(step.text)")
                }
            }
            if !turn.suggestion.command.isEmpty,
               !turn.suggestion.steps.contains(where: { $0.command == turn.suggestion.command }) {
                lines.append("Suggested command: `\(turn.suggestion.command)`")
            }
        }
        return lines.joined(separator: "\n")
    }

    public func clearDiagnosticSession() {
        diagnosticTask?.cancel()
        diagnosticTask = nil
        diagnosticTurns = []
        isDiagnosticLoading = false
        diagnosticError = nil
        isDiagnosticCollapsed = false
        diagnosticFollowUpInput = ""
        lastFailedFollowUpQuery = nil
    }

    public func mount(store: PurahWorkspaceStore) {
        self.boundStore = store
        processRunningCancellable?.cancel()
        processRunningCancellable = TerminalManager.shared.$isProcessRunning
            .removeDuplicates()
            .sink { [weak self] isRunning in
                guard !isRunning else { return }
                MainActor.assumeIsolated {
                    self?.setCommandRunning(false)
                }
            }
        if !store._terminalFontFamily.isEmpty {
            self.fontFamily = store._terminalFontFamily
        }
        if store._terminalFontSize > 0 {
            self.fontSize = store._terminalFontSize
        }
    }

    public func unmount(store: PurahWorkspaceStore) {
        diagnosticTask?.cancel()
        diagnosticTask = nil
        processRunningCancellable?.cancel()
        processRunningCancellable = nil
        isCommandRunning = false
        TerminalManager.shared.stopProcess()
        save()
        if boundStore === store {
            boundStore = nil
        }
    }
}
