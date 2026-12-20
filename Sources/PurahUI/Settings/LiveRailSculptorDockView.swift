// Sources/PurahUI/Settings/LiveRailSculptorDockView.swift
import SwiftUI
import AppKit
import PurahCore

enum SculptorScreenResolver {
    @MainActor
    static func activeVisibleFrame() -> CGRect {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(loc) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

private struct SculptorDockContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

/// Pure summary of mounted vs unmounted pods shown in the Live Rail Sculptor dock.
public struct SculptorDockSummary: Equatable, Sendable {
    public let leftMountedCount: Int
    public let rightMountedCount: Int
    public let unmountedCount: Int

    public var totalMountedCount: Int { leftMountedCount + rightMountedCount }
    public var totalPods: Int { totalMountedCount + unmountedCount }
    public var allMounted: Bool { unmountedCount == 0 }

    public init(pods: [SlotPod]) {
        var left = 0
        var right = 0
        var unmounted = 0
        for pod in pods {
            if !pod.isEnabled {
                unmounted += 1
            } else if pod.edge == .left {
                left += 1
            } else {
                right += 1
            }
        }
        self.leftMountedCount = left
        self.rightMountedCount = right
        self.unmountedCount = unmounted
    }
}

public struct LiveRailSculptorDockView: View {
    public let store: PurahWorkspaceStore
    private let onContentHeightChange: (@MainActor (CGFloat) -> Void)?
    @State private var measuredHeight: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var isDark: Bool { tokens.isDark }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }
    private var accentInk: Color { tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme) }
    private var controlRadius: CGFloat { CGFloat(tokens.geometry.controlRadius) }
    private var cardRadius: CGFloat { CGFloat(tokens.geometry.cardRadius) }

    public init(
        store: PurahWorkspaceStore,
        onContentHeightChange: (@MainActor (CGFloat) -> Void)? = nil
    ) {
        self.store = store
        self.onContentHeightChange = onContentHeightChange
    }

    private func reportMeasuredHeight(_ height: CGFloat) {
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        onContentHeightChange?(height)
    }

