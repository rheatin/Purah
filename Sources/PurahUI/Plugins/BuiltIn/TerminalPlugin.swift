import SwiftUI
import AppKit
import PurahCore
import UniformTypeIdentifiers

public struct TerminalPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "terminal",
        displayName: "Terminal",
        systemIcon: "apple.terminal.fill",
        author: "Project Purah",
        version: "0.1.0",
        description: "Persistent background terminal and command shell",
        defaultEdge: .left,
        preferredZone: .goldenAction,
        ergonomicWeight: 35.0,
        minLengthRatio: 0.20,
        defaultColorHex: "#00F5D4",
        defaultDrawerWidth: 520.0,
        permissions: [.shellExecution],
        supportsAlerts: true,
        alertStyle: .subtleGlow
    )

    public let state: TerminalPluginState
    public let terminalManager: TerminalManager

    public init(
        state: TerminalPluginState = TerminalPluginState(),
        terminalManager: TerminalManager = .shared
    ) {
        self.state = state
        self.terminalManager = terminalManager
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        .solid(color: context.accentColor, hasContent: true)
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(PersistentTerminalDrawerView(state: state, store: context.store))
    }

    public func makeHeaderAccessoryView(context: PurahPluginContext) -> AnyView? {
        AnyView(TerminalHeaderAccessoryView(state: state, color: context.accentColor))
    }

    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        AnyView(TerminalHeaderTrailingToolbarView(state: state, store: context.store))
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(TerminalPluginSettingsView(state: state, store: store))
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
        terminalManager.scrollbackLines = state.scrollbackLines
        TerminalShellIntegration.onCommandStarted = { [weak state, weak terminalManager] in
            Task { @MainActor in
                state?.setCommandRunning(true)
                terminalManager?.isForegroundCommandRunning = true
            }
        }
        TerminalShellIntegration.onCommandCompletionResult = { [weak store, weak state, weak terminalManager] completion in
            Task { @MainActor in
                state?.setCommandRunning(false)
                terminalManager?.isForegroundCommandRunning = false
                Self.handleCommandCompletion(completion, state: state, store: store)
            }
        }
        TerminalShellIntegration.onDiagnosticRequested = { [weak state] query, lastCommand, exitStatus, cwd, path in
            state?.handleShellDiagnosticRequested(
                query: query,
                lastCommand: lastCommand,
                exitStatus: exitStatus,
                cwd: cwd,
                path: path
            )
        }
        TerminalShellIntegration.onDiagnosticCompleted = { [weak state] query, lastCommand, exitStatus, cwd, path, result in
            state?.handleShellDiagnosticCompleted(
                query: query,
                lastCommand: lastCommand,
                exitStatus: exitStatus,
                cwd: cwd,
                path: path,
                result: result
            )
        }
    }

    /// Processes a completed shell command, distinguishing success vs failure
    /// alerts when the Terminal drawer is closed.
    public static func handleCommandCompletion(
        _ completion: TerminalCommandCompletion,
        state: TerminalPluginState?,
        store: PurahWorkspaceStore?
    ) {
        let isDrawerClosed: Bool = {
            guard let store else { return false }
            return store.activeDrawerPodId != "terminal" && !store.isItemPinned(id: "terminal")
        }()
        state?.recordCompletion(completion, drawerIsClosed: isDrawerClosed)
        guard isDrawerClosed, let store else { return }
        store.triggerAlert(id: "terminal")
        if store.isAlertChannelEnabled(.toast, forPodId: "terminal") {
            if completion.isSuccess {
                let message = String(
                    format: "terminal.done.success".localized,
                    completion.command,
                    completion.formattedDuration
                )
                store.onToast?(message, "checkmark.circle.fill")
            } else {
                let message = String(
                    format: "terminal.done.failed".localized,
                    completion.command,
                    Int(completion.exitCode),
                    completion.formattedDuration
                )
                if let warningToast = store.onCapacityWarningToast {
                    warningToast(message)
                } else {
                    store.onToast?(message, "exclamationmark.triangle.fill")
                }
            }
        }
    }

    public func dynamicBarColor(context: PurahPluginContext) -> Color? {
        if state.hasFailedCompletionAlert {
            return ThemeManager.shared.palette.dangerAccent
        }
        return nil
    }

    public func acknowledgeAllAlerts(context: PurahPluginContext) {
        state.clearCompletionAlertState()
    }

    /// A running shell command is the pod's work; the host renders the sweep.
    public func activity(store: PurahWorkspaceStore) -> PurahPodActivity {
        state.isCommandRunning ? .working : .idle
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        TerminalShellIntegration.onCommandCompletion = nil
        TerminalShellIntegration.onCommandCompletionResult = nil
        TerminalShellIntegration.onCommandStarted = nil
        TerminalShellIntegration.onDiagnosticRequested = nil
        TerminalShellIntegration.onDiagnosticCompleted = nil
        terminalManager.isForegroundCommandRunning = false
        state.unmount(store: store)
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        120.0
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        280.0
    }

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        520.0
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 420.0, maximum: 560.0)
    }

    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        context.performHaptic(.alignment)
        context.requestExpand()
    }

    public var handoffTargets: [PurahHandoffTarget] {
        [
            PurahHandoffTarget(
                id: "send",
                title: "handoff.target.send_to_terminal".localized,
                systemImage: "apple.terminal",
                acceptedKinds: [.file, .text, .url],
                autoExpandDrawer: true
            )
        ]
    }

    /// Formats a handoff payload for safe terminal insertion.
    ///
    /// Interior CR/LF characters are collapsed to single spaces so multiline text
    /// pasted from another pod can never auto-execute earlier lines as shell commands.
    public static func formattedHandoffCommand(for payload: PurahHandoffPayload) -> String? {
        switch payload.kind {
        case .file:
            guard let paths = payload.filePaths, !paths.isEmpty else { return nil }
            if paths.count == 1 {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: paths[0], isDirectory: &isDir), isDir.boolValue {
                    return "cd \(TerminalManager.shellEscapedPath(paths[0]))\n"
                }
                return TerminalManager.shellEscapedPath(paths[0]) + " "
            }
            return paths.map { TerminalManager.shellEscapedPath($0) }.joined(separator: " ") + " "
        case .text, .url:
            guard let text = payload.displayText else { return nil }
            let flattened = text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return flattened.isEmpty ? nil : flattened
        case .image, .color:
            return nil
        }
    }

    public func receiveHandoff(
        _ payload: PurahHandoffPayload,
        targetId: String,
        context: PurahPluginContext
    ) -> Bool {
        guard targetId == "send",
              let formatted = Self.formattedHandoffCommand(for: payload) else {
            return false
        }
        terminalManager.sendOrEnqueueHandoff(formatted)
        return true
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let shell = terminalManager.shellName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedShell = shell.isEmpty ? state.shellName : shell
        let tabCount = max(terminalManager.tabs.count, state.isProcessRunning ? 1 : 0)
        let cwd = terminalManager.activeTabCurrentDirectory?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var summaryParts = ["shell: \(resolvedShell)", "\(tabCount) tab(s)"]
        if let cwd, !cwd.isEmpty {
            summaryParts.append("cwd: \(cwd)")
        }

        var items: [String] = []
        if let cwd, !cwd.isEmpty {
            items.append("Working directory: \(cwd)")
        }
        if let last = state.lastCommandCompletion {
            items.append("Last command: `\(last.command)` (exit \(last.exitCode), \(last.formattedDuration))")
        }
        if let buffer = terminalManager.recentSanitizedBufferText(maxLines: 30, maxChars: 2_400) {
            let bufferLines = buffer
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .suffix(8)
            for line in bufferLines {
                items.append("Output: \(line)")
            }
        }

        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "Terminal",
            summary: summaryParts.joined(separator: " · "),
            items: items
        )
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        [
            PurahAIActionDescriptor(
                actionId: "stage_command",
                podId: manifest.id,
                title: "Stage Terminal Command",
                description: "Stage a single-line shell command onto the Terminal prompt without executing it",
                parameters: [
                    PurahAIActionParameter(name: "command", type: "string", description: "Shell command to stage on the prompt", required: true)
                ],
                parametersHint: "command (required)",
                requiresApproval: false
            )
        ]
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        guard actionId == "stage_command" else {
            return .failure("Unknown Terminal action '\(actionId)'.")
        }
        let command = (parameters["command"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            return .failure("Terminal command staging requires a non-empty 'command'.")
        }
        terminalManager.stageCommandOnPrompt(command)
        return .success("Staged command on Terminal prompt.")
    }
}

