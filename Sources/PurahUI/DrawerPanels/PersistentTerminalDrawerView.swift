// Sources/PurahUI/DrawerPanels/PersistentTerminalDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct PersistentTerminalDrawerView: View {
    public let state: TerminalPluginState
    public let store: PurahWorkspaceStore

    @ObservedObject private var manager = TerminalManager.shared
    @Environment(\.colorScheme) private var colorScheme

    /// Resolved when the drawer opens, not per render: it reads the AI plugin's
    /// settings and, for an HTTP provider, the secrets file.
    @State private var aiAvailability: AIAssistantAvailability?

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

                    // `???` needs no composed input, so it is a legend rather
                    // than a button: a click would either demand a second Return
                    // or fire an AI request nobody asked for from a status line.
                    Text("terminal.suggest.explainHint".localized)
                        .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(terminalColor.opacity(0.9))
                        .lineLimit(1)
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