    public var body: some View {
        let isOnboarding = store.isOnboardingGuideActive
        let r = CGFloat(tokens.geometry.drawerOuterRadius)
        let dockShape = UnevenRoundedRectangle(
            topLeadingRadius: r,
            bottomLeadingRadius: r,
            bottomTrailingRadius: r,
            topTrailingRadius: r,
            style: .continuous
        )

        let bodyContent = VStack(alignment: .leading, spacing: 10) {
            if isOnboarding {
                OnboardingWorkbenchView(store: store)
            } else {
                dockHeader

                if store.isRehearsingBreathingInSculptor {
                    livePreviewBanner
                }

                Divider()
                    .background(tokens.hairlineBorder.opacity(0.5))

                // Row 2: Plugin Add / Unmounted Dock
                unmountedDock
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: isOnboarding ? 760 : 720)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: SculptorDockContentHeightKey.self, value: proxy.size.height)
                    .onAppear {
                        reportMeasuredHeight(proxy.size.height)
                    }
                    .onChange(of: proxy.size.height) { _, newHeight in
                        reportMeasuredHeight(newHeight)
                    }
            }
        )
        .onPreferenceChange(SculptorDockContentHeightKey.self) { height in
            reportMeasuredHeight(height)
        }

        bodyContent
            .liquidDrawerBackground(shape: dockShape, accentColor: tokens.primaryAccent)
            .overlay(
                dockShape
                    .strokeBorder(
                        isOnboarding ? tokens.primaryAccent.opacity(0.65) : .clear,
                        lineWidth: isOnboarding ? 1.2 : 0
                    )
            )
            .fontDesign(tokens.fontDesign)
    }

    // MARK: - Dock Header

    /// Row 1: title, rail balance summary, live preview, revert, dynamic-breathing toggle, auto-layout, and Done.
    private var dockHeader: some View {
        let isPreviewing = store.isRehearsingBreathingInSculptor
        let canRevert = store.canRevertSculptSession
        let summary = SculptorDockSummary(pods: store.pods)
        let balanceHelp = SettingsUXCopy.format(
            "sculptor.dock.railBalanceHelp",
            "Mounted pods: %d on Left Rail, %d on Right Rail",
            summary.leftMountedCount,
            summary.rightMountedCount
        )

        return HStack(spacing: 6) {
            Image(systemName: "scope")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundColor(accentInk)

            Text("sculptor.dock.title".localized)
                .font(tokens.displayFont(size: 12, weight: .bold))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Text(
                SettingsUXCopy.format(
                    "sculptor.dock.railBalance",
                    "L %d · R %d",
                    summary.leftMountedCount,
                    summary.rightMountedCount
                )
            )
            .font(tokens.monoFont(size: 9, weight: .semibold))
            .foregroundColor(tokens.hudSecondaryInk)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(tokens.controlFill)
            )
            .help(balanceHelp)
            .accessibilityLabel(balanceHelp)

            Spacer(minLength: 4)

            // Live Preview Toggle
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.isRehearsingBreathingInSculptor.toggle()
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: isPreviewing ? "eye.fill" : "eye")
                        .font(.system(size: 9.5, weight: .bold))
                    Text("sculptor.dock.preview".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(isPreviewing ? accentInk : tokens.hudSecondaryInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(isPreviewing ? accentInk.opacity(isDark ? 0.20 : 0.14) : tokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .stroke(isPreviewing ? accentInk.opacity(0.55) : .clear, lineWidth: 0.9)
                )
            }
            .buttonStyle(.tactile)
            .help("help.sculptorPreview".localized)
            .accessibilityLabel("help.sculptorPreview".localized)

            // Revert Session Button
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.revertSculptSession()
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 9.5, weight: .bold))
                    Text("sculptor.dock.revert".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(canRevert ? tokens.warningAccent.adaptiveInk(for: tokens.colorScheme) : tokens.hudSecondaryInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(canRevert ? tokens.warningAccent.opacity(isDark ? 0.18 : 0.13) : tokens.controlFill)
                )
                .opacity(canRevert ? 1.0 : 0.45)
            }
            .buttonStyle(.tactile)
            .disabled(!canRevert)
            .keyboardShortcut("z", modifiers: .command)
            .help("help.sculptorRevert".localized)
            .accessibilityLabel("help.sculptorRevert".localized)

            // Quick Dynamic Breathing Toggle
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.setDynamicBreathingEnabled(!store.isDynamicBreathingEnabled)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: store.isDynamicBreathingEnabled ? "lungs.fill" : "lungs")
                        .font(.system(size: 9.5, weight: .bold))
                    Text("overflow.breathing.toggleTitle".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(store.isDynamicBreathingEnabled ? accentInk : tokens.hudSecondaryInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(store.isDynamicBreathingEnabled ? accentInk.opacity(isDark ? 0.18 : 0.12) : tokens.controlFill)
                )
            }
            .buttonStyle(.tactile)
            .help("overflow.breathing.toggleSubtitle".localized)
            .accessibilityLabel("overflow.breathing.toggleSubtitle".localized)

            // Auto-Layout Button
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.autoLayoutAll()
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9.5, weight: .bold))
                    Text("sculptor.dock.autoLayout".localized)
                        .font(tokens.bodyFont(size: 10, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundColor(tokens.hudPrimaryInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.controlElevatedFill)
                )
            }
            .buttonStyle(.tactile)
            .help("help.sculptorAutoLayout".localized)
            .accessibilityLabel("help.sculptorAutoLayout".localized)

            // Prominent Done (Esc) Button
            Button {
                store.triggerControlHaptic(.levelChange)
                store.setLiveRailEditingMode(false)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("sculptor.dock.done".localized)
                        .font(tokens.displayFont(size: 10.5, weight: .bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundColor(tokens.primaryAccent.contrastingSolidInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.primaryAccent)
                )
            }
            .buttonStyle(.tactile)
            .keyboardShortcut(.cancelAction)
            .help("help.sculptorDone".localized)
            .accessibilityLabel("help.sculptorDone".localized)
        }
    }

    /// Inline banner shown while Live Preview is active so the user knows why
    /// screen edges are rehearsing breathing and how to return to sculpting.
    private var livePreviewBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.fill")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundColor(accentInk)

            Text(
                SettingsUXCopy.text(
                    "sculptor.dock.previewActiveBanner",
                    "Live Preview active — hover screen edges to test breathing, or exit to keep sculpting."
                )
            )
            .font(tokens.bodyFont(size: 9.5, weight: .medium))
            .foregroundColor(tokens.hudPrimaryInk)
            .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.isRehearsingBreathingInSculptor = false
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text(SettingsUXCopy.text("sculptor.dock.exitPreview", "Exit Preview"))
                    .font(tokens.bodyFont(size: 9, weight: .bold))
                    .foregroundColor(accentInk)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(accentInk.opacity(isDark ? 0.20 : 0.14))
                    )
            }
            .buttonStyle(.tactile)
            .help("help.sculptorPreview".localized)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(accentInk.opacity(isDark ? 0.14 : 0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .stroke(accentInk.opacity(0.35), lineWidth: 0.8)
                )
        )
    }

    // MARK: - Unmounted Dock

    @ViewBuilder
    private var unmountedDock: some View {
        let unmounted = store.pods.filter { !$0.isEnabled }

        if unmounted.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 11))
                    .foregroundColor(accentInk)
                Text("sculptor.dock.allMounted".localized)
                    .font(tokens.bodyFont(size: 10.5, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                unmountedDockStatusLine(unmountedCount: unmounted.count)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(unmounted) { pod in
                            unmountedPodChip(pod)
                        }
                    }
                }
            }
        }
    }

    /// The hint above the chips: what a drag in flight will do, or the idle tip.
    @ViewBuilder
    private func unmountedDockStatusLine(unmountedCount: Int) -> some View {
        HStack(spacing: 6) {
            Text("sculptor.dock.unmounted".localized)
                .font(tokens.bodyFont(size: 10, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)

            Text("\(unmountedCount)")
                .font(tokens.monoFont(size: 8.5, weight: .bold))
                .foregroundColor(accentInk)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Capsule()
                        .fill(accentInk.opacity(isDark ? 0.18 : 0.12))
                )

            Spacer(minLength: 4)

            if let draggedId = store.externalDraggedPodId,
               let draggedPod = store.pods.first(where: { $0.id == draggedId }) {
                if let targetPodId = store.externalDragTargetPodId,
                   let targetPod = store.pods.first(where: { $0.id == targetPodId }) {
                    Text(String(format: "sculptor.releaseToStackWith".localized, draggedPod.name, targetPod.name))
                        .font(tokens.bodyFont(size: 9.5, weight: .bold))
                        .foregroundColor(tokens.warningAccent.adaptiveInk(for: tokens.colorScheme))
                } else if let targetEdge = store.externalDragTargetEdge {
                    let railName = (targetEdge == .left ? "sculptor.rail.left" : "sculptor.rail.right").localized
                    Text(String(format: "sculptor.releaseToMount".localized, draggedPod.name, railName))
                        .font(tokens.bodyFont(size: 9.5, weight: .bold))
                        .foregroundColor(accentInk)
                } else {
                    Text(String(format: "sculptor.dragToRail".localized, draggedPod.name))
                        .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                }
            } else {
                Text("sculptor.dragTip".localized)
                    .font(tokens.bodyFont(size: 9, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
            }
        }
    }

    /// One unmounted plugin chip: identity, mount buttons, and its drag-to-rail
    /// gesture.
    private func unmountedPodChip(_ pod: SlotPod) -> some View {
        let podColor = palette.podInkColor(for: pod.id, store: store, colorScheme: tokens.colorScheme)
        let isBeingDragged = (store.externalDraggedPodId == pod.id)

        return HStack(spacing: 5) {
            Image(systemName: pod.systemIcon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(podColor)

            Text(pod.name)
                .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.mountPod(id: pod.id, to: .left)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("+L")
                    .font(tokens.monoFont(size: 9, weight: .bold))
                    .foregroundColor(accentInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(accentInk.opacity(isDark ? 0.18 : 0.12))
                    )
            }
            .buttonStyle(.tactile)
            .help(String(format: "help.mountLeftRail".localized, pod.name))
            .accessibilityLabel(String(format: "help.mountLeftRail".localized, pod.name))

            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.mountPod(id: pod.id, to: .right)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("+R")
                    .font(tokens.monoFont(size: 9, weight: .bold))
                    .foregroundColor(accentInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(accentInk.opacity(isDark ? 0.18 : 0.12))
                    )
            }
            .buttonStyle(.tactile)
            .help(String(format: "help.mountRightRail".localized, pod.name))
            .accessibilityLabel(String(format: "help.mountRightRail".localized, pod.name))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(isBeingDragged ? podColor.opacity(isDark ? 0.26 : 0.16) : tokens.controlElevatedFill)
                .overlay(
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .stroke(
                            isBeingDragged ? tokens.warningAccent : podColor.opacity(isDark ? 0.45 : 0.35),
                            lineWidth: isBeingDragged ? 1.6 : 1.0
                        )
                )
        )
        .scaleEffect(isBeingDragged ? 1.04 : 1.0)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { _ in
                    let screenLoc = NSEvent.mouseLocation
                    let screenFrame = SculptorScreenResolver.activeVisibleFrame()
                    store.updateExternalPodDrag(
                        podId: pod.id,
                        screenPoint: screenLoc,
                        screenFrame: screenFrame
                    )
                }
                .onEnded { _ in
                    let screenFrame = SculptorScreenResolver.activeVisibleFrame()
                    withAnimation(PurahMotionPolicy.drawerEntrance) {
                        store.commitExternalPodDrag(
                            podId: pod.id,
                            screenFrame: screenFrame
                        )
                    }
                }
        )
    }
}
