// Sources/PurahApp/WindowControllers/ScreenEdgeCoordinator.swift
import AppKit
import SwiftUI
import Observation
import PurahCore
import PurahUI

@MainActor
private final class SculptorDockPanel: NSPanel {
    private let store: PurahWorkspaceStore

    init(contentRect: NSRect, store: PurahWorkspaceStore) {
        self.store = store
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.hidesOnDeactivate = false
        self.collectionBehavior = store.overlayCollectionBehavior
    }

    func applyCollectionBehavior() {
        let target = store.overlayCollectionBehavior
        if self.collectionBehavior != target {
            self.collectionBehavior = target
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown && event.keyCode == 53 {
            if store.activeContextMenuScreenFrame != nil {
                store.onDismissContextMenu?()
                store.activeContextMenuScreenFrame = nil
                return true
            }
            if store.activeDropdownScreenFrame != nil {
                PurahDropdownCoordinator.dismissAll()
                store.activeDropdownScreenFrame = nil
                return true
            }
            if store.isLiveRailEditingMode {
                store.setLiveRailEditingMode(false)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
public final class ScreenEdgeCoordinator {
    private let store: PurahWorkspaceStore
    private var leftRailWindow: AmbientRailWindow?
    private var rightRailWindow: AmbientRailWindow?
    private var sculptorDockWindow: NSPanel?
    private var sculptorDockMeasuredHeight: CGFloat = 0
    private var sculptorDockWasOnboarding: Bool = false
    public private(set) var activeScreen: NSScreen?
    public private(set) var activeDisplayID: CGDirectDisplayID?
    public private(set) var isFrozen: Bool = false
    private var isDismissingEdge: [MountEdge: Bool] = [:]
    private var collapseTasks: [MountEdge: Task<Void, Never>] = [:]
    private var previouslyHadPinnedEdge: [MountEdge: Bool] = [.left: false, .right: false]
    nonisolated(unsafe) private var screenChangeObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var fullScreenPreferenceObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var activeSpaceObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var wakeObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var screensDidWakeObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var sessionDidBecomeActiveObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var screenUnlockedObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var didUnhideObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var delayedRecoveryTask: Task<Void, Never>?
    private var cachedScreens: [NSScreen] = []

    /// Test hook allowing headless unit tests to inspect collection behavior
    /// of active rail and sculptor panels without exposing private storage.
    internal var panelCollectionBehaviors: [NSWindow.CollectionBehavior] {
        [leftRailWindow?.collectionBehavior, rightRailWindow?.collectionBehavior, sculptorDockWindow?.collectionBehavior]
            .compactMap { $0 }
    }

    internal var activeRailWindows: [AmbientRailWindow] {
        [leftRailWindow, rightRailWindow].compactMap { $0 }
    }

    public init(store: PurahWorkspaceStore) {
        self.store = store
        self.cachedScreens = NSScreen.screens
        self.previouslyHadPinnedEdge = [
            .left: store.hasPinnedItem(on: .left),
            .right: store.hasPinnedItem(on: .right)
        ]
        setupScreenNotifications()
        rebuildWindows()
        armPinnedCanvasObservation()
    }

    deinit {
        delayedRecoveryTask?.cancel()
        if let observer = screenChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = fullScreenPreferenceObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = didUnhideObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        if let observer = activeSpaceObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = wakeObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = screensDidWakeObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = sessionDidBecomeActiveObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = screenUnlockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    private func setupScreenNotifications() {
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleScreenTopologyChanged(screens: NSScreen.screens)
            }
        }

        fullScreenPreferenceObserver = NotificationCenter.default.addObserver(
            forName: PurahWorkspaceStore.showInFullScreenSpacesDidChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyCollectionBehavior()
            }
        }

        didUnhideObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didUnhideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleWakeOrSessionRecovery()
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        activeSpaceObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleActiveSpaceDidChange()
            }
        }

        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleSystemDidWake()
            }
        }

        screensDidWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleWakeOrSessionRecovery()
            }
        }

        sessionDidBecomeActiveObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleWakeOrSessionRecovery()
            }
        }

        screenUnlockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleWakeOrSessionRecovery()
            }
        }
    }

    public func applyCollectionBehavior() {
        leftRailWindow?.applyCollectionBehavior()
        rightRailWindow?.applyCollectionBehavior()
        (sculptorDockWindow as? SculptorDockPanel)?.applyCollectionBehavior()
    }

    public func ensureRailsVisibleIfNeeded(forceRejoinSpaces: Bool = false) {
        guard !isFrozen, !store.isRailsFrozen else { return }
        for win in [leftRailWindow, rightRailWindow].compactMap({ $0 }) {
            if forceRejoinSpaces || !win.isOnActiveSpace || !win.isVisible {
                win.ensureVisibleOnActiveSpace(forceRejoinSpaces: true)
            }
        }
    }

    internal func handleScreenTopologyChanged(screens: [NSScreen]) {
        EdgeMouseMonitor.updateCachedScreenEdges()
        cachedScreens = screens
        if screens.isEmpty {
            teardownWindowsForZeroScreens()
            return
        }
        rebuildWindows()
    }

    internal func handleActiveSpaceDidChange() {
        EdgeMouseMonitor.updateCachedScreenEdges()
        cachedScreens = NSScreen.screens
        guard !cachedScreens.isEmpty else {
            teardownWindowsForZeroScreens()
            return
        }
        applyCollectionBehavior()
        leftRailWindow?.updateFrame(display: true)
        rightRailWindow?.updateFrame(display: true)
        rebuildWindows()
        ensureRailsVisibleIfNeeded(forceRejoinSpaces: false)
    }

    internal func handleSystemDidWake() {
        handleWakeOrSessionRecovery()
    }

    internal func handleWakeOrSessionRecovery() {
        EdgeMouseMonitor.updateCachedScreenEdges()
        EdgeMouseMonitor.shared?.resetEdgeStateIfBound(to: self)
        cachedScreens = NSScreen.screens
        store.invalidateLayoutCache()
        guard !cachedScreens.isEmpty else {
            teardownWindowsForZeroScreens()
            return
        }
        guard !isFrozen, !store.isRailsFrozen else {
            return
        }
        rebuildWindows()
        ensureRailsVisibleIfNeeded(forceRejoinSpaces: true)
        scheduleDelayedVisibilityRecovery()
    }

    private func scheduleDelayedVisibilityRecovery() {
        delayedRecoveryTask?.cancel()
        delayedRecoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.delayedRecoveryTask = nil
            guard !NSScreen.screens.isEmpty, !self.isFrozen, !self.store.isRailsFrozen else { return }
            self.cachedScreens = NSScreen.screens
            self.ensureRailsVisibleIfNeeded(forceRejoinSpaces: true)
        }
    }

    internal func teardownWindowsForZeroScreens() {
        delayedRecoveryTask?.cancel()
        delayedRecoveryTask = nil
        for task in collapseTasks.values {
            task.cancel()
        }
        collapseTasks.removeAll()
        isDismissingEdge.removeAll()
        dismissFloatingOverlaysAndInvalidateLayout()
        activeScreen = nil
        activeDisplayID = nil
        leftRailWindow?.close()
        leftRailWindow = nil
        rightRailWindow?.close()
        rightRailWindow = nil
        sculptorDockWindow?.orderOut(nil)
        sculptorDockWindow = nil
        sculptorDockMeasuredHeight = 0
        sculptorDockWasOnboarding = false
    }

    internal func dismissFloatingOverlaysAndInvalidateLayout() {
        store.onDismissPreviewPanel?()
        store.onDismissContextMenu?()
        PurahDropdownCoordinator.dismissAll()
        store.activePreviewScreenFrame = nil
        store.activeDropdownScreenFrame = nil
        store.activeContextMenuScreenFrame = nil
        store.invalidateLayoutCache()
    }

    public func targetScreen(for point: NSPoint? = nil) -> NSScreen? {
        if cachedScreens.isEmpty {
            cachedScreens = NSScreen.screens
        }
        let all = cachedScreens
        guard !all.isEmpty else { return nil }

        let resolvedPoint: NSPoint? = {
            if let point { return point }
            guard store.displayTargetMode == .followCursor else { return nil }
            return EdgeMouseMonitor.isTestingEnvironment
                ? (all.first?.frame.origin ?? .zero)
                : NSEvent.mouseLocation
        }()

        return DisplaySelector.selectScreen(
            from: all,
            mode: store.displayTargetMode,
            cursorPoint: resolvedPoint,
            activeDisplayID: activeDisplayID,
            mainScreen: NSScreen.main
        )
    }

    public func updateActiveScreenIfNeeded(for point: NSPoint) {
        guard store.displayTargetMode == .followCursor else { return }
        guard let newScreen = targetScreen(for: point) else { return }
        let newID = DisplaySelector.displayID(for: newScreen)
        let isSameScreen: Bool = if let activeDisplayID, activeDisplayID != 0, newID != 0 {
            activeDisplayID == newID
        } else {
            newScreen === activeScreen || newScreen.frame == activeScreen?.frame
        }
        guard !isSameScreen else { return }
        relocateToScreen(newScreen)
    }

    public func relocateToScreen(_ screen: NSScreen) {
        let newDisplayID = DisplaySelector.displayID(for: screen)
        let didChangeDisplay: Bool = {
            if let prevID = activeDisplayID, prevID != 0, newDisplayID != 0 {
                return prevID != newDisplayID
            }
            if let prevScreen = activeScreen {
                return prevScreen !== screen && prevScreen.frame != screen.frame
            }
            return false
        }()

        if didChangeDisplay {
            dismissFloatingOverlaysAndInvalidateLayout()
        }

        self.activeScreen = screen
        self.activeDisplayID = newDisplayID != 0 ? newDisplayID : nil
        leftRailWindow?.relocate(to: screen)
        rightRailWindow?.relocate(to: screen)
        if let panel = sculptorDockWindow, store.isLiveRailEditingMode {
            (panel as? SculptorDockPanel)?.applyCollectionBehavior()
            let targetHeight = sculptorDockMeasuredHeight > 0
                ? clampedSculptorDockHeight(sculptorDockMeasuredHeight, visibleRect: screen.visibleFrame)
                : panel.frame.height
            panel.setFrame(sculptorDockFrame(for: screen, height: targetHeight), display: true)
        }
    }

    public func rebuildWindows() {
        let currentScreens = cachedScreens.isEmpty ? NSScreen.screens : cachedScreens
        guard !currentScreens.isEmpty,
              let screen = targetScreen() ?? NSScreen.main ?? currentScreens.first else {
            teardownWindowsForZeroScreens()
            return
        }
        let resolvedDisplayID = DisplaySelector.displayID(for: screen)
        if let prevID = activeDisplayID, prevID != 0, resolvedDisplayID != 0, prevID != resolvedDisplayID {
            dismissFloatingOverlaysAndInvalidateLayout()
        }
        self.activeScreen = screen
        self.activeDisplayID = resolvedDisplayID != 0 ? resolvedDisplayID : nil

        let isLiveEditing = store.isLiveRailEditingMode
        let isSculptingRails = isLiveEditing
            && !store.isRehearsingBreathingInSculptor
            && !store.isOnboardingGuideShowingAmbientRail
        let leftEnabled = isLiveEditing || store.pods.contains { $0.edge == .left && $0.isEnabled }
        let rightEnabled = isLiveEditing || store.pods.contains { $0.edge == .right && $0.isEnabled }

        // Smart single-rail sleep: close and release window if rail has zero enabled pods (unless in Live Rail Sculptor mode)
        if leftEnabled {
            if let existing = leftRailWindow {
                existing.coordinator = self
                existing.relocate(to: screen)
            } else {
                let win = AmbientRailWindow(edge: .left, screen: screen, store: store)
                win.coordinator = self
                leftRailWindow = win
            }
            let hasActiveOrPendingLeft = store.activePod?.edge == .left || store.isPendingDrawerActivation(on: .left)
            if isSculptingRails {
                leftRailWindow?.setExpanded(true)
                leftRailWindow?.setInteractive(true)
            } else if hasActiveOrPendingLeft {
                leftRailWindow?.setExpanded(true)
                leftRailWindow?.setInteractive(true)
            } else if store.hasPinnedItem(on: .left) {
                // Keep canvas expanded so restored pinned cards are never clipped, while preserving
                // click-through until the pointer actually enters the pinned card.
                leftRailWindow?.setExpanded(true)
                leftRailWindow?.setInteractive(false)
            } else {
                leftRailWindow?.setExpanded(false)
                leftRailWindow?.setInteractive(false)
            }
            leftRailWindow?.ensureVisibleOnActiveSpace(forceRejoinSpaces: false)
        } else {
            leftRailWindow?.close()
            leftRailWindow = nil
        }

        if rightEnabled {
            if let existing = rightRailWindow {
                existing.coordinator = self
                existing.relocate(to: screen)
            } else {
                let win = AmbientRailWindow(edge: .right, screen: screen, store: store)
                win.coordinator = self
                rightRailWindow = win
            }
            let hasActiveOrPendingRight = store.activePod?.edge == .right || store.isPendingDrawerActivation(on: .right)
            if isSculptingRails {
                rightRailWindow?.setExpanded(true)
                rightRailWindow?.setInteractive(true)
            } else if hasActiveOrPendingRight {
                rightRailWindow?.setExpanded(true)
                rightRailWindow?.setInteractive(true)
            } else if store.hasPinnedItem(on: .right) {
                rightRailWindow?.setExpanded(true)
                rightRailWindow?.setInteractive(false)
            } else {
                rightRailWindow?.setExpanded(false)
                rightRailWindow?.setInteractive(false)
            }
            rightRailWindow?.ensureVisibleOnActiveSpace(forceRejoinSpaces: false)
        } else {
            rightRailWindow?.close()
            rightRailWindow = nil
        }

        previouslyHadPinnedEdge = [
            .left: store.hasPinnedItem(on: .left),
            .right: store.hasPinnedItem(on: .right)
        ]

        if isLiveEditing {
            let visibleRect = screen.visibleFrame
            if sculptorDockWasOnboarding != store.isOnboardingGuideActive {
                sculptorDockMeasuredHeight = 0
                sculptorDockWasOnboarding = store.isOnboardingGuideActive
            }
            let defaultDockHeight: CGFloat = store.isOnboardingGuideActive ? 430 : 96
            let dockHeight: CGFloat = sculptorDockMeasuredHeight > 0
                ? clampedSculptorDockHeight(sculptorDockMeasuredHeight, visibleRect: visibleRect)
                : defaultDockHeight
            let dockFrame = sculptorDockFrame(for: screen, height: dockHeight)

            if let existingDock = sculptorDockWindow {
                (existingDock as? SculptorDockPanel)?.applyCollectionBehavior()
                existingDock.setFrame(dockFrame, display: true)
            } else {
                let panel = SculptorDockPanel(contentRect: dockFrame, store: store)
                panel.contentView = NSHostingView(rootView: LiveRailSculptorDockView(store: store) { [weak self] contentHeight in
                    self?.applySculptorDockContentHeight(contentHeight)
                })
                sculptorDockWindow = panel
            }
            sculptorDockWindow?.makeKeyAndOrderFront(nil)
        } else {
            sculptorDockWindow?.orderOut(nil)
            sculptorDockWindow = nil
            sculptorDockMeasuredHeight = 0
            sculptorDockWasOnboarding = false
        }

        if isFrozen {
            leftRailWindow?.alphaValue = 0.0
            rightRailWindow?.alphaValue = 0.0
            leftRailWindow?.ignoresMouseEvents = true
            rightRailWindow?.ignoresMouseEvents = true
        }
    }

    private func clampedSculptorDockHeight(_ contentHeight: CGFloat, visibleRect: NSRect) -> CGFloat {
        if store.isOnboardingGuideActive {
            return max(min(contentHeight, visibleRect.height - 60), 140)
        }
        return max(min(contentHeight, min(visibleRect.height - 60, 180)), 56)
    }

    private func sculptorDockFrame(for screen: NSScreen, height: CGFloat) -> NSRect {
        let visibleRect = screen.visibleFrame
        let dockWidth: CGFloat = store.isOnboardingGuideActive ? 760 : 720
        let dockX = visibleRect.midX - (dockWidth * 0.5)
        let dockY = visibleRect.maxY - height - 14
        return NSRect(x: dockX, y: dockY, width: dockWidth, height: height)
    }

    /// Both the onboarding guide dock and the normal Sculptor dock are
    /// content-sized. The SwiftUI view measures its own ideal height and this
    /// keeps the AppKit panel — and its top edge — in step with it.
    ///
    /// The measurement is the truth: compare it against the panel's actual
    /// frame rather than a memo of the last value. The memo used to stand in
    /// front of `setFrame`, so a step whose measured height happened to match
    /// a stale memo (or arrived while `rebuildWindows` was mid-flight) never
    /// reached the window.
    private func applySculptorDockContentHeight(_ contentHeight: CGFloat) {
        guard store.isLiveRailEditingMode else { return }
        guard let screen = activeScreen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visibleRect = screen.visibleFrame
        let clampedHeight = clampedSculptorDockHeight(contentHeight, visibleRect: visibleRect)
        sculptorDockMeasuredHeight = clampedHeight
        guard let panel = sculptorDockWindow else { return }
        let targetFrame = sculptorDockFrame(for: screen, height: clampedHeight)
        guard abs(panel.frame.height - targetFrame.height) > 0.01
            || abs(panel.frame.origin.y - targetFrame.origin.y) > 0.01
            || abs(panel.frame.origin.x - targetFrame.origin.x) > 0.01
            || abs(panel.frame.width - targetFrame.width) > 0.01 else { return }
        panel.setFrame(targetFrame, display: true)
    }

    public func setFrozen(_ isFrozen: Bool) {
        self.isFrozen = isFrozen
        if isFrozen {
            dismissDrawer(for: nil)
            leftRailWindow?.animator().alphaValue = 0.0
            rightRailWindow?.animator().alphaValue = 0.0
            leftRailWindow?.ignoresMouseEvents = true
            rightRailWindow?.ignoresMouseEvents = true
        } else {
            leftRailWindow?.animator().alphaValue = 1.0
            rightRailWindow?.animator().alphaValue = 1.0
            // Windows maintain full pass-through by default (ignoresMouseEvents = true), enabled only when cursor is inside cards
            leftRailWindow?.ignoresMouseEvents = true
            rightRailWindow?.ignoresMouseEvents = true
            ensureRailsVisibleIfNeeded(forceRejoinSpaces: false)
        }
    }

    /// Dynamically expands rail canvas from 28pt compact docked width to full drawer canvas width (580pt)
    public func expandCanvas(for edge: MountEdge) {
        guard !isFrozen else { return }
        collapseTasks[edge]?.cancel()
        collapseTasks[edge] = nil
        isDismissingEdge[edge] = false
        let targetWindow = (edge == .left) ? leftRailWindow : rightRailWindow
        if let win = targetWindow, !win.isOnActiveSpace || !win.isVisible {
            win.ensureVisibleOnActiveSpace(forceRejoinSpaces: true)
        }
        targetWindow?.setExpanded(true)
        targetWindow?.setInteractive(true)
    }

    /// Dynamically collapses rail canvas back to 28pt compact width when drawers retract, saving ~20MB framebuffer memory
    public func collapseCanvas(for edge: MountEdge) {
        guard isDismissingEdge[edge] != true else { return }
        let isSculptingRails = store.isLiveRailEditingMode
            && !store.isRehearsingBreathingInSculptor
            && !store.isOnboardingGuideShowingAmbientRail
        let hasActive = (store.activePod?.edge == edge) && (store.activeDrawerPodId != nil || store.activeDrawerItemId != nil)
        let hasPinned = store.hasPinnedItem(on: edge)
        let hasPending = store.isPendingDrawerActivation(on: edge)
        let isHoldingHandoff = store.isHoldingHandoffDrawer(on: edge)
        let isRailDragInteractive = store.isRailDragInteractive(on: edge)
        guard !hasActive && !hasPinned && !hasPending && !isSculptingRails && !isHoldingHandoff && !isRailDragInteractive else { return }

        if edge == .left {
            leftRailWindow?.setExpanded(false)
            leftRailWindow?.setInteractive(false)
        } else {
            rightRailWindow?.setExpanded(false)
            rightRailWindow?.setInteractive(false)
        }
    }

    /// Returns whether the rail window canvas for the given edge is currently expanded
    public func isCanvasExpanded(for edge: MountEdge) -> Bool {
        if edge == .left {
            return leftRailWindow?.isExpanded ?? false
        } else {
            return rightRailWindow?.isExpanded ?? false
        }
    }

    public func setInteractive(_ interactive: Bool, for edge: MountEdge) {
        guard !isFrozen else { return }
        if edge == .left {
            leftRailWindow?.setInteractive(interactive)
        } else {
            rightRailWindow?.setInteractive(interactive)
        }
    }

    public func makeKeyWindow(for edge: MountEdge) {
        guard !isFrozen else { return }
        if edge == .left {
            leftRailWindow?.makeKeyAndOrderFront(nil)
        } else {
            rightRailWindow?.makeKeyAndOrderFront(nil)
        }
    }

    /// Returns whether the rail window for the given edge is currently accepting mouse events.
    public func isCanvasInteractive(for edge: MountEdge) -> Bool {
        if edge == .left {
            return !(leftRailWindow?.ignoresMouseEvents ?? true)
        } else {
            return !(rightRailWindow?.ignoresMouseEvents ?? true)
        }
    }

    /// Observes `store.pinnedDrawerItemIds` so pinning expands a collapsed canvas
    /// without clips, and unpinning the last pinned card on an otherwise idle edge
    /// immediately restores click-through and smoothly collapses the 580pt canvas
    /// after its bezel retraction slide completes.
    private func armPinnedCanvasObservation() {
        withObservationTracking {
            _ = store.pinnedDrawerItemIds
            _ = store.isDrawerPinned
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncCanvasForPinnedStateChange()
                self.armPinnedCanvasObservation()
            }
        }
    }

    internal func syncCanvasForPinnedStateChange() {
        guard !isFrozen else { return }
        let isSculptingRails = store.isLiveRailEditingMode
            && !store.isRehearsingBreathingInSculptor
            && !store.isOnboardingGuideShowingAmbientRail

        for edge in [MountEdge.left, .right] {
            let hasPinned = store.hasPinnedItem(on: edge)
            let hadPinned = previouslyHadPinnedEdge[edge] ?? false
            previouslyHadPinnedEdge[edge] = hasPinned

            if hasPinned && !hadPinned {
                collapseTasks[edge]?.cancel()
                collapseTasks[edge] = nil
                isDismissingEdge[edge] = false
                if edge == .left {
                    leftRailWindow?.setExpanded(true)
                } else {
                    rightRailWindow?.setExpanded(true)
                }
            } else if !hasPinned && hadPinned {
                let hasActive = (store.activePod?.edge == edge)
                    && (store.activeDrawerPodId != nil || store.activeDrawerItemId != nil)
                let hasPending = store.isPendingDrawerActivation(on: edge)
                let isHoldingHandoff = store.isHoldingHandoffDrawer(on: edge)
                let isRailDragInteractive = store.isRailDragInteractive(on: edge)

                guard !hasActive && !hasPending && !isSculptingRails && !isHoldingHandoff && !isRailDragInteractive else {
                    continue
                }

                // Immediately restore zero-block click-through while letting the unpinned
                // card slide cleanly back into the bezel before collapsing to 28pt.
                setInteractive(false, for: edge)
                isDismissingEdge[edge] = true
                scheduleDelayedCanvasCollapse(for: edge)
            }
        }
    }

    private func scheduleDelayedCanvasCollapse(for edge: MountEdge) {
        collapseTasks[edge]?.cancel()
        collapseTasks[edge] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self = self else { return }
            self.isDismissingEdge[edge] = false
            self.collapseTasks[edge] = nil
            self.collapseCanvas(for: edge)
        }
    }

    public func dismissDrawer(for edge: MountEdge? = nil) {
        let targetEdges: [MountEdge] = (edge != nil) ? [edge!] : [.left, .right]
        let exitAnimation = PurahMotionPolicy.resolved(PurahMotionPolicy.drawerExit)

        for targetEdge in targetEdges {
            let activeId = store.activeDrawerItemId ?? store.activeDrawerPodId
            let pod = activeId.flatMap { store.pod(forItemId: $0) }
            let isCurrentOnEdge = (pod?.edge == targetEdge) || (store.activePod?.edge == targetEdge)
            let isPinned = activeId.map { store.isItemPinned(id: $0) } ?? false
            let isPendingOnEdge = store.isPendingDrawerActivation(on: targetEdge)

            if (isCurrentOnEdge && !isPinned) || isPendingOnEdge {
                isDismissingEdge[targetEdge] = true
                if store.handoffActivationHoldEdge == targetEdge {
                    store.clearHandoffActivationHold()
                }
                store.clearPendingDrawerActivation(for: targetEdge)
                store.onDismissPreviewPanel?()
                if store.activeDropdownScreenFrame != nil {
                    PurahDropdownCoordinator.dismissAll()
                }
                store.activePreviewScreenFrame = nil
                store.activeDropdownScreenFrame = nil
                withAnimation(exitAnimation) {
                    store.activeDrawerItemId = nil
                    store.activeDrawerPodId = nil
                    store.hoveredPodId = nil
                    store.invalidateLayoutCache()
                }
            } else if let hoveredId = store.hoveredPodId,
                      store.pod(forItemId: hoveredId)?.edge == targetEdge {
                withAnimation(exitAnimation) {
                    store.hoveredPodId = nil
                    store.invalidateLayoutCache()
                }
            }
            // Reset window to pass-through after drawer retraction so clicks pass directly to underlying apps
            setInteractive(false, for: targetEdge)
            EdgeMouseMonitor.shared?.resetEdgeStateIfBound(to: self, edge: targetEdge)

            // Smoothly collapse window canvas back to compact 28pt width once drawer is 100% tucked inside bezel (~160ms animation + 140ms safe buffer = 300ms)
            scheduleDelayedCanvasCollapse(for: targetEdge)
        }
    }
}
