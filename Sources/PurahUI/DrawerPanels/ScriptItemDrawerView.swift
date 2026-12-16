// Sources/PurahUI/DrawerPanels/ScriptItemDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct ScriptItemDrawerView: View {
    public let action: ScriptActionItem
    public let edge: MountEdge
    public let state: ItemDrawerState
    public let isPinned: Bool
    public let height: CGFloat
    public let store: PurahWorkspaceStore
    public let onTogglePin: () -> Void

    @State private var isHovered = false
    @State private var armedForExecution = false
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette { ThemeManager.shared.palette }
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var podColor: Color { palette.podInkColor(for: "scripts", store: store, colorScheme: colorScheme) }
    private var runway: ScriptRunwayService { ScriptRunwayService.shared }

    public init(
        action: ScriptActionItem,
        edge: MountEdge,
        state: ItemDrawerState = .dockedFlush,
        isPinned: Bool = false,
        height: CGFloat,
        store: PurahWorkspaceStore,
        onTogglePin: @escaping () -> Void = {}
    ) {
        self.action = action
        self.edge = edge
        self.state = state
        self.isPinned = isPinned
        self.height = height
        self.store = store
        self.onTogglePin = onTogglePin
    }

    public init(
        action: ScriptActionItem,
        store: PurahWorkspaceStore,
        height: CGFloat,
        edge: MountEdge,
        state: ItemDrawerState = .dockedFlush,
        isPinned: Bool = false,
        onTogglePin: @escaping () -> Void = {}
    ) {
        self.init(
            action: action,
            edge: edge,
            state: state,
            isPinned: isPinned,
            height: height,
            store: store,
            onTogglePin: onTogglePin
        )
    }

    public var body: some View {
        let isExpanded = (state == .expandedDrawer)
        let cardH = isExpanded ? max(height, 56.0) : max(height, 6.0)
        let barW = CGFloat(store.railBarWidth)

        ZStack(alignment: edge == .right ? .trailing : .leading) {
            Color.clear
                .frame(width: barW, height: cardH)

            if isExpanded {
                expandedCard(cardH: cardH)
                    .transition(.move(edge: edge == .right ? .trailing : .leading))
            }
        }
        .frame(height: cardH)
        .onHover { hovering in
            isHovered = hovering
            if !hovering && armedForExecution {
                armedForExecution = false
            }
        }
        .animation(isExpanded ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit, value: isExpanded)
    }

    @ViewBuilder
    private func expandedCard(cardH: CGFloat) -> some View {
        let effectiveW = store.effectiveDrawerWidth(for: action.name, baseWidth: 280.0, podId: "scripts")
        let isRunning = runway.isRunning(actionId: action.id)
        let scale = PurahSteppedCardMetrics.rowScale(cardHeight: cardH)
        let isDangerous = CommandRiskClassifier.classify(action.scriptContent) == .dangerous
        let borderAccent: Color = armedForExecution ? tokens.dangerAccent : podColor

        HStack(spacing: 8) {
            // Entire card body is the control: click runs, click again while
            // it is running stops. A `.dangerous` command requires double-click
            // confirmation arming, matching ScriptRunwayDrawerView.
            Button {
                if isRunning {
                    armedForExecution = false
                    runway.stopRunningScript(actionId: action.id)
                } else if isDangerous && !armedForExecution {
                    withAnimation(PurahMotionPolicy.microLight) {
                        armedForExecution = true
                    }
                } else {
                    armedForExecution = false
                    Task {
                        let res = await runway.executeAction(action)
                        if action.showNotification {
                            let text = res.success ? "Ran \(action.name)" : "Failed: \(res.message)"
                            store.onCapacityWarningToast?(text)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8 * scale) {
                    // Action Icon Tile (Animates when executing)
                    ZStack {
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .fill(borderAccent.opacity(isRunning || armedForExecution ? 0.35 : 0.16))
                            .frame(width: 24 * scale, height: 24 * scale)
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .stroke(borderAccent.opacity(0.35), lineWidth: 1)
                            )

                        if isRunning {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.6 * scale)
                        } else {
                            Image(systemName: armedForExecution ? "exclamationmark.triangle.fill" : action.systemIcon)
                                .font(.system(size: 11 * scale, weight: .bold))
                                .foregroundColor(borderAccent)
                        }
                    }

                    // Name & Secondary subtitle + progressive command preview
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5 * scale) {
                            Text(action.name)
                                .font(tokens.displayFont(size: 11.5 * scale, weight: .bold))
                                .tracking(tokens.titleTracking)
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)

                            Text(armedForExecution ? "runway.confirmRun".localized : badgeText(for: action.commandType))
                                .purahBadge(size: 7 * scale, weight: .bold)
                                .padding(.horizontal, 4 * scale)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(borderAccent.opacity(0.16)))
                                .foregroundColor(borderAccent)
                                .fixedSize()
                                .layoutPriority(2)
                        }

                        if isRunning {
                            let stream = runway.liveStreamingOutputByActionId[action.id] ?? runway.liveStreamingOutput
                            let streamLine = stream.components(separatedBy: .newlines).last ?? ""
                            Text(streamLine.isEmpty ? "Executing command..." : streamLine)
                                .purahCaption(size: 8.5 * scale, weight: .medium, design: streamLine.isEmpty ? .default : .monospaced)
                                .foregroundColor(podColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else if let output = runway.lastOutputByActionId[action.id] ?? (runway.lastExecutedActionId == action.id ? runway.lastOutput : nil) {
                            let succeeded = runway.latestRunRecord(for: action.id)?.succeeded ?? true
                            HStack(spacing: 3) {
                                Image(systemName: succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 8 * scale))
                                    .foregroundColor(succeeded ? tokens.successAccent : tokens.dangerAccent)
                                Text(output)
                                    .purahCaption(size: 8.5 * scale, weight: .regular, design: .monospaced)
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        } else {
                            let preview = !action.description.isEmpty ? action.description : (action.commandType == .shortcut ? "Click to run shortcut" : action.scriptContent)
                            Text(preview)
                                .purahCaption(size: 8.5 * scale, weight: .regular, design: .monospaced)
                                .foregroundColor(tokens.hudSecondaryInk)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        if cardH >= 76, action.commandType != .shortcut {
                            let cmd = action.scriptContent.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !cmd.isEmpty {
                                Text("$ \(cmd)")
                                    .font(tokens.monoFont(size: 8.5, weight: .regular))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .lineLimit(cardH >= 98 ? 2 : 1)
                                    .truncationMode(.tail)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(tokens.hudPrimaryInk.opacity(0.045))
                                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            }
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.tactile)

            // Pin button (Matches Hardware Vitals design)
            pinButton
        }
        .padding(.leading, edge == .left ? 12 : 22)
        .padding(.trailing, edge == .left ? 22 : 12)
        .padding(.vertical, 6)
        .frame(width: effectiveW, height: cardH)
        .liquidDrawerBackground(shape: drawerShape, accentColor: borderAccent)
        // Same hover language as a Shelf or Runway row. The card is edge-flush,
        // so this is a border rather than an outer glow — a glow would be cut
        // off by the bezel on the rail side.
        .overlay(
            drawerShape.strokeBorder(
                borderAccent.opacity(isHovered || isRunning || armedForExecution ? 0.55 : 0),
                lineWidth: 0.9
            )
        )
        .animation(PurahMotionPolicy.hover, value: isHovered)
        .purahContextMenu(store: store) {
            var entries: [PurahDropdownEntry] = []
            if let payload = ScriptRunwayPlugin.handoffPayload(
                for: action,
                record: runway.latestRunRecord(for: action.id),
                fallbackOutput: runway.lastOutputByActionId[action.id]
            ), let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
                entries.append(sendTo)
                entries.append(.separator("scripts-chip-sep"))
            }
            entries.append(.item(PurahDropdownItem(
                id: "scripts-configure",
                title: String(format: "contextMenu.configure".localized, "Scripts"),
                systemImage: "gearshape",
                showsCheckmark: false,
                action: { store.openPluginSettings(id: "scripts") }
            )))
            return entries
        }
    }

    private var drawerShape: UnevenRoundedRectangle {
        PurahDrawerShape.stepped(edge: edge, radius: CGFloat(tokens.geometry.steppedOuterRadius))
    }

    private var pinButton: some View {
        PurahDrawerHeaderTools(
            onSettings: { store.openPluginSettings(id: "scripts") },
            settingsHelp: "Open Scripts Settings",
            isPinned: isPinned,
            tintColor: podColor,
            onTogglePin: onTogglePin
        )
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }

    private func badgeText(for type: ScriptCommandType) -> String {
        switch type {
        case .shortcut: return "SHORTCUT"
        case .shell: return "SHELL"
        case .appleScript: return "APPLESCRIPT"
        }
    }
}