public struct TerminalPluginSettingsView: View {
    public let state: TerminalPluginState
    public let store: PurahWorkspaceStore
    @Environment(\.colorScheme) private var colorScheme
    /// Mirrors the persisted preference so the toggle repaints; the shell reads
    /// `UserDefaults` when it launches, not this view.
    @State private var isCommandSuggestEnabled = TerminalShellIntegration.isEnabled
    private var manager: TerminalManager {
        TerminalManager.shared
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    private var availableFonts: [String] {
        TerminalFontManager.availableFamilies()
    }

    public init(state: TerminalPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "terminal") as? TerminalPlugin)?.state ?? TerminalPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Card 1: Typography & Nerd Font Engine
            PurahPluginSettingsCard(
                title: "Typography & Nerd Font Engine",
                subtitle: "Configure monospace terminal font and glyph cascading",
                icon: "textformat.size",
                iconColor: palette.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("terminal.fontFamily".localized)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                        Spacer()
                        PurahDropdown(
                            entries: availableFonts.map { fontName in
                                .item(PurahDropdownItem(
                                    id: fontName,
                                    title: fontName,
                                    isSelected: state.fontFamily == fontName,
                                    showsCheckmark: false,
                                    action: {
                                        state.fontFamily = fontName
                                        state.save()
                                        store._terminalFontFamily = fontName
                                        store.savePersistentState()
                                    }
                                ))
                            },
                            presentation: .popover(),
                            panelWidth: 220
                        ) {
                            HStack(spacing: 5) {
                                Text(state.fontFamily)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundColor(palette.primaryAccent)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(tokens.hudPrimaryInk.opacity(0.04))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                    .stroke(palette.borderColor.opacity(0.25), lineWidth: 0.8)
                            )
                        }
                    }

