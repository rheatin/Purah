// Sources/PurahApp/Interaction/EdgeMouseMonitor.swift
import AppKit
import SwiftUI
import Foundation
import CoreGraphics
import PurahCore
import PurahUI

private final class EdgeMouseMonitorTeardown: @unchecked Sendable {
    let tap: CFMachPort?
    let source: CFRunLoopSource?
    let globalMonitor: Any?
    let localMonitor: Any?
    let keyDownMonitor: Any?
    let observers: [any NSObjectProtocol]
    let tasks: [Task<Void, Never>?]

    init(
        tap: CFMachPort?,
        source: CFRunLoopSource?,
        globalMonitor: Any?,
        localMonitor: Any?,
        keyDownMonitor: Any?,
        observers: [any NSObjectProtocol],
        tasks: [Task<Void, Never>?]
    ) {
        self.tap = tap
        self.source = source
        self.globalMonitor = globalMonitor
        self.localMonitor = localMonitor
        self.keyDownMonitor = keyDownMonitor
        self.observers = observers
        self.tasks = tasks
    }

    @MainActor
    func perform() {
        for task in tasks {
            task?.cancel()
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
        }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

@MainActor
public final class EdgeMouseMonitor {
    private let store: PurahWorkspaceStore
    private weak var coordinator: ScreenEdgeCoordinator?
    private var velocityTracker = VelocityTracker()
    nonisolated(unsafe) internal var pushAccumulator = PushForceAccumulator()
    private let flingDetector = FlingIntentDetector()
    nonisolated(unsafe) private var globalMonitor: Any?
    nonisolated(unsafe) private var localMonitor: Any?
    nonisolated(unsafe) private var keyDownMonitor: Any?
    nonisolated(unsafe) private var menuTrackingObservers: [NSObjectProtocol] = []
    private var isMenuTracking = false
    nonisolated(unsafe) private var eventTap: CFMachPort?
    nonisolated(unsafe) private var runLoopSource: CFRunLoopSource?
    /// `tapCreate` fails without Input Monitoring, and it was retried on
    /// every mouse move. Wait between attempts once it has failed.
    private var eventTapRetryAfter: Date = .distantPast
    private var leftExitGraceTask: Task<Void, Never>?
    private var rightExitGraceTask: Task<Void, Never>?
    private var initialDwellTask: Task<Void, Never>?
    private var dwellTelemetryTask: Task<Void, Never>?
    private var portalHoverTask: Task<Void, Never>?
    private var flingSettleTask: Task<Void, Never>?
    private var flingSettleEdge: MountEdge?
    private var activePortalDirection: Int?
    private var activePortalEdge: MountEdge?
    private var currentDwellCandidatePodId: String?
    private var currentDwellEdge: MountEdge?
    /// Tracks an edge whose rail canvas was silently pre-expanded to 580pt at the start of a hover dwell,
    /// so we can collapse it back to 28pt if the dwell aborts without opening a drawer.
    private var dwellPreExpandedEdge: MountEdge?
    private var lastCandidatePodId: String?
    private var lastCandidateEdge: MountEdge?
    private var candidateHoverStartTime: Date?
    private var wasAtAbsoluteBezel: Bool = false
    private var bezelArrivalTime: Date? = nil
    private var bezelEdge: MountEdge? = nil
    private var dragBandDwellStarts: [MountEdge: Date] = [:]
    private var systemDragWatchTask: Task<Void, Never>?
    private var isSystemDragActive: Bool = false
    private var isRunning: Bool = false
    public private(set) var isFrozen: Bool = false
    public static weak var shared: EdgeMouseMonitor?
    nonisolated(unsafe) internal static var cachedScreenHorizontalEdges: [(minX: CGFloat, maxX: CGFloat)] = []
    /// Test hook simulating an active HID `CGEventTap` so unit tests can verify
    /// that `processMouse` never double-accumulates push force deltas.
    internal var isEventTapActiveForTesting: Bool = false

    nonisolated static let flingSettleDelay: TimeInterval = 0.055

    public static func horizontalEdges(from displays: [DisplayDescriptor]) -> [(minX: CGFloat, maxX: CGFloat)] {
        displays.map { ($0.visibleFrame.minX, $0.visibleFrame.maxX) }
    }

    public static func updateCachedScreenEdges() {
        cachedScreenHorizontalEdges = horizontalEdges(from: DisplaySelector.descriptors(for: NSScreen.screens))
    }

    /// Test hooks to mock screen visible frame, multi-display topology, key-window focus, and mouse location in headless unit tests.
    public var customTargetVisibleRect: CGRect?
    public var customCurrentMouseLocation: NSPoint?
    public var customDisplays: [DisplayDescriptor]?
    public var customHasKeyWindow: Bool?

    public static var isTestingEnvironment: Bool {
        NSClassFromString("XCTest") != nil ||
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
        ProcessInfo.processInfo.arguments.contains(where: { $0.contains("swiftpm-testing-helper") || $0.contains("xctest") })
    }

    private var effectiveEdgeTriggerWidth: CGFloat {
        max(CGFloat(store.railBarWidth), 4.0)
    }

    nonisolated static let dragBandDwellDuration: TimeInterval = 0.250

    nonisolated static func dragBandDwellSatisfied(
        now: Date,
        start: Date?,
        minimum: TimeInterval = dragBandDwellDuration
    ) -> Bool {
        guard let start else { return false }
        return now.timeIntervalSince(start) >= minimum
    }

    public init(store: PurahWorkspaceStore, coordinator: ScreenEdgeCoordinator? = nil) {
        self.store = store
        self.coordinator = coordinator
        Self.shared = self
        store.onLocalMouseMove = { [weak self] event in
            self?.handleMouse(event: event)
        }
        observeMenuTracking()
    }

    public func setFrozen(_ isFrozen: Bool) {
        self.isFrozen = isFrozen
        if isFrozen {
            stopSystemDragWatch(clearHoverState: true)
            resetDragBandDwell()
            leftExitGraceTask?.cancel()
            leftExitGraceTask = nil
            rightExitGraceTask?.cancel()
            rightExitGraceTask = nil
            cancelInitialDwell()
            cancelPortalHover()
            cancelFlingSettle()
            pushAccumulator.reset()
            velocityTracker.reset()
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            lastCandidatePodId = nil
            lastCandidateEdge = nil
            candidateHoverStartTime = nil
            tearDownEventTap()
        } else {
            eventTapRetryAfter = .distantPast
            updateEventTapState()
        }
    }

    public func cancelInitialDwell(collapsePreExpandedCanvas: Bool = true) {
        initialDwellTask?.cancel()
        initialDwellTask = nil
        dwellTelemetryTask?.cancel()
        dwellTelemetryTask = nil
        currentDwellCandidatePodId = nil
        currentDwellEdge = nil
        if collapsePreExpandedCanvas {
            collapsePreExpandedDwellCanvasIfIdle()
        }
    }

    private func collapsePreExpandedDwellCanvasIfIdle() {
        guard let edge = dwellPreExpandedEdge else { return }
        dwellPreExpandedEdge = nil
        let hasActive = (store.activePod?.edge == edge) && (store.activeDrawerPodId != nil || store.activeDrawerItemId != nil)
        let hasPending = store.isPendingDrawerActivation(on: edge)
        let hasPinned = store.hasPinnedItem(on: edge)
        if !hasActive && !hasPending && !hasPinned {
            coordinator?.setInteractive(false, for: edge)
            coordinator?.collapseCanvas(for: edge)
        }
    }

    public func cancelPortalHover() {
        portalHoverTask?.cancel()
        portalHoverTask = nil
        activePortalDirection = nil
        activePortalEdge = nil
    }

    private func cancelFlingSettle(for edge: MountEdge? = nil) {
        if let edge, flingSettleEdge != edge {
            return
        }
        flingSettleTask?.cancel()
        flingSettleTask = nil
        flingSettleEdge = nil
    }

    public func resetEdgeState(for edge: MountEdge? = nil) {
        guard let edge else {
            resetDragBandDwell()
            cancelInitialDwell()
            cancelPortalHover()
            cancelFlingSettle()
            leftExitGraceTask?.cancel()
            leftExitGraceTask = nil
            rightExitGraceTask?.cancel()
            rightExitGraceTask = nil
            pushAccumulator.reset()
            velocityTracker.reset()
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            lastCandidatePodId = nil
            lastCandidateEdge = nil
            candidateHoverStartTime = nil
            return
        }

        // Edge-scoped reset: dismissing one rail must never cancel an in-flight
        // dwell, push-force gesture, or portal hover happening on the opposite rail.
        dragBandDwellStarts[edge] = nil
        cancelExitGrace(for: edge)
        cancelFlingSettle(for: edge)
        if currentDwellEdge == edge || dwellPreExpandedEdge == edge {
            cancelInitialDwell(collapsePreExpandedCanvas: dwellPreExpandedEdge == edge)
        }
        if activePortalEdge == edge {
            cancelPortalHover()
        }
        if bezelEdge == edge || bezelEdge == nil {
            pushAccumulator.reset()
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
        }
        if lastCandidateEdge == edge {
            lastCandidatePodId = nil
            lastCandidateEdge = nil
            candidateHoverStartTime = nil
        }
    }

    internal func resetEdgeStateIfBound(to coordinator: ScreenEdgeCoordinator, edge: MountEdge? = nil) {
        guard self.coordinator === coordinator else { return }
        resetEdgeState(for: edge)
    }

    public func start() {
        guard !Self.isTestingEnvironment else {
            isRunning = true
            return
        }
        stop()
        isRunning = true
        armDrawerDragWatch()
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            switch event.type {
            case .leftMouseDown:
                self?.handleLeftMouseDown(isGlobal: true)
            case .leftMouseDragged, .leftMouseUp:
                self?.handleDrag(event: event)
            default:
                self?.handleMouse(event: event)
            }
        }
        // `.mouseMoved` is deliberately absent: moves over Purah's own windows
        // already arrive through `PassThroughHostingView.mouseMoved` →
        // `store.onLocalMouseMove`, so watching them here ran the dwell and
        // push-force pipeline twice for every pixel.
        let localMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
            switch event.type {
            case .leftMouseDown:
                self?.handleLeftMouseDown(isGlobal: false)
            case .leftMouseDragged, .leftMouseUp:
                self?.handleDrag(event: event)
            default:
                self?.handleMouse(event: event)
            }
            return event
        }
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            if event.keyCode == 53, self.handleEscapeKey() {
                return nil
            }
            return event
        }
        updateEventTapState()
    }

    /// Returns true when the current first responder owns Escape locally
    /// (Terminal, AI Composer, active CJK IME composition, or an inline
    /// TextField editor such as Find bars, Todo quick-add, or search fields).
    internal static func shouldYieldEscape(to responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        let responderType = String(describing: type(of: responder))
        if responderType.contains("Terminal") || responderType.contains("AIComposer") {
            return true
        }
        if let textInput = responder as? any NSTextInputClient, textInput.hasMarkedText() {
            return true
        }
        if let textView = responder as? NSTextView, textView.isFieldEditor {
            return true
        }
        return false
    }

    /// Unified outer-to-inner Escape hierarchy shared by `EdgeMouseMonitor` and `AmbientRailWindow`.
    /// Priority: Context Menu -> Inline Dropdown -> Hover Preview Sidecar -> Live Rail Sculptor Mode -> Active/Pending Unpinned Drawer.
    @discardableResult
    internal static func dispatchEscape(
        store: PurahWorkspaceStore,
        coordinator: ScreenEdgeCoordinator? = nil,
        firstResponder: NSResponder? = nil
    ) -> Bool {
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
        if store.activePreviewScreenFrame != nil {
            store.onDismissPreviewPanel?()
            store.activePreviewScreenFrame = nil
            return true
        }
        if store.isLiveRailEditingMode {
            store.setLiveRailEditingMode(false)
            return true
        }

        let activeId = store.activeDrawerItemId ?? store.activeDrawerPodId
        let hasActiveUnpinned = activeId.map { !store.isItemPinned(id: $0) } ?? false
        let hasPending = store.isPendingDrawerActivation(on: .left)
            || store.isPendingDrawerActivation(on: .right)

        if hasActiveUnpinned || hasPending {
            guard !shouldYieldEscape(to: firstResponder) else {
                return false
            }
            if hasActiveUnpinned, let activeEdge = store.activePod?.edge, let coordinator {
                coordinator.dismissDrawer(for: activeEdge)
            } else {
                withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.drawerExit)) {
                    store.dismissActiveDrawer()
                }
            }
            return true
        }
        return false
    }

    /// Handles Escape (`keyCode == 53`) only when a Purah overlay window/panel is key (`NSApp.keyWindow != nil`),
    /// so Escape is never stolen from Vim, Xcode, or Purah's Preferences/sheet windows.
    /// Priority: Context Menu -> Inline Dropdown -> Hover Preview -> Live Rail Sculptor Mode -> Active/Pending Unpinned Drawer.
    @discardableResult
    public func handleEscapeKey(
        hasKeyWindow: Bool? = nil,
        firstResponderOverride: NSResponder? = nil
    ) -> Bool {
        let keyWin = NSApp?.keyWindow
        let explicitKeyWindow = hasKeyWindow ?? customHasKeyWindow
        let isPurahKey: Bool
        if let explicitKeyWindow {
            isPurahKey = explicitKeyWindow
        } else if let keyWin {
            // Titled windows (Preferences, modal dialogs, shortcut recorder sheets) own their own Escape.
            isPurahKey = !keyWin.styleMask.contains(.titled)
        } else {
            isPurahKey = false
        }
        guard isPurahKey else { return false }

        return Self.dispatchEscape(
            store: store,
            coordinator: coordinator,
            firstResponder: firstResponderOverride ?? keyWin?.firstResponder
        )
    }

    /// Keeps the rail awake while a drag session passes over it.
    ///
    /// Inbound drags emit `leftMouseDragged` instead of `mouseMoved`, and the panel switched to
    /// click-through (`ignoresMouseEvents = true`) the moment the cursor left the rail to pick the
    /// file up. Without this the drop could never be delivered.
    ///
    /// The hit region is the drawer card's 2D bounding box (`isPointInsideAnyDrawerCard`) plus the
    /// rail band — **not** the narrow overshoot corridor, which only hugs the bezel and misses the
    /// card body where the drop targets actually live.
    ///
    /// This is not the hover trigger: it skips the dwell/push-force pipeline, and only expands the
    /// drawer of a pod that actually accepts the dragged payload.
    /// Observes `.leftMouseDown` *before* CoreDrag swallows `.leftMouseDragged` from
    /// global event monitors. Also clears a transient post-handoff drawer hold when
    /// the user clicks outside the held drawer card.
    private func handleLeftMouseDown(isGlobal: Bool) {
        let now = Date()
        if store.isHoldingHandoffDrawer(on: nil, now: now),
           let heldEdge = store.handoffActivationHoldEdge {
            let point = NSEvent.mouseLocation
            let screen = coordinator?.targetScreen(for: point) ?? NSScreen.main ?? NSScreen.screens.first
            let visibleRect = customTargetVisibleRect ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let insideHeldCard = isPointInsideInteractiveRegion(point: point, visibleRect: visibleRect, edge: heldEdge)
            if !insideHeldCard {
                store.clearHandoffActivationHold()
                if isGlobal {
                    coordinator?.dismissDrawer(for: heldEdge)
                }
            }
        }

        guard isRunning, !isFrozen, !store.isRailsFrozen, !store.isLiveRailEditingMode else {
            return
        }
        startSystemDragWatch()
    }

    private func startSystemDragWatch() {
        systemDragWatchTask?.cancel()
        systemDragWatchTask = nil
        isSystemDragActive = false

        let baselineChangeCount = NSPasteboard(name: .drag).changeCount
        systemDragWatchTask = Task { @MainActor [weak self] in
            var didActivateSystemDrag = false
            while !Task.isCancelled {
                guard let self, self.isRunning else { return }
                guard NSEvent.pressedMouseButtons & 0x1 != 0 else { break }

                if !didActivateSystemDrag {
                    let dragPasteboardChanged = NSPasteboard(name: .drag).changeCount != baselineChangeCount
                    if dragPasteboardChanged || self.store.isDraggingFromDrawer {
                        didActivateSystemDrag = true
                        self.isSystemDragActive = true
                        // Cancel any duplicate drawer-only watch while this unified loop is running.
                        self.drawerDragWatchTask?.cancel()
                        self.drawerDragWatchTask = nil
                        DiagnosticLogger.shared.info(
                            "Drag",
                            "System drag session detected: watching cursor for edge rail drop targets."
                        )
                    }
                }

                if didActivateSystemDrag {
                    if self.isFrozen || self.store.isRailsFrozen || self.store.isLiveRailEditingMode {
                        self.clearRailDragHoverAndCollapseIdleEdges()
                    } else {
                        if !self.store.isDraggingFromDrawer {
                            self.keepOpenDrawersAliveDuringDrag()
                        }
                        self.processDragLocation(NSEvent.mouseLocation, now: Date())
                    }
                }

                try? await Task.sleep(nanoseconds: 40_000_000)
            }

            guard let self else { return }
            self.systemDragWatchTask = nil
            let wasActive = didActivateSystemDrag || self.isSystemDragActive || self.store.isDraggingFromDrawer
            self.isSystemDragActive = false
            guard wasActive else { return }

            // Allow macOS CoreDrag a brief beat to finish delivering `performDragOperation:`
            // on the active drop target before restoring click-through / collapsing idle canvas.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            self.store.isDraggingFromDrawer = false
            self.clearRailDragHoverAndCollapseIdleEdges()
            self.processMouse(point: NSEvent.mouseLocation, now: Date())
        }
    }

    private func stopSystemDragWatch(clearHoverState: Bool) {
        systemDragWatchTask?.cancel()
        systemDragWatchTask = nil
        isSystemDragActive = false
        if clearHoverState {
            clearRailDragHoverAndCollapseIdleEdges()
        }
    }

    private func clearRailDragHoverAndCollapseIdleEdges() {
        let hadLeftDrag = store.isRailDragInteractive(on: .left)
        let hadRightDrag = store.isRailDragInteractive(on: .right)
        resetDragBandDwell()
        store.clearAllRailDragHoverState()
        if hadLeftDrag {
            coordinator?.setInteractive(false, for: .left)
            coordinator?.collapseCanvas(for: .left)
        }
        if hadRightDrag {
            coordinator?.setInteractive(false, for: .right)
            coordinator?.collapseCanvas(for: .right)
        }
    }

    private func handleDrag(event: NSEvent) {
        autoreleasepool {
            guard !isFrozen, !store.isRailsFrozen, !store.isLiveRailEditingMode else {
                clearRailDragHoverAndCollapseIdleEdges()
                return
            }

            if event.type == .leftMouseUp {
                if !isSystemDragActive {
                    clearRailDragHoverAndCollapseIdleEdges()
                    processMouse(point: NSEvent.mouseLocation, now: Date())
                }
                return
            }

            // A drag session emits no `mouseMoved`, so `processMouse` never runs and the
            // exit-grace timer started by `mouseExited` (picking the payload up leaves the rail)
            // would retract an unpinned hover drawer before the payload ever reaches the card.
            // The drawer must survive the whole trip from the source to the rail, so this runs
            // regardless of where the cursor currently is; `leftMouseUp` restores the pipeline.
            if !store.isDraggingFromDrawer { keepOpenDrawersAliveDuringDrag() }

            processDragLocation(NSEvent.mouseLocation, now: Date())
        }
    }

    private func dropCapablePodId(on edge: MountEdge, currentWindowY: CGFloat, totalHeight: Double) -> String? {
        let layoutItems = store.resolvedPhysicalLayout(for: edge, totalHeight: totalHeight)
        let isBreathing = store.isBreathingActive(for: edge)
        guard let matched = layoutItems.first(where: { item in
            let topY = CGFloat(item.startY)
            return currentWindowY >= topY && currentWindowY <= topY + actualOccupiedHeight(for: item, isBreathing: isBreathing)
        }) else { return nil }
        guard let plugin = PluginRegistry.shared.plugin(for: matched.pod.id),
              !plugin.supportedDropTypes.isEmpty || !plugin.handoffTargets.isEmpty else {
            return nil
        }
        return matched.pod.id
    }

    /// Expands the drop-capable pod under the cursor and keeps the rail awake mid-drag.
    func processDragLocation(_ point: NSPoint, now: Date = Date()) {
        coordinator?.updateActiveScreenIfNeeded(for: point)
        let screen = coordinator?.targetScreen(for: point) ?? NSScreen.main ?? NSScreen.screens.first
        let visibleRect = customTargetVisibleRect ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let isWithinVerticalBounds = point.y >= visibleRect.minY && point.y <= visibleRect.maxY
        let barW = max(CGFloat(store.railBarWidth), 4.0)
        let bandWidth = max(CGFloat(store.activeCatchCorridor), max(barW, 28.0))

        let currentWindowY = visibleRect.maxY - point.y
        var nextHoveredPodId: String? = nil

        for edge in [MountEdge.left, .right] {
            let withinBand = RailSpatialEngine.isPointInEdgeTriggerStrip(
                point,
                visibleRect: visibleRect,
                edge: edge,
                triggerWidth: bandWidth
            )
            let insideCard = isWithinVerticalBounds
                && isPointInsideInteractiveRegion(point: point, visibleRect: visibleRect, edge: edge)
            guard withinBand || insideCard else {
                dragBandDwellStarts[edge] = nil
                if store.isRailDragInteractive(on: edge) {
                    store.setRailDragInteractive(false, for: edge)
                    coordinator?.setInteractive(false, for: edge)
                    coordinator?.collapseCanvas(for: edge)
                }
                continue
            }

            if withinBand {
                if let hoveredId = dropCapablePodId(
                    on: edge,
                    currentWindowY: currentWindowY,
                    totalHeight: Double(visibleRect.height)
                ) {
                    nextHoveredPodId = hoveredId
                }
                store.setRailDragInteractive(true, for: edge)
                // Expand canvas while drag-hovering the edge so `PurahRailDropIntentBadgeView`
                // pills are never clipped at the 28pt compact width; `PassThroughHostingView`
                // still restricts `hitTest` to the 28pt rail drop corridor and open cards.
                coordinator?.expandCanvas(for: edge)
                coordinator?.setInteractive(true, for: edge)
            } else {
                store.setRailDragInteractive(false, for: edge)
                coordinator?.setInteractive(true, for: edge)
            }

            if insideCard {
                dragBandDwellStarts[edge] = nil
                // A drag carries no mouseMoved events, so without this the exit-grace timer
                // would retract the drawer mid-drag and the drop would be lost.
                coordinator?.expandCanvas(for: edge)
            } else if withinBand {
                let dwellStart = dragBandDwellStarts[edge] ?? now
                dragBandDwellStarts[edge] = dwellStart
                guard Self.dragBandDwellSatisfied(now: now, start: dwellStart) else { continue }

                // Crossing the edge while selecting text is not a drop intent.
                // Once the payload rests in the band for the threshold, open
                // the Drop Shelf drawer so its 3-zone drop targets are reachable.
                expandDropCapablePodIfNeeded(
                    edge: edge,
                    currentWindowY: currentWindowY,
                    totalHeight: Double(visibleRect.height)
                )
            }
        }

        store.dragHoveredPodId = nextHoveredPodId
    }

    private func resetDragBandDwell() {
        dragBandDwellStarts.removeAll()
    }

    /// Opens the Drop Shelf drawer on drag-dwell so its specialized 3-zone (Link / Move / AirDrop)
    /// card is reachable. All other handoff-capable pods keep their rail bar + drop intent pill
    /// visible so users drop directly onto the rail without a drawer covering the drop target.
    private func expandDropCapablePodIfNeeded(edge: MountEdge, currentWindowY: CGFloat, totalHeight: Double) {
        let layoutItems = store.resolvedPhysicalLayout(for: edge, totalHeight: totalHeight)
        let isBreathing = store.isBreathingActive(for: edge)
        guard let matched = layoutItems.first(where: { item in
            let topY = CGFloat(item.startY)
            return currentWindowY >= topY && currentWindowY <= topY + actualOccupiedHeight(for: item, isBreathing: isBreathing)
        }) else { return }
        guard matched.pod.id == "shelf" else { return }
        guard let plugin = PluginRegistry.shared.plugin(for: matched.pod.id),
              !plugin.supportedDropTypes.isEmpty else { return }
        guard store.activeDrawerPodId != matched.pod.id else { return }

        // One line per drag, so the diagnostics report can answer "did the rail
        // even see the payload?" — the dialog cannot show that any other way.
        if store.activeDrawerPodId == nil {
            DiagnosticLogger.shared.info(
                "Drag",
                "Opened \(matched.pod.id) drawer for an incoming drop on the \(edge == .left ? "left" : "right") rail."
            )
        }
        activatePodDrawer(candidate: matched.pod, matched: matched, currentWindowY: currentWindowY, edge: edge)
        cancelExitGrace(for: edge)
    }

    private func cancelExitGrace(for edge: MountEdge) {
        if edge == .left {
            leftExitGraceTask?.cancel()
            leftExitGraceTask = nil
        } else {
            rightExitGraceTask?.cancel()
            rightExitGraceTask = nil
        }
    }

    /// Suspends exit-grace dismissal for every edge that currently shows a drawer or pinned card.
    ///
    /// Re-applied on every `leftMouseDragged`, so it holds for the whole drag; `leftMouseUp`
    /// runs `processMouse`, which restarts the grace timer naturally.
    private func keepOpenDrawersAliveDuringDrag() {
        let activeEdge = store.activePod?.edge
        for edge in [MountEdge.left, .right] {
            let hasActive = (activeEdge == edge) && (store.activeDrawerPodId != nil || store.activeDrawerItemId != nil)
            guard hasActive || store.hasPinnedItem(on: edge) else { continue }
            cancelExitGrace(for: edge)
        }
    }

    // MARK: - Purah-Owned Drag Sessions

    private var drawerDragWatchTask: Task<Void, Never>?
    private var hasArmedDrawerDragWatch = false

    /// Watches the one flag a Purah drag source sets, and polls the cursor while it is set.
    ///
    /// A drag that starts inside Purah never reaches either mouse monitor: AppKit's drag session
    /// owns the event stream, so no `leftMouseDragged` is delivered and `handleDrag` never ran.
    /// The rail therefore stayed docked and click-through, and a file dragged out of the Drop
    /// Shelf or the Clipboard could not open any other pod's drawer — the drop target inside
    /// that card never became reachable. The cursor position is the one signal still readable,
    /// so it is polled for the length of the drag and nothing longer.
    ///
    /// `start()` can run again after a screen change; only the first call arms, and the chain
    /// below re-arms itself on every change from then on.
    private func armDrawerDragWatch() {
        guard !Self.isTestingEnvironment, !hasArmedDrawerDragWatch else { return }
        hasArmedDrawerDragWatch = true
        observeDrawerDragSessions()
    }

    /// `withObservationTracking` fires once per change, so this **must** re-arm unconditionally.
    ///
    /// It used to guard on an "already observing" flag, which the recursive call then hit — so
    /// the chain died after the first change. The next drag set `isDraggingFromDrawer` with
    /// nothing watching, and since a SwiftUI `.onDrag` never clears it, the flag stuck true and
    /// `processMouse` stopped opening any drawer at all, on either rail.
    private func observeDrawerDragSessions() {
        withObservationTracking {
            _ = store.isDraggingFromDrawer
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.drawerDragStateChanged()
                self?.observeDrawerDragSessions()
            }
        }
    }

    private func drawerDragStateChanged() {
        guard isRunning, store.isDraggingFromDrawer else {
            drawerDragWatchTask?.cancel()
            drawerDragWatchTask = nil
            return
        }
        guard drawerDragWatchTask == nil, systemDragWatchTask == nil else { return }

        // The diagnostics report can then answer "did the rail see my drag?" without a
        // screen recording; the pod-open line is already written by
        // `expandDropCapablePodIfNeeded`.
        DiagnosticLogger.shared.info("Drag", "Purah drag in flight: watching the cursor for drop targets.")

        drawerDragWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard NSEvent.pressedMouseButtons & 0x1 != 0 else {
                    // SwiftUI's `.onDrag` cannot report the end of its own drag, so a source
                    // that never clears the flag would leave this loop (and a stale flag) alive.
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled else { return }
                    self.store.isDraggingFromDrawer = false
                    self.drawerDragWatchTask = nil
                    self.clearRailDragHoverAndCollapseIdleEdges()
                    self.processMouse(point: NSEvent.mouseLocation, now: Date())
                    return
                }
                guard !self.isFrozen, !self.store.isRailsFrozen, !self.store.isLiveRailEditingMode else {
                    self.clearRailDragHoverAndCollapseIdleEdges()
                    try? await Task.sleep(nanoseconds: 40_000_000)
                    continue
                }
                self.processDragLocation(NSEvent.mouseLocation, now: Date())
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
    }

    public func updateEventTapState() {
        guard isRunning, !Self.isTestingEnvironment else {
            tearDownEventTap()
            return
        }
        if !isFrozen && !store.isRailsFrozen && store.edgeTriggerMode == .pushForce {
            if eventTap == nil, Date() >= eventTapRetryAfter {
                setupEventTap()
            }
        } else {
            tearDownEventTap()
        }
    }

    public func stop() {
        isRunning = false
        stopSystemDragWatch(clearHoverState: true)
        resetDragBandDwell()
        drawerDragWatchTask?.cancel()
        drawerDragWatchTask = nil
        leftExitGraceTask?.cancel()
        leftExitGraceTask = nil
        rightExitGraceTask?.cancel()
        rightExitGraceTask = nil
        cancelInitialDwell()
        cancelPortalHover()
        cancelFlingSettle()
        pushAccumulator.reset()
        velocityTracker.reset()
        bezelEdge = nil
        lastCandidateEdge = nil
        tearDownEventTap()
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
    }

    /// An open menu belongs to the card that spawned it, even though its
    /// window is outside the card's hit box. While it tracks, pointer passes
    /// must not retire the drawer underneath it.
    private func observeMenuTracking() {
        let center = NotificationCenter.default
        menuTrackingObservers.append(
            center.addObserver(
                forName: NSMenu.didBeginTrackingNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.beginMenuTracking()
                }
            }
        )
        menuTrackingObservers.append(
            center.addObserver(
                forName: NSMenu.didEndTrackingNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.endMenuTracking()
                }
            }
        )
    }

    private func beginMenuTracking() {
        isMenuTracking = true
        leftExitGraceTask?.cancel()
        leftExitGraceTask = nil
        rightExitGraceTask?.cancel()
        rightExitGraceTask = nil
        cancelInitialDwell()
        cancelPortalHover()
        cancelFlingSettle()
        pushAccumulator.reset()
        bezelEdge = nil
        if let edge = store.activePod?.edge {
            coordinator?.setInteractive(true, for: edge)
        }
    }

    private func endMenuTracking() {
        isMenuTracking = false
        processMouse(point: NSEvent.mouseLocation, now: Date())
    }

    deinit {
        let teardown = EdgeMouseMonitorTeardown(
            tap: eventTap,
            source: runLoopSource,
            globalMonitor: globalMonitor,
            localMonitor: localMonitor,
            keyDownMonitor: keyDownMonitor,
            observers: menuTrackingObservers,
            tasks: [
                leftExitGraceTask,
                rightExitGraceTask,
                initialDwellTask,
                dwellTelemetryTask,
                portalHoverTask,
                flingSettleTask,
                drawerDragWatchTask,
                systemDragWatchTask
            ]
        )

        if Thread.isMainThread {
            MainActor.assumeIsolated {
                teardown.perform()
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    teardown.perform()
                }
            }
        }
    }

    private func setupEventTap() {
        guard !Self.isTestingEnvironment else { return }
        tearDownEventTap()
        Self.updateCachedScreenEdges()
        let eventMask = (1 << CGEventType.mouseMoved.rawValue) | (1 << CGEventType.leftMouseDragged.rawValue)
        let observer = Unmanaged.passUnretained(self).toOpaque()

        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                guard let refcon = refcon, let sharedMonitor = EdgeMouseMonitor.shared else {
                    return Unmanaged.passUnretained(event)
                }
                let monitor = Unmanaged<EdgeMouseMonitor>.fromOpaque(refcon).takeUnretainedValue()
                guard monitor === sharedMonitor else {
                    return Unmanaged.passUnretained(event)
                }
                // A listen-only tap is disabled by the system when its callback
                // is slow (`tapDisabledByTimeout`) or a grant is revoked
                // (`tapDisabledByUserInput`), and stays off until re-enabled —
                // push force would silently stop working for the session.
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if Thread.isMainThread {
                        MainActor.assumeIsolated {
                            if let tap = monitor.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                        }
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .mouseMoved || type == .leftMouseDragged else {
                    return Unmanaged.passUnretained(event)
                }
                let dx = event.getDoubleValueField(.mouseEventDeltaX)
                let dy = event.getDoubleValueField(.mouseEventDeltaY)
                guard abs(dx) > 0.05 || abs(dy) > 6.0 else { return Unmanaged.passUnretained(event) }
                let pt = event.location

                // Fast pre-filter: avoid hopping to MainActor for events in the middle of the screen
                let isNearBorder: Bool = {
                    let cached = EdgeMouseMonitor.cachedScreenHorizontalEdges
                    if !cached.isEmpty {
                        for border in cached {
                            if abs(pt.x - border.minX) <= 80.0 || abs(pt.x - border.maxX) <= 80.0 {
                                return true
                            }
                        }
                        return false
                    }
                    var displayCount: UInt32 = 0
                    if CGGetActiveDisplayList(0, nil, &displayCount) == .success && displayCount > 0 {
                        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
                        if CGGetActiveDisplayList(displayCount, &displays, &displayCount) == .success {
                            for i in 0..<Int(displayCount) {
                                let bounds = CGDisplayBounds(displays[i])
                                if abs(pt.x - bounds.minX) <= 80.0 || abs(pt.x - bounds.maxX) <= 80.0 {
                                    return true
                                }
                            }
                            return false
                        }
                    }
                    return true
                }()

                if !isNearBorder && monitor.pushAccumulator.currentForce <= 0 {
                    return Unmanaged.passUnretained(event)
                }

                // The tap's run-loop source is installed on the *main* run loop
                // (see below), so this callback always runs on the main thread;
                // the hop-off is a defensive net, not a live code path.
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        monitor.handleHardwareRawMotion(point: pt, rawDeltaX: dx, rawDeltaY: dy)
                    }
                } else {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            monitor.handleHardwareRawMotion(point: pt, rawDeltaX: dx, rawDeltaY: dy)
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: observer
        )

        if let tap = tap {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.eventTap = tap
            self.runLoopSource = source
        } else {
            eventTapRetryAfter = Date().addingTimeInterval(5.0)
        }
    }

    private func tearDownEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                self.runLoopSource = nil
            }
            CFMachPortInvalidate(tap)
            self.eventTap = nil
        }
    }

    public func handleHardwareRawMotion(
        point: CGPoint? = nil,
        rawDeltaX: Double,
        rawDeltaY: Double = 0.0,
        now: Date = Date()
    ) {
        guard !isFrozen, !store.isRailsFrozen, !isMenuTracking, !store.isDraggingFromDrawer,
              (!store.isLiveRailEditingMode || store.isRehearsingBreathingInSculptor || store.isOnboardingGuideShowingAmbientRail) else { return }
        guard store.edgeTriggerMode == .pushForce else { return }
        guard store.activeDrawerPodId == nil && store.activeDrawerItemId == nil else { return }

        // Use canonical AppKit coordinates where (0, 0) is at bottom-left, perfectly matching visibleRect!
        let mousePoint = customCurrentMouseLocation ?? NSEvent.mouseLocation
        let screen = coordinator?.targetScreen(for: mousePoint) ?? NSScreen.main ?? NSScreen.screens.first
        let visibleRect = customTargetVisibleRect ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let isInVerticalBounds = (mousePoint.y >= visibleRect.minY && mousePoint.y <= visibleRect.maxY)
        guard isInVerticalBounds else { return }

        let triggerW = effectiveEdgeTriggerWidth
        let isAtLeftEdge = RailSpatialEngine.isPointInEdgeTriggerStrip(
            mousePoint,
            visibleRect: visibleRect,
            edge: .left,
            triggerWidth: triggerW
        )
        let isAtRightEdge = RailSpatialEngine.isPointInEdgeTriggerStrip(
            mousePoint,
            visibleRect: visibleRect,
            edge: .right,
            triggerWidth: triggerW
        )
        guard isAtLeftEdge || isAtRightEdge else {
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            pushAccumulator.reset()
            return
        }

        let edge: MountEdge = isAtLeftEdge ? .left : .right

        // Multi-monitor inter-screen seam suppression: seams never accumulate bezel push force.
        if isPointOnSeam(edge: edge, screen: screen, point: mousePoint) {
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            pushAccumulator.reset()
            return
        }

        // Exclude multi-page top/bottom Page Portal zones so hovering a portal never triggers a pod push.
        let currentWindowY = visibleRect.maxY - mousePoint.y
        let pages = store.paginatedPods(for: edge, totalHeight: Double(visibleRect.height))
        if pages.count > 1 {
            let isTopPortal = (currentWindowY >= 20.0 && currentWindowY <= 44.0)
            let isBottomPortal = (currentWindowY >= (visibleRect.height - 44.0) && currentWindowY <= (visibleRect.height - 20.0))
            if isTopPortal || isBottomPortal {
                pushAccumulator.reset()
                return
            }
        }

        // Steep vertical bezel scrape suppression: racing up/down along the screen bezel
        // toward window buttons or scrollbars must not accumulate push-force breakthrough.
        if abs(rawDeltaY) > (abs(rawDeltaX) * flingDetector.verticalFlingRatio) && abs(rawDeltaY) > 6.0 {
            pushAccumulator.reset()
            return
        }

        let outwardDelta = (edge == .left) ? -rawDeltaX : rawDeltaX

        // Accumulate raw motion deltas only when cursor rests against physical visible bezel (<= 1.5pt) and pushes outward
        let isAtAbsoluteBezel = RailSpatialEngine.isPointInEdgeTriggerStrip(
            mousePoint,
            visibleRect: visibleRect,
            edge: edge,
            triggerWidth: 1.5
        )
        guard isAtAbsoluteBezel else {
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            pushAccumulator.reset()
            return
        }

        if bezelEdge != edge {
            bezelArrivalTime = now
            bezelEdge = edge
            wasAtAbsoluteBezel = true
            pushAccumulator.reset()
            return
        }

        guard let arrivalTime = bezelArrivalTime else {
            bezelArrivalTime = now
            bezelEdge = edge
            wasAtAbsoluteBezel = true
            pushAccumulator.reset()
            return
        }

        // Settle gate (50ms):
        // Inflight approach motion during the first 50ms upon arriving at bezel is inertia, not deliberate push force
        guard now.timeIntervalSince(arrivalTime) >= 0.05 else {
            pushAccumulator.reset()
            return
        }

        let breakthrough = pushAccumulator.push(
            outwardDelta: outwardDelta,
            timestamp: now,
            threshold: store.activePushResistanceBarrier
        )

        if store.isGateTelemetryTrackingEnabled {
            if !breakthrough && pushAccumulator.currentForce > 0 && store.activeDrawerPodId == nil {
                store.onboardingGateState = .pushing
                store.onboardingGateTargetValue = Int(store.activePushResistanceBarrier)
                store.onboardingGateCurrentValue = Int(pushAccumulator.currentForce)
                store.onboardingGateProgress = min(pushAccumulator.currentForce / max(store.activePushResistanceBarrier, 1.0), 1.0)
            }
        }

        if breakthrough {
            let layoutItems = store.resolvedPhysicalLayout(for: edge, totalHeight: Double(visibleRect.height))
            let isBreathing = store.isBreathingActive(for: edge)
            let matchedItem = layoutItems.first { item in
                let topY = CGFloat(item.startY)
                let bottomY = topY + actualOccupiedHeight(for: item, isBreathing: isBreathing)
                return currentWindowY >= topY && currentWindowY <= bottomY
            } ?? ((store.isOnboardingGuideActive && store.onboardingStep == .feelTheEdge) ? layoutItems.min(by: {
                abs(CGFloat($0.startY + $0.spanH * 0.5) - currentWindowY) < abs(CGFloat($1.startY + $1.spanH * 0.5) - currentWindowY)
            }) : nil)
            if let matched = matchedItem {
                cancelInitialDwell()
                activatePodDrawer(candidate: matched.pod, matched: matched, currentWindowY: currentWindowY, edge: edge)
            }
        }
    }

    /// `isBreathing` is passed in by the per-item loops: the answer is the same
    /// for every pod on the rail, and solving it is not cheap.
    public func actualOccupiedHeight(for item: ResolvedPodLayoutItem, isBreathing: Bool? = nil) -> CGFloat {
        let isDynamicAccordion = isBreathing ?? store.isBreathingActive(for: item.pod.edge)
        return CGFloat(RailSpatialEngine.occupiedSpan(for: item, store: store, isBreathing: isDynamicAccordion))
    }

    private func handleMouse(event: NSEvent) {
        autoreleasepool {
            processMouse(point: NSEvent.mouseLocation, event: event, now: Date())
        }
    }

    public func processMouse(
        point: NSPoint,
        event: NSEvent? = nil,
        now: Date = Date(),
        customVelocity: CGPoint? = nil
    ) {
        guard !isFrozen, !store.isRailsFrozen else { return }
        guard !isMenuTracking else { return }

        let isSculptingRails = store.isLiveRailEditingMode
            && !store.isRehearsingBreathingInSculptor
            && !store.isOnboardingGuideShowingAmbientRail
        if isSculptingRails {
            // Keep the 210..580pt transparent area click-through while guaranteeing
            // re-entering either 210pt sculptor strip (or an open dropdown/context menu)
            // immediately restores interactivity, without triggering hover drawers.
            coordinator?.updateActiveScreenIfNeeded(for: point)
            let screen = coordinator?.targetScreen(for: point) ?? NSScreen.main ?? NSScreen.screens.first
            let visibleRect = customTargetVisibleRect ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let isInVerticalBounds = point.y >= visibleRect.minY && point.y <= visibleRect.maxY
            let maxCanvasW = AmbientRailWindow.maxCanvasWidth
            let inDropdown = store.activeDropdownScreenFrame?.contains(point) == true
            let inContextMenu = store.activeContextMenuScreenFrame?.contains(point) == true
            for edge in [MountEdge.left, .right] {
                let windowMinX = (edge == .right) ? (visibleRect.maxX - maxCanvasW) : visibleRect.minX
                let windowBounds = CGRect(x: 0, y: 0, width: maxCanvasW, height: visibleRect.height)
                let winPoint = CGPoint(x: point.x - windowMinX, y: point.y - visibleRect.minY)
                let inStrip = isInVerticalBounds
                    && winPoint.x >= 0 && winPoint.x <= maxCanvasW
                    && RailSpatialEngine.isPointInsideSculptorStrip(winPoint, bounds: windowBounds, edge: edge)
                coordinator?.setInteractive(inStrip || inDropdown || inContextMenu, for: edge)
            }
            return
        }

        // A drag that ends outside this app's sight leaves `isDraggingFromDrawer` set, and the
        // guard below then refuses to open a drawer for the rest of the session — both rails
        // look dead. The mouse button being up is proof the drag is over, whatever the source
        // reported, so the flag is healed here rather than trusted.
        if store.isDraggingFromDrawer, NSEvent.pressedMouseButtons & 0x1 == 0 {
            store.isDraggingFromDrawer = false
        }

        if isRunning {
            if store.edgeTriggerMode == .pushForce {
                if eventTap == nil {
                    updateEventTapState()
                }
            } else if eventTap != nil {
                tearDownEventTap()
            }
        }

        if customVelocity == nil {
            velocityTracker.add(point: point, timestamp: now)
        }
        let vel = customVelocity ?? velocityTracker.currentVelocity()
        let speed = sqrt(vel.x * vel.x + vel.y * vel.y)

        coordinator?.updateActiveScreenIfNeeded(for: point)
        let screen = coordinator?.targetScreen(for: point) ?? NSScreen.main ?? NSScreen.screens.first
        let visibleRect = customTargetVisibleRect ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let nearEdge: MountEdge? = RailSpatialEngine.isPointInEdgeTriggerStrip(
            point,
            visibleRect: visibleRect,
            edge: .left,
            triggerWidth: 70.0
        ) ? .left : (
            RailSpatialEngine.isPointInEdgeTriggerStrip(
                point,
                visibleRect: visibleRect,
                edge: .right,
                triggerWidth: 70.0
            ) ? .right : nil
        )
        var portalEdge: MountEdge?
        var isNearTop = false
        var isNearBottom = false
        if let nearEdge {
            let winY = visibleRect.maxY - point.y
            isNearTop = (winY >= 0 && winY <= 110.0)
            isNearBottom = (winY >= (visibleRect.height - 110.0) && winY <= visibleRect.height)
            if (isNearTop || isNearBottom)
                && store.paginatedPods(for: nearEdge, totalHeight: Double(visibleRect.height)).count > 1 {
                portalEdge = nearEdge
            }
        }

        let currentPortalState = (
            store.isLeftTopPortalRevealed,
            store.isLeftBottomPortalRevealed,
            store.isRightTopPortalRevealed,
            store.isRightBottomPortalRevealed
        )
        let targetPortalState = (
            portalEdge == .left && isNearTop,
            portalEdge == .left && isNearBottom,
            portalEdge == .right && isNearTop,
            portalEdge == .right && isNearBottom
        )
        if currentPortalState != targetPortalState {
            withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.microLight)) {
                store.updatePagePortalProximity(
                    edge: portalEdge,
                    isNearTop: isNearTop,
                    isNearBottom: isNearBottom
                )
            }
        }

        // Any fresh mouse movement supersedes an earlier vertical-fling settle probe.
        cancelFlingSettle()

        let triggerW = effectiveEdgeTriggerWidth
        let isAtLeftEdge = RailSpatialEngine.isPointInEdgeTriggerStrip(
            point,
            visibleRect: visibleRect,
            edge: .left,
            triggerWidth: triggerW
        )
        let isAtRightEdge = RailSpatialEngine.isPointInEdgeTriggerStrip(
            point,
            visibleRect: visibleRect,
            edge: .right,
            triggerWidth: triggerW
        )

        let inVisibleBounds = point.x >= visibleRect.minX && point.x <= visibleRect.maxX
            && point.y >= visibleRect.minY && point.y <= visibleRect.maxY
        let localVisiblePoint = CGPoint(x: point.x - visibleRect.minX, y: point.y - visibleRect.minY)
        let localVisibleBounds = CGRect(origin: .zero, size: visibleRect.size)
        let isOverLeftPortal = inVisibleBounds && RailSpatialEngine.isPointOverPagePortal(
            localVisiblePoint,
            bounds: localVisibleBounds,
            edge: .left,
            railBarWidth: triggerW,
            pageCount: store.paginatedPods(for: .left, totalHeight: Double(visibleRect.height)).count
        )
        let isOverRightPortal = inVisibleBounds && RailSpatialEngine.isPointOverPagePortal(
            localVisiblePoint,
            bounds: localVisibleBounds,
            edge: .right,
            railBarWidth: triggerW,
            pageCount: store.paginatedPods(for: .right, totalHeight: Double(visibleRect.height)).count
        )

        // Check unified 2D interactive regions (cards, pending activation, dropdown, preview, context menu)
        let isInsideLeftInteractive = isPointInsideInteractiveRegion(point: point, visibleRect: visibleRect, edge: .left)
        let isInsideRightInteractive = isPointInsideInteractiveRegion(point: point, visibleRect: visibleRect, edge: .right)

        let isPendingLeft = store.isPendingDrawerActivation(on: .left)
        let isPendingRight = store.isPendingDrawerActivation(on: .right)

        // Once the cursor physically enters a freshly delivered handoff target drawer,
        // clear the transient hold so normal card hover / exit-grace tracking resumes.
        if store.isHoldingHandoffDrawer(on: .left, now: now), isInsideLeftInteractive {
            store.clearHandoffActivationHold()
        } else if store.isHoldingHandoffDrawer(on: .right, now: now), isInsideRightInteractive {
            store.clearHandoffActivationHold()
        }
        let isHoldingHandoffLeft = store.isHoldingHandoffDrawer(on: .left, now: now)
        let isHoldingHandoffRight = store.isHoldingHandoffDrawer(on: .right, now: now)

        let isDraggingFromDrawer = store.isDraggingFromDrawer
        let activeEdge = store.activePod?.edge

        let isDraggingActiveLeft = isDraggingFromDrawer && (activeEdge == .left || (activeEdge == nil && store.hasPinnedItem(on: .left)) || activeEdge == nil)
        let isDraggingActiveRight = isDraggingFromDrawer && (activeEdge == .right || (activeEdge == nil && store.hasPinnedItem(on: .right)) || activeEdge == nil)

        let shouldBeInteractiveLeft = isAtLeftEdge || isOverLeftPortal || isInsideLeftInteractive || isDraggingActiveLeft
        let shouldBeInteractiveRight = isAtRightEdge || isOverRightPortal || isInsideRightInteractive || isDraggingActiveRight

        let activeIdLeft = store.activeDrawerItemId ?? store.activeDrawerPodId
        let isLeftActiveUnpinned = ((store.activePod?.edge == .left) && (activeIdLeft != nil && !store.isItemPinned(id: activeIdLeft!))) || isPendingLeft

        let activeIdRight = store.activeDrawerItemId ?? store.activeDrawerPodId
        let isRightActiveUnpinned = ((store.activePod?.edge == .right) && (activeIdRight != nil && !store.isItemPinned(id: activeIdRight!))) || isPendingRight

        // 1. Manage Left Rail independence
        if shouldBeInteractiveLeft {
            leftExitGraceTask?.cancel()
            leftExitGraceTask = nil
            coordinator?.setInteractive(true, for: .left)
        } else if isHoldingHandoffLeft {
            leftExitGraceTask?.cancel()
            leftExitGraceTask = nil
            if coordinator?.isCanvasExpanded(for: .left) == false {
                coordinator?.expandCanvas(for: .left)
            }
            coordinator?.setInteractive(false, for: .left)
        } else if isLeftActiveUnpinned {
            // Immediately restore click-through outside the drawer card even during the exit-grace window
            coordinator?.setInteractive(false, for: .left)
            if leftExitGraceTask == nil {
                leftExitGraceTask = Task { @MainActor [weak self] in
                    defer {
                        if !Task.isCancelled { self?.leftExitGraceTask = nil }
                    }
                    let graceSec = self?.store.activeExitGraceSeconds ?? 0.28
                    try? await Task.sleep(for: .seconds(graceSec))
                    guard !Task.isCancelled, let self = self else { return }
                    self.coordinator?.dismissDrawer(for: .left)
                }
            }
        } else {
            leftExitGraceTask?.cancel()
            leftExitGraceTask = nil
            coordinator?.setInteractive(false, for: .left)
            if !isLeftActiveUnpinned && !store.hasPinnedItem(on: .left) {
                coordinator?.collapseCanvas(for: .left)
            }
        }

        // 2. Manage Right Rail independence
        if shouldBeInteractiveRight {
            rightExitGraceTask?.cancel()
            rightExitGraceTask = nil
            coordinator?.setInteractive(true, for: .right)
        } else if isHoldingHandoffRight {
            rightExitGraceTask?.cancel()
            rightExitGraceTask = nil
            if coordinator?.isCanvasExpanded(for: .right) == false {
                coordinator?.expandCanvas(for: .right)
            }
            coordinator?.setInteractive(false, for: .right)
        } else if isRightActiveUnpinned {
            // Immediately restore click-through outside the drawer card even during the exit-grace window
            coordinator?.setInteractive(false, for: .right)
            if rightExitGraceTask == nil {
                rightExitGraceTask = Task { @MainActor [weak self] in
                    defer {
                        if !Task.isCancelled { self?.rightExitGraceTask = nil }
                    }
                    let graceSec = self?.store.activeExitGraceSeconds ?? 0.28
                    try? await Task.sleep(for: .seconds(graceSec))
                    guard !Task.isCancelled, let self = self else { return }
                    self.coordinator?.dismissDrawer(for: .right)
                }
            }
        } else {
            rightExitGraceTask?.cancel()
            rightExitGraceTask = nil
            coordinator?.setInteractive(false, for: .right)
            if !isRightActiveUnpinned && !store.hasPinnedItem(on: .right) {
                coordinator?.collapseCanvas(for: .right)
            }
        }

        // If mouse is neither on a rail nor inside an active/pinned drawer card on either side
        if !shouldBeInteractiveLeft && !shouldBeInteractiveRight {
            pushAccumulator.reset()
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            cancelInitialDwell()
            cancelPortalHover()
            if !isHoldingHandoffLeft && !isHoldingHandoffRight, store.hoveredPodId != nil {
                withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.railReflow)) {
                    store.hoveredPodId = nil
                    store.invalidateLayoutCache()
                }
            }
            if store.isGateTelemetryTrackingEnabled && store.activeDrawerPodId == nil {
                if store.onboardingGateState != .opened && store.onboardingGateState != .idle {
                    store.onboardingGateState = .idle
                    store.onboardingGateProgress = 0.0
                    store.onboardingGateCurrentValue = 0
                }
            }
            lastCandidatePodId = nil
            lastCandidateEdge = nil
            candidateHoverStartTime = nil
            return
        }

        // Suppress triggering new drawer expansions while dragging items from drawer
        guard !store.isDraggingFromDrawer else { return }

        // While holding a freshly delivered handoff target drawer, do not let
        // stationary source-rail hover overwrite the target drawer.
        guard !isHoldingHandoffLeft && !isHoldingHandoffRight else { return }

        // Only trigger drawer expansion or page portals when physically on the trigger edge or visible page portal pill
        guard isAtLeftEdge || isAtRightEdge || isOverLeftPortal || isOverRightPortal else {
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            pushAccumulator.reset()
            cancelInitialDwell()
            cancelPortalHover()
            if store.isGateTelemetryTrackingEnabled && store.activeDrawerPodId == nil {
                if store.onboardingGateState != .opened && store.onboardingGateState != .idle {
                    store.onboardingGateState = .idle
                    store.onboardingGateProgress = 0.0
                    store.onboardingGateCurrentValue = 0
                }
            }
            return
        }

        let edge: MountEdge = (isAtLeftEdge || isOverLeftPortal) ? .left : .right
        let currentWindowY = visibleRect.maxY - point.y

        // Top & Bottom Page Portals when multiple pages exist (avoiding 20pt macOS Hot Corners)
        let pages = store.paginatedPods(for: edge, totalHeight: Double(visibleRect.height))
        if pages.count > 1 {
            let isTopPortal = (currentWindowY >= 20.0 && currentWindowY <= 44.0)
            let isBottomPortal = (currentWindowY >= (visibleRect.height - 44.0) && currentWindowY <= (visibleRect.height - 20.0))
            if isTopPortal || isBottomPortal {
                let delta = isTopPortal ? -1 : 1
                cancelInitialDwell()
                lastCandidatePodId = nil
                lastCandidateEdge = nil
                candidateHoverStartTime = nil
                if store.activeDrawerPodId != nil || store.activeDrawerItemId != nil || store.hoveredPodId != nil {
                    if let activeEdge = store.activePod?.edge, let coordinator {
                        coordinator.dismissDrawer(for: activeEdge)
                    } else {
                        withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.drawerExit)) {
                            store.dismissActiveDrawer()
                        }
                    }
                }
                coordinator?.setInteractive(true, for: edge)
                startPortalHoverIfNeeded(edge: edge, delta: delta)
                return
            } else {
                cancelPortalHover()
            }
        } else {
            cancelPortalHover()
        }

        // Only expand pod drawers from the actual trigger strip, not the wider portal overhang.
        guard isAtLeftEdge || isAtRightEdge else {
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            pushAccumulator.reset()
            cancelInitialDwell()
            return
        }

        let isSeam = isPointOnSeam(edge: edge, screen: screen, point: point)
        // Multi-monitor inter-screen seam suppression: pass-through swipes across monitors (>220 px/s) are ignored
        if isSeam && speed >= 220.0 {
            cancelInitialDwell()
            return
        }

        let isFromDockedState = (store.activeDrawerPodId == nil && store.activeDrawerItemId == nil)

        // Rapid vertical movement suppression strictly applies when waking from docked state (prevents accidental popups when reaching for window controls or menus)
        if isFromDockedState {
            let isVerticalFling = flingDetector.evaluate(
                point: CGPoint(x: (edge == .left) ? point.x - visibleRect.minX : visibleRect.maxX - point.x, y: point.y),
                velocity: CGPoint(x: vel.x, y: vel.y),
                edge: edge,
                edgeMargin: Double(triggerW)
            ) == .verticalFlingSuppressed

            if isVerticalFling || abs(vel.y) > 250.0 {
                cancelInitialDwell()
                if store.isGateTelemetryTrackingEnabled {
                    store.onboardingGateState = .suppressedFling
                    store.onboardingGateProgress = 0.0
                    store.onboardingGateCurrentValue = Int(abs(vel.y))
                }
                if store.edgeTriggerMode == .hoverDwell && !isSeam {
                    scheduleFlingSettleProbe(for: edge, suppressedAt: point)
                }
                return
            }
        }

        let layoutItems = store.resolvedPhysicalLayout(for: edge, totalHeight: Double(visibleRect.height))
        let isBreathing = store.isBreathingActive(for: edge)
        let matchedItem = layoutItems.first { item in
            let topY = CGFloat(item.startY)
            let bottomY = topY + actualOccupiedHeight(for: item, isBreathing: isBreathing)
            return currentWindowY >= topY && currentWindowY <= bottomY
        } ?? ((store.isOnboardingGuideActive && store.onboardingStep == .feelTheEdge) ? layoutItems.min(by: {
            abs(CGFloat($0.startY + $0.spanH * 0.5) - currentWindowY) < abs(CGFloat($1.startY + $1.spanH * 0.5) - currentWindowY)
        }) : nil)

        guard let matched = matchedItem else {
            cancelInitialDwell()
            if isFromDockedState && store.hoveredPodId != nil {
                withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.railReflow)) {
                    store.hoveredPodId = nil
                    store.invalidateLayoutCache()
                }
            }
            if store.isGateTelemetryTrackingEnabled && store.activeDrawerPodId == nil {
                if store.onboardingGateState != .opened && store.onboardingGateState != .idle {
                    store.onboardingGateState = .idle
                    store.onboardingGateProgress = 0.0
                    store.onboardingGateCurrentValue = 0
                }
            }
            return
        }
        let candidate = matched.pod
        if !isFromDockedState && store.hoveredPodId != candidate.id {
            withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.railReflow)) {
                store.hoveredPodId = candidate.id
                store.invalidateLayoutCache()
            }
        }

        // Hover dwell hysteresis: when moving between pods, require deliberate intent
        if candidate.id != lastCandidatePodId || lastCandidateEdge != edge {
            cancelInitialDwell(collapsePreExpandedCanvas: dwellPreExpandedEdge != edge)
            lastCandidatePodId = candidate.id
            lastCandidateEdge = edge
            candidateHoverStartTime = now
        }

        let hoverDuration = now.timeIntervalSince(candidateHoverStartTime ?? now)
        let isAtAbsoluteBezel = RailSpatialEngine.isPointInEdgeTriggerStrip(
            point,
            visibleRect: visibleRect,
            edge: edge,
            triggerWidth: 1.5
        )

        // 1. Calculate Edge Push Force (Barrier / Input Leap model)
        // Core rules:
        // 1. Before cursor reaches physical border (<= 1.5pt), accumulator stays reset
        // 2. Post-arrival settle gate (50ms): inflight approach inertia is discarded
        // 3. Only sustained pushing after settling accumulates force
        // 4. When the live HID CGEventTap is active, handleHardwareRawMotion already owns
        //    pushAccumulator updates for real events — avoid double-counting the same delta here.
        let isHardwareTapOwningPush = (eventTap != nil || isEventTapActiveForTesting) && customVelocity == nil
        let isPushForceBreakthrough: Bool
        if isAtAbsoluteBezel {
            if isHardwareTapOwningPush {
                isPushForceBreakthrough = false
            } else if bezelEdge == edge, let arrivalTime = bezelArrivalTime {
                if now.timeIntervalSince(arrivalTime) >= 0.05 {
                    let outwardDelta: Double
                    if let ev = event {
                        let rawDeltaX = Double(ev.deltaX)
                        outwardDelta = (edge == .left) ? -rawDeltaX : rawDeltaX
                    } else if let customVel = customVelocity {
                        let simDeltaX = Double(customVel.x) * 0.016
                        outwardDelta = (edge == .left) ? -simDeltaX : simDeltaX
                    } else {
                        let velX = Double(vel.x) * 0.016
                        outwardDelta = (edge == .left) ? -velX : velX
                    }

                    let isAccumulatorBreakthrough = pushAccumulator.push(
                        outwardDelta: outwardDelta,
                        timestamp: now,
                        threshold: store.activePushResistanceBarrier
                    )
                    isPushForceBreakthrough = !isSeam && isAccumulatorBreakthrough
                    if store.isGateTelemetryTrackingEnabled {
                        if !isPushForceBreakthrough && pushAccumulator.currentForce > 0 && store.activeDrawerPodId == nil {
                            store.onboardingGateState = .pushing
                            store.onboardingGateTargetValue = Int(store.activePushResistanceBarrier)
                            store.onboardingGateCurrentValue = Int(pushAccumulator.currentForce)
                            store.onboardingGateProgress = min(pushAccumulator.currentForce / max(store.activePushResistanceBarrier, 1.0), 1.0)
                        }
                    }
                } else {
                    pushAccumulator.reset()
                    isPushForceBreakthrough = false
                }
            } else {
                bezelArrivalTime = now
                bezelEdge = edge
                wasAtAbsoluteBezel = true
                pushAccumulator.reset()
                isPushForceBreakthrough = false
            }
        } else {
            wasAtAbsoluteBezel = false
            bezelArrivalTime = nil
            bezelEdge = nil
            pushAccumulator.reset()
            isPushForceBreakthrough = false
        }

        // Apply Mutual-Exclusion between Push Force and Hover Dwell
        if isFromDockedState {
            switch store.edgeTriggerMode {
            case .pushForce:
                // Mode 1: Push force breakthrough trigger (0ms instant trigger upon overcoming barrier)
                if isPushForceBreakthrough {
                    cancelInitialDwell(collapsePreExpandedCanvas: false)
                    activatePodDrawer(candidate: candidate, matched: matched, currentWindowY: currentWindowY, edge: edge)
                }
                return

            case .hoverDwell:
                // Agile mode: 0ms instant trigger on hover
                if store.edgeTriggerSensitivity == .agile {
                    cancelInitialDwell(collapsePreExpandedCanvas: false)
                    activatePodDrawer(candidate: candidate, matched: matched, currentWindowY: currentWindowY, edge: edge)
                    return
                }

                // Mode 2: Hover dwell gate trigger (strictly adheres to configured dwell duration)
                let requiredDwell: Double = {
                    if store.isGateTelemetryTrackingEnabled && store.edgeTriggerSensitivity == .cautious {
                        return 0.28
                    }
                    return store.activeInitialDwellSeconds
                }()

                // If hover duration already satisfies dwell requirement, trigger immediately
                if hoverDuration >= requiredDwell {
                    cancelInitialDwell(collapsePreExpandedCanvas: false)
                    activatePodDrawer(candidate: candidate, matched: matched, currentWindowY: currentWindowY, edge: edge)
                    return
                }

                // Launch asynchronous dwell timer to capture stationary hover
                if initialDwellTask == nil || currentDwellCandidatePodId != candidate.id {
                    cancelInitialDwell(collapsePreExpandedCanvas: dwellPreExpandedEdge != edge)
                    currentDwellCandidatePodId = candidate.id
                    currentDwellEdge = edge

                    // Pre-expand canvas silently on arrival so window frame is already 580pt before drawer spring
                    coordinator?.expandCanvas(for: edge)
                    dwellPreExpandedEdge = edge

                    let remainingDwell = max(requiredDwell - hoverDuration, 0.02)
                    let candidateId = candidate.id

                    if store.isGateTelemetryTrackingEnabled {
                        let targetMs = max(Int(requiredDwell * 1000), 1)
                        store.onboardingGateState = .dwelling
                        store.onboardingGateTargetValue = targetMs
                        dwellTelemetryTask?.cancel()
                        let startTime = Date()
                        dwellTelemetryTask = Task { @MainActor [weak self] in
                            while !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 16_000_000)
                                guard !Task.isCancelled, let self = self else { break }
                                guard self.store.isGateTelemetryTrackingEnabled else { break }
                                guard self.store.onboardingGateState == .dwelling else { break }
                                let elapsed = Date().timeIntervalSince(startTime) + hoverDuration
                                let elapsedMs = Int(elapsed * 1000)
                                self.store.onboardingGateCurrentValue = min(elapsedMs, targetMs)
                                self.store.onboardingGateProgress = min(elapsed / requiredDwell, 1.0)
                            }
                        }
                    }

                    initialDwellTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(remainingDwell))
                        guard !Task.isCancelled, let self = self else { return }
                        guard !self.isFrozen, !self.store.isRailsFrozen,
                              self.store.activeDrawerPodId == nil && self.store.activeDrawerItemId == nil,
                              self.store.edgeTriggerMode == .hoverDwell else {
                            self.cancelInitialDwell()
                            return
                        }

                        // Re-verify that cursor still resides on edge and target pod
                        let currentPoint = self.customCurrentMouseLocation ?? NSEvent.mouseLocation
                        let curScreen = self.coordinator?.targetScreen(for: currentPoint) ?? NSScreen.main ?? NSScreen.screens.first
                        let curVisibleRect = self.customTargetVisibleRect ?? curScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

                        let triggerW = self.effectiveEdgeTriggerWidth
                        let atTargetEdge = RailSpatialEngine.isPointInEdgeTriggerStrip(
                            currentPoint,
                            visibleRect: curVisibleRect,
                            edge: edge,
                            triggerWidth: triggerW
                        )
                        guard atTargetEdge else {
                            self.cancelInitialDwell()
                            return
                        }

                        let curWinY = curVisibleRect.maxY - currentPoint.y
                        let curLayout = self.store.resolvedPhysicalLayout(for: edge, totalHeight: Double(curVisibleRect.height))
                        let curIsBreathing = self.store.isBreathingActive(for: edge)
                        let curMatched = curLayout.first(where: { item in
                            let topY = CGFloat(item.startY)
                            let bottomY = topY + self.actualOccupiedHeight(for: item, isBreathing: curIsBreathing)
                            return curWinY >= topY && curWinY <= bottomY
                        })

                        guard let targetMatched = curMatched, targetMatched.pod.id == candidateId else {
                            self.cancelInitialDwell()
                            return
                        }

                        // Hover dwell requirement satisfied: trigger initial drawer expansion
                        self.activatePodDrawer(candidate: targetMatched.pod, matched: targetMatched, currentWindowY: curWinY, edge: edge)
                        self.initialDwellTask = nil
                        self.currentDwellCandidatePodId = nil
                        self.currentDwellEdge = nil
                    }
                }
            }
        } else {
            // Drawer already expanded: instant slide transition across pods along rail (0ms latency)
            activatePodDrawer(candidate: candidate, matched: matched, currentWindowY: currentWindowY, edge: edge)
        }
    }

    /// Re-probes after a vertical-fling suppression if the user actually braked to a dead
    /// stop on top of a pod, preventing a motionless cursor from stalling on a "dead" rail
    /// simply because macOS stops emitting `mouseMoved` once movement ceases.
    private func scheduleFlingSettleProbe(for edge: MountEdge, suppressedAt point: NSPoint) {
        cancelFlingSettle()
        flingSettleEdge = edge
        flingSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.flingSettleDelay))
            guard !Task.isCancelled, let self else { return }
            self.flingSettleTask = nil
            self.flingSettleEdge = nil
            guard !self.isFrozen, !self.store.isRailsFrozen, !self.isMenuTracking,
                  !self.store.isDraggingFromDrawer,
                  self.store.edgeTriggerMode == .hoverDwell,
                  self.store.activeDrawerPodId == nil && self.store.activeDrawerItemId == nil else {
                return
            }

            let currentPoint = self.customCurrentMouseLocation ?? NSEvent.mouseLocation
            guard hypot(currentPoint.x - point.x, currentPoint.y - point.y) <= 4.0 else {
                return
            }

            let screen = self.coordinator?.targetScreen(for: currentPoint) ?? NSScreen.main ?? NSScreen.screens.first
            let visibleRect = self.customTargetVisibleRect ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            guard RailSpatialEngine.isPointInEdgeTriggerStrip(
                currentPoint,
                visibleRect: visibleRect,
                edge: edge,
                triggerWidth: self.effectiveEdgeTriggerWidth
            ), !self.isPointOnSeam(edge: edge, screen: screen, point: currentPoint) else {
                return
            }

            self.velocityTracker.reset()
            self.processMouse(point: currentPoint, now: Date(), customVelocity: .zero)
        }
    }

    private func startPortalHoverIfNeeded(edge: MountEdge, delta: Int) {
        if portalHoverTask != nil && activePortalEdge == edge && activePortalDirection == delta {
            return
        }
        cancelPortalHover()
        activePortalEdge = edge
        activePortalDirection = delta
        portalHoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self = self else { return }
            guard !self.isFrozen, !self.store.isRailsFrozen else { return }
            withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.pageFlip)) {
                self.store.cycleRailPage(for: edge, delta: delta)
            }
            self.store.triggerControlHaptic(.alignment)

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }
                guard !self.isFrozen, !self.store.isRailsFrozen else { return }
                withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.pageFlip)) {
                    self.store.cycleRailPage(for: edge, delta: delta)
                }
                self.store.triggerControlHaptic(.alignment)
            }
        }
    }

    public func activatePodDrawer(candidate: SlotPod, matched: ResolvedPodLayoutItem, currentWindowY: CGFloat, edge: MountEdge) {
        if dwellPreExpandedEdge == edge {
            dwellPreExpandedEdge = nil
        }
        if store.isGateTelemetryTrackingEnabled {
            let targetVal = (store.edgeTriggerMode == .hoverDwell)
                ? max(Int(store.activeInitialDwellSeconds * 1000), 1)
                : max(Int(store.activePushResistanceBarrier), 1)
            store.onboardingGateTargetValue = targetVal
            store.onboardingGateCurrentValue = targetVal
            store.onboardingGateState = .opened
            store.onboardingGateProgress = 1.0
        }

        // Ensure window canvas is ready and interactive BEFORE triggering drawer spring animation
        coordinator?.expandCanvas(for: edge)
        coordinator?.setInteractive(true, for: edge)

        let wasDocked = (store.activeDrawerPodId == nil && store.activeDrawerItemId == nil)
        let isDynamicAccordion = store.isBreathingActive(for: edge)

        switch RailSpatialEngine.resolveSteppedSlotHit(
            for: matched,
            windowY: currentWindowY,
            store: store,
            isBreathing: isDynamicAccordion
        ) {
        case .subItem(let subItemId):
            if store.activeDrawerItemId != subItemId || store.activeDrawerPodId != candidate.id {
                store.activateDrawer(podId: candidate.id, itemId: subItemId, openedByEdge: true)
                store.triggerEdgePopHaptic(isInitialOpen: wasDocked)
            }
        case .emptySpaceBelowChips:
            if store.activeDrawerPodId == candidate.id && !store.isItemPinned(id: store.activeDrawerItemId ?? "") {
                if let coordinator {
                    coordinator.dismissDrawer(for: edge)
                } else {
                    withAnimation(PurahMotionPolicy.resolved(PurahMotionPolicy.drawerExit)) {
                        store.dismissActiveDrawer()
                    }
                }
            }
        case .composite:
            if store.activeDrawerPodId != candidate.id {
                store.activateDrawer(podId: candidate.id, openedByEdge: true)
                store.triggerEdgePopHaptic(isInitialOpen: wasDocked)
            }
        }
    }

    private func isPointInsideInteractiveRegion(point: NSPoint, visibleRect: CGRect, edge: MountEdge) -> Bool {
        guard !store.isRailsFrozen else { return false }
        // Fast-path 1: If no drawer is active, pinned, or pending on this edge, return false instantly without computing frames.
        let hasActive = (store.activePod?.edge == edge) && (store.activeDrawerPodId != nil || store.activeDrawerItemId != nil)
        let hasPinned = store.hasPinnedItem(on: edge)
        let hasPending = store.isPendingDrawerActivation(on: edge)
        guard hasActive || hasPinned || hasPending else { return false }

        // This path is only reached after a drawer is active, pinned, or pending above.
        // Either state expands the canvas to maxCanvasWidth before interaction;
        // the docked alert canvas is wider than compact but still entirely
        // click-through, so it never participates in drawer hit testing.
        let windowW = Double(AmbientRailWindow.maxCanvasWidth)
        let windowMinX = (edge == .right) ? (visibleRect.maxX - CGFloat(windowW)) : visibleRect.minX
        let winPoint = CGPoint(x: point.x - windowMinX, y: point.y - visibleRect.minY)

        let withinCanvasFastPath: Bool = {
            if edge == .left && point.x > (visibleRect.minX + CGFloat(windowW)) { return false }
            if edge == .right && point.x < (visibleRect.maxX - CGFloat(windowW)) { return false }
            if point.y < (visibleRect.minY - 20.0) || point.y > (visibleRect.maxY + 20.0) { return false }
            return true
        }()

        let totalH = Double(visibleRect.height)
        let cardFrames: [CGRect] = (withinCanvasFastPath && (hasActive || hasPinned))
            ? store.activeDrawerCardFrames(for: edge, totalHeight: totalH, windowWidth: windowW)
            : []
        let pendingCardFrame: CGRect? = (withinCanvasFastPath && hasPending && point.y >= visibleRect.minY && point.y <= visibleRect.maxY)
            ? store.pendingActivationCardFrame(for: edge, totalHeight: totalH, windowWidth: windowW)
            : nil

        return RailSpatialEngine.containsInteractivePoint(
            winPoint,
            cardFrames: cardFrames,
            pendingCardFrame: pendingCardFrame,
            dropdownFrame: store.activeDropdownScreenFrame?.offsetBy(dx: -windowMinX, dy: -visibleRect.minY),
            previewFrame: store.activePreviewScreenFrame?.offsetBy(dx: -windowMinX, dy: -visibleRect.minY),
            contextMenuFrame: store.activeContextMenuScreenFrame?.offsetBy(dx: -windowMinX, dy: -visibleRect.minY)
        )
    }

    private func isPointOnSeam(edge: MountEdge, screen: NSScreen?, point: NSPoint) -> Bool {
        if let customDisplays {
            guard let current = DisplaySelector.selectDisplay(
                from: customDisplays,
                mode: store.displayTargetMode,
                cursorPoint: point
            ) else { return false }
            return Self.isSeam(edge: edge, on: current, among: customDisplays, point: point)
        }
        guard let screen else { return false }
        return Self.isSeam(edge: edge, on: screen, point: point)
    }

    public enum SeamToleranceConstants {
        public static let seamGapThreshold: CGFloat = 20.0
        public static let viewportOverlapMargin: CGFloat = 15.0
    }

    /// Pure seam evaluator using `DisplayDescriptor`s for deterministic multi-display unit tests.
    public static func isSeam(
        edge: MountEdge,
        on display: DisplayDescriptor,
        among displays: [DisplayDescriptor],
        point: NSPoint
    ) -> Bool {
        guard displays.count > 1 else { return false }
        let currentFrame = display.frame

        for other in displays where other.displayID != display.displayID || other.frame != display.frame {
            let otherFrame = other.frame
            // Check vertical viewport overlap
            guard point.y >= otherFrame.minY - SeamToleranceConstants.viewportOverlapMargin &&
                  point.y <= otherFrame.maxY + SeamToleranceConstants.viewportOverlapMargin else { continue }

            if edge == .right {
                // Adjacent screen on right side (seam gap <= 20px)
                if abs(otherFrame.minX - currentFrame.maxX) <= SeamToleranceConstants.seamGapThreshold {
                    return true
                }
            } else {
                // Adjacent screen on left side (seam gap <= 20px)
                if abs(currentFrame.minX - otherFrame.maxX) <= SeamToleranceConstants.seamGapThreshold {
                    return true
                }
            }
        }
        return false
    }

    /// Determines whether edge is an adjacent inter-screen seam in multi-display setups
    public static func isSeam(edge: MountEdge, on screen: NSScreen, point: NSPoint) -> Bool {
        let screens = NSScreen.screens
        guard screens.count > 1 else { return false }
        return isSeam(
            edge: edge,
            on: DisplaySelector.descriptor(for: screen),
            among: DisplaySelector.descriptors(for: screens),
            point: point
        )
    }
}
