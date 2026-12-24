// Sources/PurahUI/DrawerPanels/PersistentTerminalDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct PersistentTerminalDrawerView: View {
    @Bindable public var state: TerminalPluginState
    public let store: PurahWorkspaceStore

    @ObservedObject private var manager = TerminalManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Resolved when the drawer opens, not per render: it reads the AI plugin's
    /// settings and, for an HTTP provider, the secrets file.
    @State private var aiAvailability: AIAssistantAvailability?

    private var hasDiagnosticCard: Bool {
        !state.diagnosticTurns.isEmpty || state.isDiagnosticLoading || state.diagnosticError != nil
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var terminalColor: Color {
        palette.podInkColor(for: "terminal", store: store, colorScheme: colorScheme)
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
        VStack(alignment: .leading, spacing: 4) {
            if manager.isSearchPresented {
                TerminalSearchBarView(
                    manager: manager,
                    accentColor: terminalColor
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // In-Screen Interactive SwiftTerm Terminal (GPU Accelerated, TrueColor, Starship Support)
            SwiftTermRepresentable(
                fontFamily: state.fontFamily,
                fontSize: state.fontSize,
                scrollbackLines: state.scrollbackLines,
                palette: palette,
                isDark: colorScheme == .dark,
                store: store
            )
            .clipShape(RoundedRectangle(cornerRadius: PurahItemRhythm.rowCornerRadius, style: .continuous))
            .overlay(
                // Was a 0.3 border around a 6pt box — together with the
                // terminal's own dark fill it read as a separate window. With
                // the fill gone this is only a hairline, so the drawer's own
                // corner shows.
                RoundedRectangle(cornerRadius: PurahItemRhythm.rowCornerRadius, style: .continuous)
                    .stroke(palette.borderColor.opacity(0.12), lineWidth: 0.8)
            )
            .frame(maxHeight: .infinity)

            if hasDiagnosticCard {
                TerminalDiagnosticCardView(
                    state: state,
                    store: store,
                    terminalColor: terminalColor
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if !manager.isProcessRunning && !manager.tabs.isEmpty {
                exitedSessionRecoveryBanner
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // One line: what the two commands are, and whether the AI behind
            // them can answer. The ⌘C/⌘V/⇥ boilerplate that used to sit here
            // told people things they already knew, in the space where status
            // belongs.
            HStack(spacing: 4) {
                if TerminalShellIntegration.isEnabled {
                    // Advertises `??` where it is needed, and clicking it types
                    // the two characters, so the reminder is also the way in.
                    Button {
                        manager.beginNaturalLanguageCommand()
                    } label: {
                        Text("terminal.suggest.hint".localized)
                            .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(terminalColor.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                    .disabled(!manager.isProcessRunning)
                    .help("terminal.suggest.tooltip".localized)
                    .accessibilityLabel("terminal.suggest.hint".localized)

                    Text("·")
                        .font(.system(size: 7.5, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))

                    // Clicking `???` launches the Warp-style diagnostic card
                    // immediately using the latest failed command & screen tail.
                    Button {
                        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.surfaceSoft, reduceMotion: reduceMotion)) {
                            _ = state.startInteractiveDiagnosticFromUI()
                        }
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        Text("terminal.suggest.explainHint".localized)
                            .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(terminalColor.opacity(0.9))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled((!manager.isProcessRunning && state.lastCommandCompletion == nil) || state.isDiagnosticLoading)
                    .help("terminal.diag.triggerHelp".localized)
                    .accessibilityLabel("terminal.diag.triggerHelp".localized)
                }

                Spacer()

                if let completion = state.lastCommandCompletion, !state.isCommandRunning {
                    let statusColor = completion.isSuccess ? tokens.successAccent : tokens.dangerAccent
                    HStack(spacing: 2.5) {
                        Image(systemName: completion.isSuccess ? "checkmark" : "xmark")
                            .font(.system(size: 6.5, weight: .bold))
                        Text(
                            completion.isSuccess
                                ? completion.formattedDuration
                                : "exit \(completion.exitCode) · \(completion.formattedDuration)"
                        )
                            .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .foregroundColor(statusColor.adaptiveInk(for: colorScheme))
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(statusColor.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: min(CGFloat(tokens.geometry.controlRadius), 4), style: .continuous))
                    .help(completion.command)
                }

                if let aiAvailability {
                    Button {
                        store.openPluginSettings(id: "ai")
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: aiAvailability.provider.systemIcon)
                                .font(.system(size: 8, weight: .medium))
                                .foregroundColor(aiIconColor(aiAvailability))
                            aiStateDot(aiAvailability.state)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(aiHelpText(aiAvailability))
                    .accessibilityLabel(aiHelpText(aiAvailability))
                }
            }
            .padding(.horizontal, 2)
        }
        .task(id: AIHTTPReachabilityTracker.shared.revision) {
            aiAvailability = .current()
        }
    }

    private var exitedSessionRecoveryBanner: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let warningInk = tokens.warningAccent.adaptiveInk(for: colorScheme)
        return HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(warningInk)
            Text(UtilityPodCopy.text("terminal.sessionExited", "Shell session ended"))
                .font(tokens.bodyFont(size: 9, weight: .semibold))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                manager.restartShell(
                    fontFamily: state.fontFamily,
                    fontSize: CGFloat(state.fontSize),
                    palette: palette
                )
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 8, weight: .bold))
                    Text("terminal.restartShell".localized)
                        .font(tokens.bodyFont(size: 8.5, weight: .bold))
                }
                .foregroundColor(warningInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(tokens.warningAccent.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
            }
            .buttonStyle(.tactile)
            .fixedSize()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.warningAccent.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .strokeBorder(tokens.warningAccent.opacity(0.32), lineWidth: 0.7)
        )
    }

    // MARK: - AI status

    /// Which AI answers `??`, and whether it can — read from the same settings
    /// the AI Assistant drawer uses, so the two cannot disagree.
    private func aiHelpText(_ availability: AIAssistantAvailability) -> String {
        let stateText: String
        switch availability.state {
        case .ready: stateText = "ai.settings.available".localized
        case .configuredUnverified: stateText = "ai.status.configured".localized
        case .unreachable: stateText = "ai.status.unreachable".localized
        case .unavailable: stateText = "ai.settings.unavailableOnThisMac".localized
        }
        var text = "\(availability.provider.displayName) · \(stateText)"
        if let detail = availability.detail, !detail.isEmpty {
            text += "\n\(detail)"
        }
        return text
    }

    private func aiIconColor(_ availability: AIAssistantAvailability) -> Color {
        switch availability.state {
        case .ready:
            return availability.provider == .appleIntelligence
                ? palette.secondaryAccent
                : terminalColor.opacity(0.9)
        case .configuredUnverified:
            return terminalColor.opacity(0.7)
        case .unreachable:
            return tokens.dangerAccent.adaptiveInk(for: colorScheme)
        case .unavailable:
            return tokens.warningAccent.adaptiveInk(for: colorScheme)
        }
    }

    /// Filled green when verified, hollow when only configured, red when the
    /// last request failed, orange when known to be unusable.
    @ViewBuilder
    private func aiStateDot(_ state: AIAssistantAvailabilityState) -> some View {
        Group {
            switch state {
            case .ready:
                Circle().fill(tokens.successAccent.adaptiveInk(for: colorScheme))
            case .configuredUnverified:
                Circle().stroke(tokens.hudSecondaryInk.opacity(0.8), lineWidth: 0.9)
            case .unreachable:
                Circle().fill(tokens.dangerAccent.adaptiveInk(for: colorScheme))
            case .unavailable:
                Circle().fill(tokens.warningAccent.adaptiveInk(for: colorScheme))
            }
        }
        .frame(width: 5, height: 5)
    }
}

public struct TerminalHeaderAccessoryView: View {
    public let state: TerminalPluginState
    public let color: Color
    @ObservedObject private var manager = TerminalManager.shared
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(state: TerminalPluginState, color: Color) {
        self.state = state
        self.color = color
    }

    public var body: some View {
        PurahHeaderGroup {
            if manager.tabs.isEmpty {
                PurahHeaderChip(tint: color, isSelected: true) {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(manager.isProcessRunning ? tokens.successAccent : tokens.dangerAccent)
                            .frame(width: 4.5, height: 4.5)
                        Text("\(manager.shellName) 1")
                            .font(.system(size: PurahHeaderMetrics.pillFontSize, weight: .bold, design: .monospaced))
                    }
                }
            } else {
                ForEach(Array(manager.tabs.enumerated()), id: \.element.id) { index, tab in
                    let isActive = (tab.id == manager.activeTabId)
                    let tabHelp = "\(tab.currentDirectory ?? tab.displayTitle) (⌘\(index + 1))"
                    PurahHeaderChip(tint: color, isSelected: isActive) {
                        HStack(spacing: 3) {
                            Button {
                                manager.selectTab(id: tab.id)
                                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                            } label: {
                                HStack(spacing: 3) {
                                    if isActive {
                                        Circle()
                                            .fill((tab.isRunning || manager.isProcessRunning) ? tokens.successAccent : tokens.dangerAccent)
                                            .frame(width: 4.5, height: 4.5)
                                    }
                                    Text(tab.displayTitle)
                                        .font(.system(size: PurahHeaderMetrics.pillFontSize,
                                                      weight: isActive ? .bold : .medium,
                                                      design: .monospaced))
                                        .lineLimit(1)
                                }
                                .foregroundColor(isActive ? color : tokens.hudSecondaryInk)
                                // The gap between the dot and the title is
                                // part of the target, not dead space.
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(tabHelp)

                            if manager.tabs.count > 1 {
                                Button {
                                    manager.closeTab(id: tab.id)
                                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 6.5, weight: .bold))
                                        .foregroundColor(isActive ? color.opacity(0.85) : tokens.hudSecondaryInk.opacity(0.75))
                                        // A 6.5pt glyph is not a click target.
                                        .frame(width: 10, height: 12)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("help.closeTab".localized)
                                .accessibilityLabel("help.closeTab".localized)
                            }
                        }
                    }
                }
            }

            if manager.tabs.count < TerminalManager.maxTabsCount {
                PurahHeaderButton(
                    systemImage: "plus",
                    help: "help.newTerminalTab".localized,
                    tint: color,
                    isEmphasized: true
                ) {
                    manager.createNewTab()
                    manager.startShellProcess()
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            }
        }
    }
}

public struct TerminalHeaderTrailingToolbarView: View {
    public let state: TerminalPluginState
    public let store: PurahWorkspaceStore
    @ObservedObject private var manager = TerminalManager.shared
    private var palette: ThemePalette { ThemeManager.shared.palette }

    public init(state: TerminalPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = state.boundStore ?? store
    }

    public var body: some View {
        PurahHeaderGroup {
            PurahHeaderButton(
                systemImage: "magnifyingglass",
                help: "terminal.search.help".localized,
                isActive: manager.isSearchPresented
            ) {
                if manager.isSearchPresented {
                    manager.closeSearch()
                } else {
                    manager.openSearch()
                }
            }

            PurahHeaderButton(systemImage: "folder.badge.gearshape", help: "help.cdToFinder".localized) {
                if manager.cdToFrontmostFinderDirectory() != nil {
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
                manager.focusTerminal()
            }

            TerminalFontSizeButton(state: state)

            PurahHeaderButton(systemImage: "arrow.clockwise", help: "help.restartShellSession".localized) {
                manager.restartShell(
                    fontFamily: state.fontFamily,
                    fontSize: CGFloat(state.fontSize),
                    palette: palette
                )
            }
        }
    }
}

// MARK: - Header Font Size

/// A dragged slider, not "smaller / larger / reset" in a menu.
///
/// Choosing a size from three discrete steps means guessing and re-opening the
/// menu; the terminal behind the popover resizes as the slider moves, so the
/// control shows its own answer.
///
/// Neutral colours, like the buttons beside it: a size that differs from the
/// default is not a state worth flagging, and an accent-tinted glyph in the
/// header reads as a warning.
struct TerminalFontSizeButton: View {
    let state: TerminalPluginState

    @State private var isShowing = false

    var body: some View {
        PurahHeaderButton(
            systemImage: "textformat.size",
            help: "terminal.fontSize".localized
        ) {
            isShowing.toggle()
        }
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            TerminalFontSizePanel(state: state)
        }
    }
}

private struct TerminalFontSizePanel: View {
    @Bindable var state: TerminalPluginState

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var isDefault: Bool {
        state.fontSize == TerminalPluginState.defaultFontSize
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("terminal.fontSize".localized)
                    .font(tokens.bodyFont(size: 10, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)

                Spacer(minLength: 0)

                Text(String(format: "%.1f pt", state.fontSize))
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .contentTransition(.numericText())
            }

            HStack(spacing: 7) {
                Text("A")
                    .font(tokens.bodyFont(size: 9, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))

                Slider(value: $state.fontSize, in: 9...22, step: 0.5)
                .controlSize(.small)
                .accessibilityLabel("terminal.fontSize".localized)
                .accessibilityValue(String(format: "%.1f pt", state.fontSize))

                Text("A")
                    .font(tokens.bodyFont(size: 13, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
            }

            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button {
                    state.fontSize = TerminalPluginState.defaultFontSize
                    state.save()
                } label: {
                    Text("terminal.fontReset".localized)
                        .font(.system(size: 9, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundColor(isDefault ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudSecondaryInk)
                .disabled(isDefault)
            }
        }
        .padding(12)
        .frame(width: 224)
        .onDisappear { state.save() }
    }
}

// MARK: - In-Drawer Terminal Buffer Search Bar (`⌘F`)

private struct TerminalSearchBarView: View {
    @ObservedObject var manager: TerminalManager
    let accentColor: Color
    @FocusState private var isQueryFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var countLabel: String {
        guard !manager.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        guard !manager.searchMatches.isEmpty else { return "0/0" }
        return "\(manager.activeSearchMatchIndex + 1)/\(manager.searchMatches.count)"
    }

    var body: some View {
        let queryBinding = Binding<String>(
            get: { manager.searchQuery },
            set: { manager.updateSearchQuery($0) }
        )

        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(accentColor)

            TextField("terminal.search.placeholder".localized, text: queryBinding)
                .textFieldStyle(.plain)
                .font(tokens.monoFont(size: 10, weight: .regular))
                .focused($isQueryFocused)
                .onSubmit {
                    manager.nextSearchMatch()
                }

            if !countLabel.isEmpty {
                Text(countLabel)
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(manager.searchMatches.isEmpty ? tokens.dangerAccent : tokens.hudSecondaryInk)
                    .layoutPriority(1)
            }

            if !manager.searchQuery.isEmpty {
                Button {
                    manager.updateSearchQuery("")
                    isQueryFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 8.5))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help("help.clearSearch".localized)
                .accessibilityLabel("help.clearSearch".localized)
            }

            Button {
                manager.previousSearchMatch()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 16, height: 14)
            }
            .buttonStyle(.plain)
            .disabled(manager.searchMatches.isEmpty)
            .help("terminal.search.previous".localized)
            .accessibilityLabel("terminal.search.previous".localized)

            Button {
                manager.nextSearchMatch()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 16, height: 14)
            }
            .buttonStyle(.plain)
            .disabled(manager.searchMatches.isEmpty)
            .help("terminal.search.next".localized)
            .accessibilityLabel("terminal.search.next".localized)

            Button {
                manager.closeSearch()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 16, height: 14)
            }
            .buttonStyle(.plain)
            .help("terminal.search.close".localized)
            .accessibilityLabel("terminal.search.close".localized)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .purahRecessedWell(
            cornerRadius: CGFloat(tokens.geometry.controlRadius),
            isFocused: isQueryFocused,
            accentColor: accentColor
        )
        .purahAutoFocusTextField(trigger: manager.searchFocusNonce, selectAll: true)
        .onAppear {
            isQueryFocused = true
        }
        .onChange(of: manager.searchFocusNonce) { _, _ in
            isQueryFocused = true
        }
        .onExitCommand {
            manager.closeSearch()
        }
    }
}

// MARK: - Warp-style Multi-Turn `???` Diagnostic Card

public struct TerminalDiagnosticCardView: View {
    @Bindable public var state: TerminalPluginState
    public let store: PurahWorkspaceStore
    public let terminalColor: Color

    @FocusState private var isFollowUpFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        state: TerminalPluginState,
        store: PurahWorkspaceStore,
        terminalColor: Color
    ) {
        self.state = state
        self.store = store
        self.terminalColor = terminalColor
    }

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var isDark: Bool { tokens.isDark }
    private var ink: Color { tokens.hudPrimaryInk }
    private var adaptedTerminalColor: Color { terminalColor.adaptiveInk(for: colorScheme) }

    private var headerCommandContext: (command: String, exitStatus: Int?)? {
        if let first = state.diagnosticTurns.first,
           let cmd = first.lastCommand,
           !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (cmd, first.exitStatus)
        }
        if let completion = state.lastCommandCompletion,
           !completion.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (completion.command, Int(completion.exitCode))
        }
        return nil
    }

    public var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 5) {
            headerBar(controlRadius: controlRadius)

            if state.isDiagnosticCollapsed {
                collapsedSummaryRow
            } else {
                expandedBody(controlRadius: controlRadius)
                followUpComposerBar(controlRadius: controlRadius)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(tokens.controlFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(terminalColor.opacity(isDark ? 0.30 : 0.24), lineWidth: tokens.geometry.borderWidth)
        )
    }

    private func headerBar(controlRadius: CGFloat) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 3.5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 8.5, weight: .semibold))
                Text("terminal.diag.title".localized)
                    .font(tokens.displayFont(size: 8.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .lineLimit(1)
            }
            .foregroundColor(adaptedTerminalColor)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(adaptedTerminalColor.opacity(isDark ? 0.16 : 0.12))
            )
            .fixedSize()

            if let ctx = headerCommandContext {
                HStack(spacing: 3) {
                    Text(ctx.command)
                        .font(tokens.monoFont(size: 8.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let status = ctx.exitStatus, status != 0 {
                        Text("exit \(status)")
                            .font(tokens.monoFont(size: 8, weight: .semibold))
                            .foregroundColor(tokens.dangerAccent.adaptiveInk(for: colorScheme))
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.controlElevatedFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(palette.borderColor.opacity(0.22), lineWidth: tokens.geometry.borderWidth)
                )
            }

            Spacer(minLength: 4)

            if !state.diagnosticTurns.isEmpty {
                Button {
                    _ = state.handoffDiagnosticToAIAssistant(store: store)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlElevatedFill)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("terminal.diag.handoffHelp".localized)
                .accessibilityLabel("terminal.diag.handoffHelp".localized)
            }

            Button {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                    state.isDiagnosticCollapsed.toggle()
                }
            } label: {
                Image(systemName: state.isDiagnosticCollapsed ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 20, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlElevatedFill)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(state.isDiagnosticCollapsed ? "terminal.diag.expandHelp".localized : "terminal.diag.collapseHelp".localized)
            .accessibilityLabel(state.isDiagnosticCollapsed ? "terminal.diag.expandHelp".localized : "terminal.diag.collapseHelp".localized)

            Button {
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                    state.clearDiagnosticSession()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 20, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlElevatedFill)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("terminal.diag.closeHelp".localized)
            .accessibilityLabel("terminal.diag.closeHelp".localized)
        }
        .frame(minHeight: 22)
    }

    @ViewBuilder
    private var collapsedSummaryRow: some View {
        let summaryText: String = {
            if let latest = state.diagnosticTurns.last {
                if !latest.suggestion.explanation.isEmpty {
                    return latest.suggestion.explanation
                }
                if !latest.suggestion.command.isEmpty {
                    return latest.suggestion.command
                }
            }
            if state.isDiagnosticLoading {
                return "terminal.diag.loading".localized
            }
            return state.diagnosticError ?? ""
        }()

        if !summaryText.isEmpty {
            Text(summaryText)
                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                .foregroundColor(state.diagnosticError != nil ? tokens.dangerAccent.adaptiveInk(for: colorScheme) : tokens.hudSecondaryInk)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func expandedBody(controlRadius: CGFloat) -> some View {
        ScrollViewReader { proxy in
            PurahScrollableBody(indicators: .automatic) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(state.diagnosticTurns.enumerated()), id: \.element.id) { turnIdx, turn in
                        turnBlock(turn: turn, isFollowUp: turnIdx > 0, controlRadius: controlRadius)
                    }

                    if state.isDiagnosticLoading {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.65)
                                .frame(width: 12, height: 12)
                            Text("terminal.diag.loading".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .padding(.vertical, 2)
                    }

                    if let error = state.diagnosticError {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(tokens.dangerAccent.adaptiveInk(for: colorScheme))
                            Text(error)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.dangerAccent.adaptiveInk(for: colorScheme))
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                _ = state.retryLastDiagnostic()
                            } label: {
                                Text("terminal.diag.retry".localized)
                                    .font(tokens.bodyFont(size: 9, weight: .semibold))
                                    .foregroundColor(adaptedTerminalColor)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                            .fill(adaptedTerminalColor.opacity(isDark ? 0.16 : 0.12))
                                    )
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.dangerAccent.opacity(isDark ? 0.12 : 0.08))
                        )
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("terminalDiagnosticBottomAnchor")
                }
                .padding(.trailing, 2)
            }
            .frame(maxHeight: 156)
            .onAppear {
                proxy.scrollTo("terminalDiagnosticBottomAnchor", anchor: .bottom)
            }
            .onChange(of: state.diagnosticTurns.count) { _, _ in
                withAnimation(PurahMotionPolicy.surfaceSoft) {
                    proxy.scrollTo("terminalDiagnosticBottomAnchor", anchor: .bottom)
                }
            }
            .onChange(of: state.isDiagnosticLoading) { _, _ in
                proxy.scrollTo("terminalDiagnosticBottomAnchor", anchor: .bottom)
            }
        }
    }

    private func turnBlock(turn: TerminalDiagnosticTurn, isFollowUp: Bool, controlRadius: CGFloat) -> some View {
        let trimmedQuery = turn.userQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryCommand = turn.suggestion.command.trimmingCharacters(in: .whitespacesAndNewlines)
        let stepsContainPrimary = !primaryCommand.isEmpty
            && turn.suggestion.steps.contains(where: { $0.command == primaryCommand })

        return VStack(alignment: .leading, spacing: 4) {
            if isFollowUp || !trimmedQuery.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(adaptedTerminalColor)
                    Text(trimmedQuery)
                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        .foregroundColor(ink.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(terminalColor.opacity(isDark ? 0.12 : 0.08))
                )
            }

            if !turn.suggestion.explanation.isEmpty {
                Text(turn.suggestion.explanation)
                    .font(tokens.bodyFont(size: 10, weight: .regular))
                    .foregroundColor(ink.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !turn.suggestion.steps.isEmpty {
                VStack(alignment: .leading, spacing: 3.5) {
                    ForEach(Array(turn.suggestion.steps.enumerated()), id: \.element.id) { idx, step in
                        stepRow(index: idx + 1, step: step, controlRadius: controlRadius)
                    }
                }
            }

            if !primaryCommand.isEmpty && !stepsContainPrimary {
                commandChipView(command: primaryCommand, risk: turn.suggestion.risk, controlRadius: controlRadius)
            }
        }
    }

    @ViewBuilder
    private func stepRow(index: Int, step: DiagnosticStep, controlRadius: CGFloat) -> some View {
        if let cmd = step.command, !cmd.isEmpty {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(alignment: .top, spacing: 4) {
                    Text("\(index).")
                        .font(tokens.monoFont(size: 8.5, weight: .bold))
                        .foregroundColor(adaptedTerminalColor)
                        .fixedSize()
                    Text(step.text)
                        .font(tokens.bodyFont(size: 9.5, weight: .medium))
                        .foregroundColor(ink.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                commandChipView(
                    command: cmd,
                    risk: step.risk ?? CommandRiskClassifier.classify(cmd),
                    controlRadius: controlRadius
                )
                .padding(.leading, 12)
            }
        } else {
            HStack(alignment: .top, spacing: 4.5) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(tokens.warningAccent.adaptiveInk(for: colorScheme))
                    .padding(.top, 2)
                    .fixedSize()

                Text("\(index). \(step.text)")
                    .font(tokens.bodyFont(size: 9.5, weight: .regular))
                    .foregroundColor(ink.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text("terminal.diag.manualStepBadge".localized)
                    .font(tokens.monoFont(size: 7.5, weight: .semibold))
                    .foregroundColor(tokens.warningAccent.adaptiveInk(for: colorScheme))
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(tokens.warningAccent.opacity(isDark ? 0.16 : 0.12))
                    )
                    .fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.controlElevatedFill.opacity(0.65))
            )
        }
    }

    private func commandChipView(command: String, risk: CommandRisk, controlRadius: CGFloat) -> some View {
        let riskColor: Color = {
            switch risk {
            case .safe: return adaptedTerminalColor
            case .caution: return tokens.warningAccent.adaptiveInk(for: colorScheme)
            case .dangerous: return tokens.dangerAccent.adaptiveInk(for: colorScheme)
            }
        }()
        let chipTint = (risk == .safe ? adaptedTerminalColor : riskColor).adaptiveInk(for: colorScheme)

        return HStack(alignment: .center, spacing: 4) {
            if risk != .safe {
                Text(risk == .dangerous ? "terminal.diag.risk.dangerous".localized : "terminal.diag.risk.caution".localized)
                    .font(tokens.monoFont(size: 7.5, weight: .bold))
                    .foregroundColor(riskColor.adaptiveInk(for: colorScheme))
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(riskColor.opacity(isDark ? 0.18 : 0.13))
                    )
                    .fixedSize()
                    .layoutPriority(1)
            }

            Text(command)
                .font(tokens.monoFont(size: 9.5, weight: .medium))
                .foregroundColor(ink.opacity(0.95))
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button {
                state.stageCommandInTerminal(command)
            } label: {
                HStack(spacing: 2.5) {
                    Text("terminal.diag.stageCommand".localized)
                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                    Image(systemName: "return")
                        .font(.system(size: 7.5, weight: .bold))
                }
                .foregroundColor(chipTint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(chipTint.opacity(isDark ? 0.18 : 0.13))
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .help("terminal.diag.stageCommandHelp".localized)
            .accessibilityLabel("\("terminal.diag.stageCommand".localized) \(command)")

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 20, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlFill)
                    )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .layoutPriority(1)
            .help("ai.action.copy".localized)
            .accessibilityLabel("ai.action.copy".localized)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(risk == .safe ? tokens.controlElevatedFill : riskColor.opacity(isDark ? 0.11 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(risk == .safe ? tokens.cardBorder : riskColor.opacity(0.32), lineWidth: tokens.geometry.borderWidth)
        )
    }

    private func followUpComposerBar(controlRadius: CGFloat) -> some View {
        let canSend = !state.diagnosticFollowUpInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !state.isDiagnosticLoading

        return HStack(spacing: 5) {
            TextField("terminal.diag.followUpPlaceholder".localized, text: $state.diagnosticFollowUpInput)
                .textFieldStyle(.plain)
                .font(tokens.bodyFont(size: 9.5, weight: .regular))
                .foregroundColor(ink)
                .focused($isFollowUpFocused)
                .onSubmit {
                    _ = state.sendDiagnosticFollowUp()
                }

            Button {
                _ = state.sendDiagnosticFollowUp()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(canSend ? adaptedTerminalColor : tokens.hudSecondaryInk.opacity(0.45))
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .fixedSize()
            .help("terminal.diag.sendHelp".localized)
            .accessibilityLabel("terminal.diag.sendHelp".localized)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .frame(minHeight: 24)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.controlElevatedFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .stroke(
                    isFollowUpFocused
                        ? terminalColor.opacity(isDark ? 0.55 : 0.45)
                        : palette.borderColor.opacity(0.22),
                    lineWidth: tokens.geometry.borderWidth
                )
        )
    }
}
