// Sources/PurahUI/DrawerPanels/ScriptRunwayDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct ScriptRunwayDrawerView: View {
    @Bindable public var state: ScriptsPluginState
    public let store: PurahWorkspaceStore
    @State private var isOutputDismissed: Bool = false
    @State private var isOutputExpanded: Bool = false
    @State private var inspectedActionId: String? = nil
    @State private var selectedRunRecordId: UUID? = nil
    @State private var diagnosis: String? = nil
    @State private var showsDiagnosis: Bool = false
    @State private var isDiagnosing: Bool = false
    @State private var hoveredActionId: String? = nil
    @State private var armedActionId: String? = nil
    @FocusState private var isFilterFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    private var runway: ScriptRunwayService {
        state.runwayService
    }
    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(state: ScriptsPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "scripts") as? ScriptRunwayPlugin)?.state ?? ScriptsPluginState()
        self.init(state: pluginState, store: store)
    }

    private var activeActionIdForOutput: String? {
        inspectedActionId ?? state.lastExecutedActionId ?? runway.lastExecutedActionId
    }

    private var inspectedHistory: [ScriptRunRecord] {
        guard let actionId = activeActionIdForOutput else { return [] }
        return runway.runHistory(for: actionId)
    }

    private var selectedRunRecord: ScriptRunRecord? {
        let records = inspectedHistory
        if let selectedId = selectedRunRecordId,
           let matched = records.first(where: { $0.id == selectedId }) {
            return matched
        }
        return records.first
    }

    public var body: some View {
        let scriptColor = palette.podInkColor(for: "scripts", colorScheme: colorScheme)
        let displayedActions = state.filteredActions()
        let isSearching = !state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(alignment: .leading, spacing: PurahItemRhythm.sectionGap) {
            if state.isFilterExpanded {
                searchFilterBar(accentColor: scriptColor)
                    .padding(.horizontal, 8)
                    .padding(.top, 5)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if displayedActions.isEmpty {
                emptyActionsView(isSearching: isSearching, scriptColor: scriptColor)
            } else {
                ScrollViewReader { scrollProxy in
                    PurahScrollableBody {
                        VStack(spacing: PurahItemRhythm.rowGap) {
                            ForEach(displayedActions) { action in
                                let isThisRunning = isRunning(action)
                                let isHovered = hoveredActionId == action.id
                                let isHighlighted = state.highlightedActionId == action.id
                                let latestRecord = runway.latestRunRecord(for: action.id)
                                let historyCount = runway.runHistory(for: action.id).count

                                HStack(spacing: 8) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .fill(scriptColor.opacity(isHighlighted ? 0.22 : 0.12))
                                            .frame(width: 26, height: 26)
                                        Image(systemName: action.systemIcon)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(scriptColor)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(action.name)
                                                .font(tokens.bodyFont(size: 11, weight: .semibold))
                                                .foregroundColor(tokens.hudPrimaryInk)
                                                .lineLimit(1)
                                                .truncationMode(.tail)

                                            if isHighlighted {
                                                Text(UtilityPodCopy.text("runway.handoffBadge", "NEW"))
                                                    .font(.system(size: 6.5, weight: .bold, design: .monospaced))
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 0.5)
                                                    .background(scriptColor.opacity(0.20))
                                                    .foregroundColor(scriptColor)
                                                    .cornerRadius(3)
                                                    .fixedSize()
                                            }

                                            if let latestRecord, !isThisRunning {
                                                Circle()
                                                    .fill(latestRecord.succeeded ? tokens.successAccent : tokens.dangerAccent)
                                                    .frame(width: 4.5, height: 4.5)
                                            }
                                        }

                                        HStack(spacing: 4) {
                                            Text(action.description.isEmpty ? action.command : action.description)
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundColor(tokens.hudSecondaryInk)
                                                .lineLimit(1)
                                                .truncationMode(.tail)

                                            if let cwd = action.workingDirectory, !cwd.isEmpty {
                                                Text("· \(URL(fileURLWithPath: cwd).lastPathComponent)")
                                                    .font(.system(size: 8, design: .monospaced))
                                                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                                                    .lineLimit(1)
                                            }
                                        }
                                    }

                                    Spacer(minLength: 4)

                                    if historyCount > 0 && !isThisRunning {
                                        Button {
                                            inspectedActionId = action.id
                                            selectedRunRecordId = runway.latestRunRecord(for: action.id)?.id
                                            isOutputDismissed = false
                                            showsDiagnosis = false
                                            withAnimation(PurahMotionPolicy.microLight) {
                                                isOutputExpanded = true
                                            }
                                        } label: {
                                            HStack(spacing: 2) {
                                                Image(systemName: "clock.arrow.circlepath")
                                                    .font(.system(size: 7.5, weight: .semibold))
                                                if historyCount > 1 {
                                                    Text("\(historyCount)")
                                                        .font(.system(size: 7, weight: .bold, design: .monospaced))
                                                }
                                            }
                                            .foregroundColor(tokens.hudSecondaryInk)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 2)
                                            .background(tokens.hudPrimaryInk.opacity(0.06))
                                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                                        }
                                        .buttonStyle(.plain)
                                        .help("runway.history.inspect".localized)
                                        .accessibilityLabel("runway.history.inspect".localized)
                                    }

                                    badgeForType(action.commandType, color: scriptColor)

                                    // A whole row that runs on one click must not
                                    // fire `sudo …` because the pointer was passing
                                    // by. Destructive commands take a second click.
                                    if armedActionId == action.id {
                                        Text("runway.confirmRun".localized)
                                            .font(tokens.bodyFont(size: 8, weight: .bold))
                                            .foregroundColor(tokens.dangerAccent)
                                            .lineLimit(1)
                                            .fixedSize()
                                            .layoutPriority(2)
                                    }
                                }
                                .padding(.horizontal, PurahItemRhythm.rowHorizontalInset)
                                .padding(.vertical, PurahItemRhythm.rowVerticalInset)
                                .background {
                                    // No percentage can be known for a shell script,
                                    // so this sweeps instead of filling: the row is
                                    // visibly busy, and nothing claims to know how
                                    // far along it is. The result colour arrives
                                    // when the run actually ends.
                                    if isThisRunning {
                                        ScriptRunwaySweep(color: scriptColor, reduceMotion: reduceMotion)
                                            .clipShape(RoundedRectangle(cornerRadius: PurahItemRhythm.rowCornerRadius, style: .continuous))
                                    }
                                }
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(scriptColor.opacity((isThisRunning || isHighlighted) ? 0.9 : 0))
                                        .frame(width: 2, height: 18)
                                        .padding(.leading, 2)
                                }
                                // Same frame as a Shelf row: present at rest, lit on
                                // hover, tinted while running. No scale, no offset —
                                // the row used to lift 1pt and shadow itself, which
                                // read as a different component from the Shelf.
                                .purahItemCard(accent: scriptColor, isHovered: isHovered, isActive: isThisRunning || isHighlighted)
                                .contentShape(RoundedRectangle(cornerRadius: PurahItemRhythm.rowCornerRadius, style: .continuous))
                                // The run button is gone: the row is the control. One
                                // click starts, the same click while it runs stops.
                                .onTapGesture {
                                    if state.highlightedActionId == action.id {
                                        state.highlightedActionId = nil
                                    }
                                    runOrStop(action)
                                }
                                // The row is the run button and shows it with colour
                                // only, so VoiceOver read nothing and could not run it.
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(action.name))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { runOrStop(action) }
                                .accessibilityAction(named: Text("runway.history.inspect".localized)) {
                                    if let latest = runway.latestRunRecord(for: action.id) {
                                        inspectedActionId = action.id
                                        selectedRunRecordId = latest.id
                                        isOutputDismissed = false
                                        showsDiagnosis = false
                                        isOutputExpanded = true
                                    }
                                }
                                .help(isThisRunning ? "help.stopScript".localized : "runway.run".localized)
                                .purahContextMenu(store: store) {
                                    rowContextEntries(for: action, isThisRunning: isThisRunning)
                                }
                                .onHover { hovering in
                                    if hovering {
                                        hoveredActionId = action.id
                                    } else if hoveredActionId == action.id {
                                        hoveredActionId = nil
                                        // A half-armed destructive row must not stay
                                        // armed once the pointer has left it.
                                        if armedActionId == action.id { armedActionId = nil }
                                    }
                                }
                                .id(action.id)
                                .zIndex(isHovered ? 1 : 0)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .onChange(of: state.highlightedActionId) { _, newId in
                        if let newId {
                            withAnimation(PurahMotionPolicy.surface) {
                                scrollProxy.scrollTo(newId, anchor: .center)
                            }
                        }
                    }
                    .onAppear {
                        if let highlighted = state.highlightedActionId {
                            scrollProxy.scrollTo(highlighted, anchor: .center)
                        }
                    }
                }
            }

            let focusedActionId = activeActionIdForOutput
            let focusedRunning = focusedActionId.map { state.isRunning(actionId: $0) } ?? (state.isRunning || runway.isRunning)
            let record = selectedRunRecord
            let activeMessage: String? = {
                if focusedRunning, let actionId = focusedActionId,
                   let stream = runway.liveStreamingOutputByActionId[actionId], !stream.isEmpty {
                    return stream
                }
                if let record, !focusedRunning {
                    return record.output
                }
                if !state.liveStreamingOutput.isEmpty { return state.liveStreamingOutput }
                if !runway.liveStreamingOutput.isEmpty { return runway.liveStreamingOutput }
                return state.lastOutput ?? runway.lastOutput
            }()

            if !isOutputDismissed, let msg = activeMessage, !msg.isEmpty {
                outputPanel(
                    message: msg,
                    actionId: focusedActionId,
                    record: record,
                    history: inspectedHistory,
                    isActionRunning: focusedRunning,
                    scriptColor: scriptColor
                )
            }
        }
    }

    @ViewBuilder
    private func outputPanel(
        message: String,
        actionId: String?,
        record: ScriptRunRecord?,
        history: [ScriptRunRecord],
        isActionRunning: Bool,
        scriptColor: Color
    ) -> some View {
        let isShowingDiagnosis = showsDiagnosis && diagnosis != nil
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                HStack(spacing: 3) {
                    if isActionRunning {
                        Circle()
                            .fill(tokens.successAccent)
                            .frame(width: 4.5, height: 4.5)
                            .shadow(color: tokens.successAccent.opacity(0.8), radius: 3)
                    }
                    if isShowingDiagnosis {
                        Image(systemName: "sparkles")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundColor(scriptColor)
                    } else {
                        Text("$")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor((record?.succeeded ?? true) ? tokens.successAccent.opacity(0.9) : tokens.dangerAccent)
                    }
                }

                if isActionRunning {
                    let runningName = actionId.flatMap { state.action(for: $0)?.name }
                        ?? "runway.running".localized
                    Text(runningName)
                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                        .lineLimit(1)

                    Text("runway.running".localized)
                        .font(.system(size: 7, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(scriptColor.opacity(0.16))
                        .foregroundColor(scriptColor)
                        .cornerRadius(3)
                } else if let record {
                    Text(record.actionName)
                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                        .lineLimit(1)

                    Text("exit \(record.exitCode)")
                        .font(.system(size: 7, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background((record.succeeded ? tokens.successAccent : tokens.dangerAccent).opacity(0.16))
                        .foregroundColor(record.succeeded ? tokens.successAccent : tokens.dangerAccent)
                        .cornerRadius(3)

                    Text(Self.formatDuration(record.durationSeconds))
                        .font(.system(size: 7.5, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(tokens.hudSecondaryInk)

                    if record.wasTruncated {
                        Text("runway.history.truncatedBadge".localized)
                            .font(.system(size: 7, weight: .semibold, design: .monospaced))
                            .foregroundColor(tokens.warningAccent)
                    }
                }

                Spacer(minLength: 4)

                if isActionRunning {
                    Button {
                        state.stopRunningScript(actionId: actionId)
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 6.5, weight: .bold))
                            Text(UtilityPodCopy.text("runway.stop", "Stop"))
                                .font(tokens.bodyFont(size: 7.5, weight: .bold))
                        }
                        .foregroundColor(tokens.dangerAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(tokens.dangerAccent.opacity(0.16))
                        .cornerRadius(3)
                    }
                    .buttonStyle(.plain)
                    .help("help.stopScript".localized)
                    .accessibilityLabel("help.stopScript".localized)
                }

                if !isActionRunning && history.count > 1 {
                    let currentIdx = record.flatMap { rec in history.firstIndex(where: { $0.id == rec.id }) } ?? 0
                    HStack(spacing: 2) {
                        Button {
                            let next = min(currentIdx + 1, history.count - 1)
                            selectedRunRecordId = history[next].id
                            showsDiagnosis = false
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundColor(currentIdx < history.count - 1 ? tokens.hudSecondaryInk : tokens.hudSecondaryInk.opacity(0.3))
                                .frame(width: 12, height: 12)
                        }
                        .buttonStyle(.plain)
                        .disabled(currentIdx >= history.count - 1)
                        .help("runway.history.olderRun".localized)
                        .accessibilityLabel("runway.history.olderRun".localized)

                        Text("\(currentIdx + 1)/\(history.count)")
                            .font(.system(size: 7.5, design: .monospaced))
                            .foregroundColor(tokens.hudSecondaryInk)

                        Button {
                            let prev = max(currentIdx - 1, 0)
                            selectedRunRecordId = history[prev].id
                            showsDiagnosis = false
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundColor(currentIdx > 0 ? tokens.hudSecondaryInk : tokens.hudSecondaryInk.opacity(0.3))
                                .frame(width: 12, height: 12)
                        }
                        .buttonStyle(.plain)
                        .disabled(currentIdx <= 0)
                        .help("runway.history.newerRun".localized)
                        .accessibilityLabel("runway.history.newerRun".localized)
                    }
                }

                if !isActionRunning {
                    if let handoffPayload = currentOutputHandoffPayload(actionId: actionId, record: record, message: message),
                       let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: handoffPayload, store: store),
                       case .item(let sendToItem) = sendTo,
                       !sendToItem.children.isEmpty {
                        PurahDropdown(
                            entries: sendToItem.children,
                            presentation: .inline(expandsUpward: true, alignTrailing: true),
                            panelWidth: 168,
                            panelMaxHeight: 200
                        ) {
                            Image(systemName: "paperplane")
                                .font(.system(size: 8))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .frame(width: 14, height: 14)
                        }
                        .help("handoff.send_to".localized)
                        .accessibilityLabel("handoff.send_to".localized)
                    }

                    Button {
                        let copyText = isShowingDiagnosis ? (diagnosis ?? message) : message
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyText, forType: .string)
                        store.onToast?("runway.outputCopied".localized, "doc.on.doc")
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 8))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                    .help("runway.copyOutput".localized)
                    .accessibilityLabel("runway.copyOutput".localized)

                    Button {
                        withAnimation(PurahMotionPolicy.microLight) {
                            isOutputExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: isOutputExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 7.5))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                    .help(isOutputExpanded ? "runway.history.collapse".localized : "runway.history.expand".localized)
                    .accessibilityLabel(isOutputExpanded ? "runway.history.collapse".localized : "runway.history.expand".localized)

                    // Same box, two faces: the diagnosis replaces the raw
                    // output rather than stacking under it, so the card
                    // keeps its height at the 240pt minimum.
                    if isShowingDiagnosis {
                        Button {
                            showsDiagnosis = false
                        } label: {
                            Image(systemName: "text.alignleft")
                                .font(.system(size: 8))
                                .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                        .help("runway.ai.showOutput".localized)
                        .accessibilityLabel("runway.ai.showOutput".localized)
                    }

                    Button {
                        diagnose(actionId: actionId, output: message)
                    } label: {
                        if isDiagnosing {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.55)
                                .frame(width: 8, height: 8)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 8))
                                .foregroundColor(scriptColor)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isDiagnosing)
                    .help("runway.ai.diagnose".localized)
                    .accessibilityLabel("runway.ai.diagnose".localized)
                }

                Button {
                    isOutputDismissed = true
                    isOutputExpanded = false
                    inspectedActionId = nil
                    selectedRunRecordId = nil
                    state.lastOutput = nil
                    state.liveStreamingOutput = ""
                    diagnosis = nil
                    showsDiagnosis = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 8))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("runway.clearOutput".localized)
                .accessibilityLabel("runway.clearOutput".localized)
            }

            if isShowingDiagnosis {
                InteractiveMarkdownPreviewView(
                    markdown: diagnosis ?? "",
                    fontSize: 9.5,
                    accentColor: scriptColor,
                    showsScrollToBottomButton: false,
                    autoFollowTail: false,
                    onToggleChecklist: nil
                )
                .frame(maxHeight: isOutputExpanded ? 150 : 88)
            } else {
                PurahScrollableBody(indicators: .automatic) {
                    Text(message)
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.88))
                        .multilineTextAlignment(.leading)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 28, maxHeight: isOutputExpanded ? 156 : 56)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(tokens.hudPrimaryInk.opacity(0.04))
        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                .stroke(palette.borderColor.opacity(0.2), lineWidth: 0.6)
        )
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private func searchFilterBar(accentColor: Color) -> some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        return HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(
                    state.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? tokens.hudSecondaryInk.opacity(0.75)
                        : accentColor
                )

            TextField(UtilityPodCopy.text("runway.search.placeholder", "Filter scripts…"), text: $state.searchQuery)
                .textFieldStyle(.plain)
                .focused($isFilterFocused)
                .font(tokens.bodyFont(size: 10, weight: .regular))
                .foregroundColor(tokens.hudPrimaryInk)
                .onExitCommand {
                    withAnimation(PurahMotionPolicy.surface) {
                        state.isFilterExpanded = false
                    }
                }

            if !state.searchQuery.isEmpty {
                Button {
                    state.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                }
                .buttonStyle(.plain)
                .help("help.clearSearch".localized)
                .accessibilityLabel("help.clearSearch".localized)
            }

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    state.isFilterExpanded = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.tactile)
            .help("help.dismiss".localized)
            .accessibilityLabel("help.dismiss".localized)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .purahRecessedWell(
            cornerRadius: controlRadius,
            isFocused: isFilterFocused,
            accentColor: accentColor
        )
        .purahAutoFocusTextField(trigger: state.filterFocusTrigger, selectAll: true)
    }

    @ViewBuilder
    private func emptyActionsView(isSearching: Bool, scriptColor: Color) -> some View {
        VStack(spacing: 8) {
            Spacer(minLength: 8)
            Image(systemName: isSearching ? "magnifyingglass" : "terminal")
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))

            Text(
                isSearching
                    ? UtilityPodCopy.text("runway.search.noMatches", "No matching scripts")
                    : UtilityPodCopy.text("runway.empty.title", "No saved scripts yet")
            )
            .font(tokens.bodyFont(size: 10.5, weight: .medium))
            .foregroundColor(tokens.hudPrimaryInk)

            HStack(spacing: 8) {
                if isSearching {
                    Button {
                        state.searchQuery = ""
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        Text("help.clearSearch".localized)
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                            .foregroundColor(scriptColor)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(scriptColor.opacity(0.14)))
                    }
                    .buttonStyle(.tactile)
                } else {
                    Button {
                        store.openPluginSettings(id: "scripts")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("runway.addAction".localized)
                                .font(tokens.bodyFont(size: 9, weight: .semibold))
                        }
                        .foregroundColor(scriptColor.contrastingSolidInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(scriptColor))
                    }
                    .buttonStyle(.tactile)

                    Button {
                        state.resetToDefaults()
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    } label: {
                        Text("runway.reset".localized)
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(tokens.controlFill))
                            .overlay(Capsule(style: .continuous).stroke(tokens.cardBorder, lineWidth: 0.7))
                    }
                    .buttonStyle(.tactile)
                }
            }
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rowContextEntries(for action: ScriptActionItem, isThisRunning: Bool) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "script-run-or-stop-\(action.id)",
                title: isThisRunning ? "help.stopScript".localized : "runway.run".localized,
                systemImage: isThisRunning ? "stop.fill" : "play.fill",
                showsCheckmark: false,
                action: { runOrStop(action) }
            )),
            .item(PurahDropdownItem(
                id: "script-copy-cmd-\(action.id)",
                title: UtilityPodCopy.text("runway.action.copyCommand", "Copy Command"),
                systemImage: "doc.on.doc",
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(action.scriptContent, forType: .string)
                    store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                }
            ))
        ]
        if let latest = runway.latestRunRecord(for: action.id) {
            entries.append(.item(PurahDropdownItem(
                id: "script-history-\(action.id)",
                title: "runway.history.inspect".localized,
                systemImage: "clock.arrow.circlepath",
                showsCheckmark: false,
                action: {
                    inspectedActionId = action.id
                    selectedRunRecordId = latest.id
                    isOutputDismissed = false
                    showsDiagnosis = false
                    isOutputExpanded = true
                }
            )))
        }
        if let payload = ScriptRunwayPlugin.handoffPayload(
            for: action,
            record: runway.latestRunRecord(for: action.id),
            fallbackOutput: runway.lastOutputByActionId[action.id]
        ), let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
            entries.append(.separator("script-handoff-sep-\(action.id)"))
            entries.append(sendTo)
        }
        entries.append(.separator("script-settings-sep-\(action.id)"))
        entries.append(.item(PurahDropdownItem(
            id: "script-edit-settings-\(action.id)",
            title: "runway.editAction".localized,
            systemImage: "gearshape",
            showsCheckmark: false,
            action: { store.openPluginSettings(id: "scripts") }
        )))
        return entries
    }

    private func currentOutputHandoffPayload(
        actionId: String?,
        record: ScriptRunRecord?,
        message: String
    ) -> PurahHandoffPayload? {
        if let actionId, let action = state.action(for: actionId) {
            return ScriptRunwayPlugin.handoffPayload(for: action, record: record, fallbackOutput: message)
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return .text(trimmed, title: record?.actionName, sourcePluginId: "scripts")
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds < 1.0 {
            return "\(Int((seconds * 1000).rounded()))ms"
        }
        return String(format: "%.1fs", seconds)
    }

    private func isRunning(_ action: ScriptActionItem) -> Bool {
        state.isRunning(actionId: action.id)
    }

    /// The row's whole job now. First click starts, a click while it is
    /// running stops; a `.dangerous` command (sudo, mkfs, `rm -rf /`, a pipe
    /// into a shell) only arms on the first click, because the row is now a
    /// much bigger target than the button it replaced.
    private func runOrStop(_ action: ScriptActionItem) {
        if isRunning(action) {
            isOutputDismissed = false
            inspectedActionId = action.id
            state.stopRunningScript(actionId: action.id)
            return
        }
        if armedActionId != action.id,
           CommandRiskClassifier.classify(action.scriptContent) == .dangerous {
            withAnimation(PurahMotionPolicy.microLight) { armedActionId = action.id }
            return
        }
        armedActionId = nil
        inspectedActionId = action.id
        selectedRunRecordId = nil
        isOutputDismissed = false
        diagnosis = nil
        showsDiagnosis = false
        Task {
            let res = await state.executeAction(action, store: store)
            selectedRunRecordId = runway.latestRunRecord(for: action.id)?.id
            if action.showNotification {
                if res.success {
                    store.onToast?(
                        UtilityPodCopy.format("runway.ranToast", "Ran %@", action.name),
                        "checkmark.circle.fill"
                    )
                } else {
                    let text = UtilityPodCopy.format("runway.failedToast", "Failed: %@", res.message)
                    if let warningToast = store.onCapacityWarningToast {
                        warningToast(text)
                    } else {
                        store.onToast?(text, "exclamationmark.triangle.fill")
                    }
                }
            }
        }
    }

    /// Hands the failed run back to the assistant: what was run, and what it
    /// said. The answer replaces the output box rather than adding a second
    /// one — the person asked for a reading of the text already on screen.
    /// `.remoteAllowed`: the script and its output go to the provider they
    /// chose, which is why this is a click and never a background task.
    private func diagnose(actionId: String?, output: String) {
        guard !isDiagnosing else { return }
        let action = state.actions.first { $0.id == actionId }
        let prompt = """
        Saved action: \(action?.name ?? "unknown")
        Command:
        \(action?.command ?? action?.scriptContent ?? "(not recorded)")

        Output from the last run:
        \(output)
        """
        isDiagnosing = true
        Task { @MainActor in
            defer { isDiagnosing = false }
            do {
                diagnosis = try await PurahAIService.ask(
                    prompt,
                    system: Self.diagnosisSystemPrompt,
                    privacy: .remoteAllowed
                )
                showsDiagnosis = true
            } catch {
                diagnosis = error.localizedDescription
                showsDiagnosis = true
            }
        }
    }

    private static let diagnosisSystemPrompt = """
    You are a shell expert looking at a command the person saved and ran. Say in one short paragraph \
    why the output means the run did not do what they wanted, then give the corrected command in a \
    single fenced shell block. Do not repeat the output back to them.
    """

    @ViewBuilder
    private func badgeForType(_ type: ScriptCommandType, color: Color) -> some View {
        let (text, badgeColor) = switch type {
        case .shortcut:
            ("SHORTCUT", tokens.primaryAccent)
        case .appleScript:
            ("APPLESCRIPT", tokens.warningAccent)
        case .shell:
            ("SHELL", tokens.successAccent)
        }
        Text(text)
            .font(.system(size: 6.5, weight: .bold, design: .monospaced))
            .lineLimit(1)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .background(badgeColor.opacity(0.18))
            .foregroundColor(badgeColor)
            .cornerRadius(3)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
    }
}

/// A light band travelling left to right across a running row.
///
/// Deliberately not a progress bar: a shell script reports nothing about how
/// far through it is, so a bar that fills would be inventing a number. This
/// only says "working"; the row's tint changes when the run actually ends.
private struct ScriptRunwaySweep: View {
    let color: Color
    let reduceMotion: Bool

    var body: some View {
        GeometryReader { geo in
            if reduceMotion {
                Rectangle().fill(color.opacity(0.18))
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                    let period: Double = 1.4
                    let phase = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: period) / period
                    let band = max(geo.size.width * 0.45, 24)
                    LinearGradient(
                        colors: [color.opacity(0.02), color.opacity(0.34), color.opacity(0.02)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: band)
                    .offset(x: -band + (geo.size.width + band) * phase)
                }
            }
        }
    }
}
