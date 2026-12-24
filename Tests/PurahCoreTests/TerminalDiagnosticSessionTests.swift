// Tests/PurahCoreTests/TerminalDiagnosticSessionTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

private final class LockedDiagnosticPayloads: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []

    @discardableResult
    func appendAndCount(_ value: String) -> Int {
        lock.lock()
        bodies.append(value)
        let count = bodies.count
        lock.unlock()
        return count
    }

    var snapshot: [String] {
        lock.lock()
        let copy = bodies
        lock.unlock()
        return copy
    }
}

@Suite("Wave 1.5 · Warp-style Terminal ??? Multi-Turn Diagnostic Session", .serialized)
@MainActor
struct TerminalDiagnosticSessionTests {

    private func tmpOutputDirectory() -> URL {
        if let raw = ProcessInfo.processInfo.environment["TMPDIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    // MARK: - 1. CommandSuggestionParser `.explain` vs `.suggest`

    @Test("CommandSuggestionParser parses manual + command steps in explain mode and classifies risk locally")
    func testExplainParserManualAndCommandSteps() throws {
        let json = """
        {
          "explanation": "PostgreSQL is not listening on port 5432, or local network permission is disabled.",
          "command": "lsof -i :5432",
          "steps": [
            {"text": "Enable Local Network permission for Purah in System Settings -> Privacy & Security.", "command": null},
            {"text": "Check whether anything is currently bound to port 5432.", "command": "lsof -i :5432"},
            {"text": "Restart the local service with elevated privileges if stopped.", "command": "sudo brew services restart postgresql@16"}
          ]
        }
        """

        let suggestion = try #require(CommandSuggestionParser.parse(json, allowEmptyCommand: true))
        #expect(suggestion.explanation.contains("PostgreSQL"))
        #expect(suggestion.command == "lsof -i :5432")
        #expect(suggestion.risk == .safe)
        #expect(suggestion.steps.count == 3)

        // Manual step keeps command == nil and risk == nil
        #expect(suggestion.steps[0].command == nil)
        #expect(suggestion.steps[0].risk == nil)
        #expect(suggestion.steps[0].text.contains("Local Network"))

        // Command steps classify risk locally via CommandRiskClassifier
        #expect(suggestion.steps[1].command == "lsof -i :5432")
        #expect(suggestion.steps[1].risk == .safe)
        #expect(suggestion.steps[2].command == "sudo brew services restart postgresql@16")
        #expect(suggestion.steps[2].risk == .dangerous)
    }

    @Test("Explain mode allows empty primary command for purely manual fixes while suggest mode rejects empty command")
    func testExplainAllowsEmptyCommandWhileSuggestRejectsIt() throws {
        let manualOnlyJSON = """
        {
          "explanation": "GitHub rejected the push because your SSH public key is not added to your account.",
          "command": "",
          "steps": [
            {"text": "Open GitHub Settings -> SSH and GPG keys in your browser and add ~/.ssh/id_ed25519.pub.", "command": null},
            {"text": "Update DB_PORT=5432 inside .env before retrying.", "command": ""}
          ]
        }
        """

        // `.explain` (`allowEmptyCommand: true`) accepts empty command when explanation or steps exist.
        let explainParsed = try #require(CommandSuggestionParser.parse(manualOnlyJSON, allowEmptyCommand: true))
        #expect(explainParsed.command.isEmpty)
        #expect(explainParsed.explanation.contains("SSH public key"))
        #expect(explainParsed.steps.count == 2)
        #expect(explainParsed.steps.allSatisfy { $0.command == nil && $0.risk == nil })
        #expect(explainParsed.risk == .safe)

        // `.suggest` (`allowEmptyCommand: false`, i.e., `??`) strictly rejects empty command!
        #expect(CommandSuggestionParser.parse(manualOnlyJSON, allowEmptyCommand: false) == nil)
        #expect(CommandSuggestionParser.parse(manualOnlyJSON) == nil)
    }

    @Test("CommandSuggestionService skips CommandBinaryProbe when explain mode returns manual-only empty command")
    func testServiceExplainManualOnlySkipsBinaryProbe() async throws {
        let suiteName = TestDefaults.uniqueName("diag_manual_only")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_diag_manual", defaults: defaults)
        storage.set(AIProviderKind.httpOpenAI.rawValue, forKey: "selectedProvider")
        storage.set("https://api.openai.com/v1", forKey: "openAIBaseURL")
        storage.set("gpt-4o-mini", forKey: "openAIModel")
        let secrets = InMemorySecretStore()
        secrets.setSecret("sk-diag-test", forKey: "ai.openAIAPIKey")

        let assistant = AIAssistantService(httpDataTransport: { request in
            let sse = """
            data: {"model":"gpt-4o-mini","choices":[{"delta":{"content":"{\\"explanation\\": \\"Toggle Local Network permission in System Settings.\\", \\"command\\": \\"\\", \\"steps\\": [{\\"text\\": \\"Open System Settings -> Privacy & Security -> Local Network.\\", \\"command\\": null}]}"}}]}

            data: [DONE]

            """
            return (
                Data(sse.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            )
        })

        let service = CommandSuggestionService(storage: storage, secretStore: secrets, assistant: assistant)
        let suggestion = try await service.suggest(
            mode: .explain,
            description: "why did curl fail",
            workingDirectory: "/tmp",
            lastCommand: "curl http://localhost:8080",
            lastExitStatus: 7
        )

        #expect(suggestion.command.isEmpty)
        #expect(suggestion.explanation.contains("Local Network"))
        #expect(suggestion.steps.count == 1)
        #expect(suggestion.steps[0].command == nil)
    }

    // MARK: - 2. Shell Integration Script Guards

    @Test("Zsh, Bash, and Fish suggestion scripts guard empty command before staging onto prompt")
    func testShellScriptsGuardEmptyCommand() throws {
        let zsh = ZshSuggestionIntegration.zshrc
        #expect(zsh.contains(#"if [[ -z "$command" && -z "$explanation" ]]; then"#))
        #expect(zsh.contains(#"if [[ -n "$command" ]]; then"#))
        let printZRange = try #require(zsh.range(of: #"print -z -- "$command""#))
        let guardRange = try #require(zsh.range(of: #"if [[ -n "$command" ]]; then"#))
        #expect(guardRange.upperBound < printZRange.lowerBound)

        let bash = BashSuggestionIntegration.bashrc
        #expect(bash.contains(#"if [[ -z "$second_line" && -z "$third_line" ]]; then"#))
        #expect(bash.contains(#"if [[ -n "$second_line" ]]; then"#))

        let fish = FishSuggestionIntegration.fishScript
        #expect(fish.contains(#"if test -n "$cmd_line""#))

        // Verify generated .zshrc still parses cleanly in /bin/zsh -n
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-diag-zshrc-\(UUID().uuidString).zsh")
        try zsh.write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-n", tmp.path]
        process.standardInput = FileHandle.nullDevice
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    // MARK: - 3. Multi-Turn TerminalPluginState Diagnostic Session Flow

    @Test("TerminalPluginState runs initial ??? diagnosis, multi-turn follow-up without overwriting prompt, explicit staging, collapse, and handoff")
    func testMultiTurnDiagnosticSessionFlow() async throws {
        let suiteName = TestDefaults.uniqueName("diag_session_flow")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let aiStorage = ScopedPluginStorage(pluginId: "ai_diag_flow", defaults: defaults)
        aiStorage.set(AIProviderKind.httpOpenAI.rawValue, forKey: "selectedProvider")
        aiStorage.set("https://api.openai.com/v1", forKey: "openAIBaseURL")
        aiStorage.set("gpt-4o-mini", forKey: "openAIModel")
        let secrets = InMemorySecretStore()
        secrets.setSecret("sk-diag-flow", forKey: "ai.openAIAPIKey")

        let capturedRequests = LockedDiagnosticPayloads()
        let assistant = AIAssistantService(httpDataTransport: { request in
            let bodyText = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let turn = capturedRequests.appendAndCount(bodyText)
            let jsonContent: String
            if turn == 1 {
                jsonContent = #"{"explanation": "Port 5432 is not accepting TCP connections.", "command": "lsof -i :5432", "steps": [{"text": "Verify DB_PORT=5432 in .env.", "command": null}, {"text": "Inspect processes listening on port 5432.", "command": "lsof -i :5432"}]}"#
            } else {
                jsonContent = #"{"explanation": "HTTP 403 indicates your API token lacks write scope.", "command": "gh auth status", "steps": [{"text": "Regenerate token in Dashboard -> Developer Settings with write:packages scope.", "command": null}, {"text": "Verify active CLI auth scopes.", "command": "gh auth status"}]}"#
            }
            let escaped = jsonContent
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let sse = """
            data: {"model":"gpt-4o-mini","choices":[{"delta":{"content":"\(escaped)"}}]}

            data: [DONE]

            """
            return (
                Data(sse.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            )
        })

        let suggestionService = CommandSuggestionService(
            storage: aiStorage,
            secretStore: secrets,
            assistant: assistant
        )
        let termStorage = ScopedPluginStorage(pluginId: "terminal_diag_flow", defaults: defaults)
        let state = TerminalPluginState(storage: termStorage, suggestionService: suggestionService)

        // Intercept TerminalManager deliveries without spawning a PTY.
        let manager = TerminalManager.shared
        let savedHandler = manager.handoffDeliveryHandler
        let savedTail = TerminalShellIntegration.terminalTail
        var stagedCommands: [String] = []
        manager.handoffDeliveryHandler = { stagedCommands.append($0) }
        if manager.tabs.isEmpty {
            _ = manager.createNewTab(focus: false)
        }
        TerminalShellIntegration.terminalTail = {
            "psql: error: connection to server at \"localhost\" (::1), port 5432 failed: Connection refused"
        }
        defer {
            manager.handoffDeliveryHandler = savedHandler
            manager.clearPendingHandoffCommands()
            manager.stopProcess()
            TerminalShellIntegration.terminalTail = savedTail
        }

        state.recordCompletion(
            TerminalCommandCompletion(command: "psql -h localhost -p 5432", exitCode: 2, durationMs: 120),
            drawerIsClosed: false
        )

        // 1. Initial `???` trigger from UI footer stages primary command (without `\n`).
        await state.startInteractiveDiagnosticFromUI().value
        #expect(state.isDiagnosticLoading == false)
        #expect(state.diagnosticError == nil)
        #expect(state.diagnosticTurns.count == 1)
        #expect(state.diagnosticTurns[0].suggestion.steps.count == 2)
        #expect(stagedCommands == ["lsof -i :5432"])
        #expect(!stagedCommands[0].contains("\n"))

        // 2. Multi-turn follow-up appends Turn 2 and does NOT automatically overwrite prompt.
        state.diagnosticFollowUpInput = "改完还是报 403 怎么办"
        let followUpTask = try #require(state.sendDiagnosticFollowUp())
        await followUpTask.value
        #expect(state.diagnosticFollowUpInput.isEmpty)
        #expect(state.diagnosticTurns.count == 2)
        #expect(state.diagnosticTurns[1].userQuery == "改完还是报 403 怎么办")
        #expect(state.diagnosticTurns[1].suggestion.explanation.contains("403"))
        #expect(stagedCommands.count == 1, "Follow-up must not overwrite the prompt until user clicks Insert")

        // Second request carried turn 1 context + follow-up query.
        let requests = capturedRequests.snapshot
        #expect(requests.count == 2)
        #expect(requests[1].contains("Port 5432 is not accepting TCP connections"))
        #expect(requests[1].contains("改完还是报 403 怎么办"))

        // 3. Explicit `[填入终端]` click stages step command without newline.
        state.stageCommandInTerminal("gh auth status\n")
        #expect(stagedCommands == ["lsof -i :5432", "gh auth status"])

        // 4. Handoff formatter produces structured multi-turn summary for AI Assistant.
        let handoffPrompt = TerminalPluginState.formattedDiagnosticHandoffPrompt(
            turns: state.diagnosticTurns,
            cwd: "/Users/char/Repos/Purah",
            completion: state.lastCommandCompletion
        )
        #expect(handoffPrompt.contains("psql -h localhost -p 5432"))
        #expect(handoffPrompt.contains("[Manual] Verify DB_PORT=5432 in .env."))
        #expect(handoffPrompt.contains("改完还是报 403 怎么办"))
        #expect(handoffPrompt.contains("gh auth status"))

        // 5. Collapse and dismiss reset cleanly.
        state.isDiagnosticCollapsed = true
        #expect(state.isDiagnosticCollapsed == true)
        state.clearDiagnosticSession()
        #expect(state.diagnosticTurns.isEmpty)
        #expect(state.isDiagnosticCollapsed == false)
        #expect(state.diagnosticError == nil)
    }

    // MARK: - 4. UI Layout Bounds & Snapshot Test (520pt Dark & 420pt Light)

    @Test("PersistentTerminalDrawerView with multi-turn TerminalDiagnosticCardView renders cleanly at 520pt Dark and 420pt Light")
    func testDiagnosticCardUILayoutAndVisualSnapshots() throws {
        let suiteName = TestDefaults.uniqueName("diag_ui_snap")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let termStorage = ScopedPluginStorage(pluginId: "terminal_diag_ui", defaults: defaults)
        let state = TerminalPluginState(storage: termStorage)

        let manager = TerminalManager.shared
        if manager.tabs.isEmpty {
            _ = manager.createNewTab(focus: false)
        }
        manager.isProcessRunning = true
        manager.terminalView?.feed(text: "$ npm run deploy\r\nerror: EACCES permission denied /usr/local/lib\r\n")
        defer {
            manager.isProcessRunning = false
            manager.stopProcess()
        }

        state.recordCompletion(
            TerminalCommandCompletion(command: "npm run deploy", exitCode: 1, durationMs: 420),
            drawerIsClosed: false
        )
        state.lastDiagnosticCwd = "/Users/char/Repos/Purah"

        let turn1 = TerminalDiagnosticTurn(
            userQuery: "",
            lastCommand: "npm run deploy",
            exitStatus: 1,
            suggestion: CommandSuggestion(
                command: "lsof -i :5432",
                explanation: "Local PostgreSQL is stopped or Purah lacks Local Network access.",
                risk: .safe,
                steps: [
                    DiagnosticStep(
                        id: "s1",
                        text: "Open System Settings → Privacy & Security → Local Network and enable Purah.",
                        command: nil
                    ),
                    DiagnosticStep(
                        id: "s2",
                        text: "Check whether PostgreSQL is listening on port 5432.",
                        command: "lsof -i :5432"
                    )
                ]
            )
        )
        let turn2 = TerminalDiagnosticTurn(
            userQuery: "改完权限后还是报 403 怎么办？",
            lastCommand: "npm run deploy",
            exitStatus: 1,
            suggestion: CommandSuggestion(
                command: "rm -rf ~/.npm/_cacache",
                explanation: "Your npm token lacks publish scope or cached credentials are stale.",
                risk: .caution,
                steps: [
                    DiagnosticStep(
                        id: "s3",
                        text: "Clear stale local npm cache before re-authenticating.",
                        command: "rm -rf ~/.npm/_cacache"
                    )
                ]
            )
        )
        state.diagnosticTurns = [turn1, turn2]

        let outDir = tmpOutputDirectory()
        let dark520 = outDir.appendingPathComponent("wave1_5_terminal_diag_520_dark.png")
        let light420 = outDir.appendingPathComponent("wave1_5_terminal_diag_420_light.png")

        try renderAndVerify(
            PersistentTerminalDrawerView(state: state, store: store),
            size: CGSize(width: 520, height: 340),
            isDark: true,
            outputURL: dark520
        )
        try renderAndVerify(
            PersistentTerminalDrawerView(state: state, store: store),
            size: CGSize(width: 420, height: 340),
            isDark: false,
            outputURL: light420
        )

        #expect(FileManager.default.fileExists(atPath: dark520.path))
        #expect(FileManager.default.fileExists(atPath: light420.path))
        print("WAVE1_5_SNAPSHOT_PNGS: \(dark520.path) | \(light420.path)")
    }

    @Test("Wave 6 UI Snapshot: Terminal Diagnostic Card with standalone manual step + 55+ char command at 420pt Light")
    func testWave6LongCommandAndManualStepLightSnapshot() throws {
        let suiteName = TestDefaults.uniqueName("wave6_diag_longcmd")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let previousLanguage = LocalizationManager.shared.currentLanguage
        defer { LocalizationManager.shared.currentLanguage = previousLanguage }
        LocalizationManager.shared.currentLanguage = .chinese

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let termStorage = ScopedPluginStorage(pluginId: "terminal_wave6_diag", defaults: defaults)
        let state = TerminalPluginState(storage: termStorage)

        let manager = TerminalManager.shared
        if manager.tabs.isEmpty {
            _ = manager.createNewTab(focus: false)
        }
        manager.isProcessRunning = true
        manager.terminalView?.feed(text: "$ npm run deploy --workspace=purah-cloud\r\nerror: EACCES permission denied /usr/local/lib/node_modules\r\n")
        defer {
            manager.isProcessRunning = false
            manager.stopProcess()
        }

        let longFailedCmd = "npm run deploy --workspace=@purah/cloud-sync --registry=https://registry.npmjs.org"
        let longCautionCmd = "rm -rf ~/.npm/_cacache && npm cache verify --loglevel=verbose"
        #expect(longCautionCmd.count >= 55)
        #expect(CommandRiskClassifier.classify(longCautionCmd) == .caution)

        state.recordCompletion(
            TerminalCommandCompletion(command: longFailedCmd, exitCode: 1, durationMs: 420),
            drawerIsClosed: false
        )
        state.lastDiagnosticCwd = "/Users/char/Repos/Purah"

        let turn1 = TerminalDiagnosticTurn(
            userQuery: "",
            lastCommand: longFailedCmd,
            exitStatus: 1,
            suggestion: CommandSuggestion(
                command: longCautionCmd,
                explanation: "Stale npm cache or missing Local Network access prevented the deploy.",
                risk: .caution,
                steps: [
                    DiagnosticStep(
                        id: "w6-manual",
                        text: "Open System Settings → Privacy & Security → Local Network and enable Purah.",
                        command: nil
                    ),
                    DiagnosticStep(
                        id: "w6-longcmd",
                        text: "Clear stale npm cache and verify package store integrity.",
                        command: longCautionCmd
                    )
                ]
            )
        )
        state.diagnosticTurns = [turn1]

        let outDir = URL(fileURLWithPath: "/Users/char/.optimus/tmp/ses_-e5efd5f1933ffe9o2yjnuQ7Dw", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let wave6URL = outDir.appendingPathComponent("wave6_terminal_diag_longcmd_420_light.png")

        try renderAndVerify(
            PersistentTerminalDrawerView(state: state, store: store),
            size: CGSize(width: 420, height: 380),
            isDark: false,
            outputURL: wave6URL
        )

        #expect(FileManager.default.fileExists(atPath: wave6URL.path))
        let byteSize = (try FileManager.default.attributesOfItem(atPath: wave6URL.path)[.size] as? Int) ?? 0
        #expect(byteSize > 1000)
    }

    private func renderAndVerify<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool,
        outputURL: URL
    ) throws {
        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let colorScheme: ColorScheme = isDark ? .dark : .light
        let surfaceTokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let rootView = view
            .padding(8)
            .background(surfaceTokens.surface1)
            .environment(\.colorScheme, colorScheme)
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