                    Text("terminal.nerdFontNote".localized)
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("terminal.fontSize".localized)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                            Spacer()
                            Text("\(String(format: "%.1f", state.fontSize)) pt")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.primaryAccent)
                        }

                        Slider(value: Binding(
                            get: { state.fontSize },
                            set: {
                                state.fontSize = $0
                                state.save()
                                store._terminalFontSize = $0
                                store.savePersistentState()
                            }
                        ), in: 9.0...20.0, step: 0.5)
                        .accessibilityLabel("terminal.fontSize".localized)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("terminal.scrollback.title".localized)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                            Spacer()
                            Text(String(format: "terminal.scrollback.lines".localized, state.scrollbackLines))
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.primaryAccent)
                        }

                        HStack(spacing: 6) {
                            ForEach(TerminalPluginState.scrollbackPresets, id: \.self) { lines in
                                let isSelected = state.scrollbackLines == lines
                                Button {
                                    state.scrollbackLines = lines
                                    state.save()
                                    manager.scrollbackLines = lines
                                } label: {
                                    Text("\(lines)")
                                        .font(.system(size: 10, weight: isSelected ? .bold : .medium, design: .monospaced))
                                        .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .fill(isSelected ? palette.primaryAccent.opacity(0.14) : tokens.hudPrimaryInk.opacity(0.03))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .stroke(isSelected ? palette.primaryAccent : palette.borderColor.opacity(0.25), lineWidth: isSelected ? 1.2 : 0.8)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Card 2: Persistent Shell Session
            PurahPluginSettingsCard(
                title: "Persistent Shell Session",
                subtitle: "PTY subprocess execution and GPU buffer lifecycle",
                icon: "apple.terminal.fill",
                iconColor: tokens.successAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(state.isProcessRunning ? tokens.successAccent : tokens.dangerAccent)
                            .frame(width: 8, height: 8)

                        Text(state.shellName.uppercased())
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.primaryAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.primaryAccent.opacity(0.12))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))

                        Text(state.isProcessRunning ? "Active & Running (Metal GPU)" : "Exited")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundColor(tokens.hudSecondaryInk)

                        Spacer()
                    }
                    .padding(8)
                    .background(tokens.hudPrimaryInk.opacity(0.03))
                    .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                            .stroke(palette.borderColor.opacity(0.2), lineWidth: 0.8)
                    )

                    HStack(spacing: 8) {
                        Button {
                            state.restartShell(palette: ThemePalette.palette(for: .native))
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10))
                                Text("terminal.restartShell".localized)
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(tokens.hudPrimaryInk.opacity(0.05))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                    .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)

                        PurahClearButton(
                            title: "Clear Output Buffer",
                            icon: "trash.fill",
                            isCompact: false,
                            helpText: "Clear active terminal scrollback buffer"
                        ) {
                            state.clearActiveTab()
                        }

                        Spacer()
                    }
                }
            }

            // Card 3: Natural-Language Commands (`??`)
            PurahPluginSettingsCard(
                title: "terminal.suggest.title".localized,
                subtitle: "terminal.suggest.subtitle".localized,
                icon: "text.line.last.and.arrowtriangle.forward",
                iconColor: palette.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(
                        get: { isCommandSuggestEnabled },
                        set: { newValue in
                            isCommandSuggestEnabled = newValue
                            UserDefaults.standard.set(newValue, forKey: TerminalShellIntegration.defaultsKey)
                        }
                    )) {
                        Text("terminal.suggest.toggle".localized)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Text("terminal.suggest.note".localized)
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - Clipboard Sidecar Plugin

