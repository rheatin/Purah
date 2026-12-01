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
        let cardH = height
        let barW = CGFloat(store.railBarWidth)
        let isExpanded = (state == .expandedDrawer)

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
        }
        .animation(isExpanded ? PurahMotionPolicy.drawerEntrance : PurahMotionPolicy.drawerExit, value: isExpanded)
    }

    @ViewBuilder
    private func expandedCard(cardH: CGFloat) -> some View {
        let effectiveW = store.effectiveDrawerWidth(for: action.name, baseWidth: 280.0, podId: "scripts")
        let isRunning = runway.isRunning && runway.lastExecutedActionId == action.id

        HStack(spacing: 8) {
            // Entire card body is the control: click runs, click again while
            // it is running stops. The separate stop chip that used to sit
            // here was a second target for the same job.
            Button {
                if isRunning {
                    runway.stopRunningScript()
                } else {
                    Task {
                        let res = await runway.executeAction(action)
                        if action.showNotification {
                            let text = res.success ? "Ran \(action.name)" : "Failed: \(res.message)"
                            store.onCapacityWarningToast?(text)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    // Action Icon Tile (Animates when executing)
                    ZStack {
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                            .fill(podColor.opacity(isRunning ? 0.35 : 0.16))
                            .frame(width: 24, height: 24)
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                    .stroke(podColor.opacity(0.35), lineWidth: 1)
                            )

                        if isRunning {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.6)
                        } else {
                            Image(systemName: action.systemIcon)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(podColor)
                        }
                    }

                    // Name & Secondary subtitle
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(action.name)
                                .font(tokens.displayFont(size: 11.5, weight: .bold))
                                .tracking(tokens.titleTracking)
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)

                            Text(badgeText(for: action.commandType))
                                .purahBadge(size: 7, weight: .bold)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(podColor.opacity(0.16)))
                                .foregroundColor(podColor)
                        }

                        if isRunning {
                            let streamLine = runway.liveStreamingOutput.components(separatedBy: .newlines).last ?? ""
                            Text(streamLine.isEmpty ? "Executing command..." : streamLine)
                                .purahCaption(size: 8.5, weight: .medium, design: streamLine.isEmpty ? .default : .monospaced)
                                .foregroundColor(podColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        } else if let output = runway.lastOutput, runway.lastExecutedActionId == action.id {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 8))
                                    .foregroundColor(.green)
                                Text(output)
                                    .purahCaption(size: 8.5, weight: .regular, design: .monospaced)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        } else {
                            let preview = !action.description.isEmpty ? action.description : (action.commandType == .shortcut ? "Click to run shortcut" : action.scriptContent)
                            Text(preview)
                                .purahCaption(size: 8.5, weight: .regular, design: .monospaced)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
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
        .liquidDrawerBackground(shape: drawerShape, accentColor: podColor)
        // Same hover language as a Shelf or Runway row. The card is edge-flush,
        // so this is a border rather than an outer glow — a glow would be cut
        // off by the bezel on the rail side.
        .overlay(
            drawerShape.strokeBorder(
                podColor.opacity(isHovered || isRunning ? 0.55 : 0),
                lineWidth: 0.9
            )
        )
        .animation(PurahMotionPolicy.hover, value: isHovered)
        .contextMenu {
            Button {
                store.openPluginSettings(id: "scripts")
            } label: {
                Label("Configure Scripts Runway...", systemImage: "gearshape")
            }
            Button {
                onTogglePin()
            } label: {
                Label(isPinned ? "Unpin Action" : "Pin Action", systemImage: isPinned ? "pin.slash" : "pin")
            }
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
    }

    private func badgeText(for type: ScriptCommandType) -> String {
        switch type {
        case .shortcut: return "SHORTCUT"
        case .shell: return "SHELL"
        case .appleScript: return "APPLESCRIPT"
        }
    }
}
