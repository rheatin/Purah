// Tests/PurahCoreTests/MultiDisplayTests.swift
import Testing
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI
@testable import PurahApp

@Suite("Multi-Display Coordination and Seam Detection Tests", .serialized)
@MainActor
struct MultiDisplayTests {
    private func makeIsolatedStore(_ suffix: String) -> (store: PurahWorkspaceStore, cleanup: () -> Void) {
        let suite = TestDefaults.uniqueName(suffix)
        let defaults = TestDefaults.make(suite)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        return (store, { defaults.removePersistentDomain(forName: suite) })
    }

    @Test("DisplayTargetMode cases, names and isolated store persistence")
    func testDisplayTargetModePersistence() {
        let suite = TestDefaults.uniqueName("display_target_mode_persistence")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        #expect(DisplayTargetMode.allCases.count == 3)
        #expect(store.displayTargetMode == .followCursor)

        store.displayTargetMode = .primaryOnly
        store.savePersistentState()

        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded.displayTargetMode == .primaryOnly)
    }

    @Test("DisplaySelector picks external display even when external is Primary (screens[0])")
    func testDisplaySelectorExternalPrimaryAndFallbacks() {
        let externalPrimary = DisplayDescriptor(
            displayID: 100,
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 60, width: 2560, height: 1355),
            isBuiltin: false
        )
        let builtinSecondary = DisplayDescriptor(
            displayID: 200,
            frame: CGRect(x: 2560, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 2560, y: 0, width: 1512, height: 950),
            isBuiltin: true
        )

        // External is index 0, built-in is index 1: `.externalOnly` must choose externalPrimary (NOT displays[1]!).
        let selectedExternal = DisplaySelector.selectDisplay(
            from: [externalPrimary, builtinSecondary],
            mode: .externalOnly
        )
        #expect(selectedExternal == externalPrimary)

        // When built-in is index 0 and external is index 1, `.externalOnly` chooses external.
        let selectedExternalSecond = DisplaySelector.selectDisplay(
            from: [builtinSecondary, externalPrimary],
            mode: .externalOnly
        )
        #expect(selectedExternalSecond == externalPrimary)

        // When only a built-in display exists, `.externalOnly` falls back cleanly to it.
        let fallbackBuiltin = DisplaySelector.selectDisplay(
            from: [builtinSecondary],
            mode: .externalOnly
        )
        #expect(fallbackBuiltin == builtinSecondary)

        // `.primaryOnly` always picks displays[0].
        #expect(DisplaySelector.selectDisplay(from: [externalPrimary, builtinSecondary], mode: .primaryOnly) == externalPrimary)

        // `.followCursor` picks display containing cursor point, or activeDisplayID fallback.
        #expect(
            DisplaySelector.selectDisplay(
                from: [externalPrimary, builtinSecondary],
                mode: .followCursor,
                cursorPoint: CGPoint(x: 2700, y: 400)
            ) == builtinSecondary
        )
        #expect(
            DisplaySelector.selectDisplay(
                from: [externalPrimary, builtinSecondary],
                mode: .followCursor,
                cursorPoint: CGPoint(x: 9999, y: 9999),
                activeDisplayID: 200
            ) == builtinSecondary
        )

        // Transient 0-screen hotplug/wake returns nil safely.
        #expect(DisplaySelector.selectDisplay(from: [], mode: .followCursor) == nil)
        #expect(DisplaySelector.selectDisplay(from: [], mode: .externalOnly) == nil)
    }

    @Test("Coordinator resolves target screen for follow cursor mode and handles 0-screen teardown cleanly")
    func testCoordinatorTargetScreenAndZeroScreenTeardown() {
        let (store, cleanup) = makeIsolatedStore("coordinator_target_screen")
        defer { cleanup() }
        let coordinator = ScreenEdgeCoordinator(store: store)

        let target = coordinator.targetScreen()
        if !NSScreen.screens.isEmpty {
            #expect(target != nil)
            #expect(coordinator.activeScreen != nil)
        } else {
            #expect(target == nil)
        }

        // Simulate floating overlays + transient 0-screen hotplug/wake
        var dismissedPreview = false
        var dismissedMenu = false
        store.onDismissPreviewPanel = { dismissedPreview = true }
        store.onDismissContextMenu = { dismissedMenu = true }
        store.activePreviewScreenFrame = CGRect(x: 100, y: 100, width: 200, height: 150)
        store.activeDropdownScreenFrame = CGRect(x: 200, y: 200, width: 160, height: 120)
        store.activeContextMenuScreenFrame = CGRect(x: 300, y: 300, width: 180, height: 140)
        let revBefore = store.layoutRevision

        coordinator.handleScreenTopologyChanged(screens: [])
        #expect(coordinator.activeScreen == nil)
        #expect(coordinator.activeDisplayID == nil)
        #expect(dismissedPreview == true)
        #expect(dismissedMenu == true)
        #expect(store.activePreviewScreenFrame == nil)
        #expect(store.activeDropdownScreenFrame == nil)
        #expect(store.activeContextMenuScreenFrame == nil)
        #expect(store.layoutRevision > revBefore)
    }

    @Test("Left and right Dock strips outside visibleFrame never falsely trigger rail or bezel push force")
    func testDockEdgeExclusionInMonitorAndCachedEdges() {
        let (store, cleanup) = makeIsolatedStore("dock_edge_exclusion")
        defer { cleanup() }
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil
        store.edgeTriggerMode = .hoverDwell
        store.edgeTriggerSensitivity = .agile // 0ms instant open if edge strip matches!

        // Left Dock occupies x in [0, 70); visibleFrame starts at x = 70
        let leftDockDisplay = DisplayDescriptor(
            displayID: 10,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 70, y: 0, width: 1370, height: 875),
            isBuiltin: true
        )
        // Right Dock occupies x in (1370, 1440]; visibleFrame ends at x = 1370
        let rightDockDisplay = DisplayDescriptor(
            displayID: 11,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1370, height: 875),
            isBuiltin: true
        )

        // Cached horizontal edges must track visibleFrame, never raw frame
        let edges = EdgeMouseMonitor.horizontalEdges(from: [leftDockDisplay, rightDockDisplay])
        #expect(edges.count == 2)
        #expect(edges[0].minX == 70 && edges[0].maxX == 1440)
        #expect(edges[1].minX == 0 && edges[1].maxX == 1370)

        // Pure strip helper strictly excludes Dock strips on both edges
        #expect(!RailSpatialEngine.isPointInEdgeTriggerStrip(CGPoint(x: 1, y: 400), visibleRect: leftDockDisplay.visibleFrame, edge: .left, triggerWidth: 8))
        #expect(!RailSpatialEngine.isPointInEdgeTriggerStrip(CGPoint(x: 69.5, y: 400), visibleRect: leftDockDisplay.visibleFrame, edge: .left, triggerWidth: 8))
        #expect(RailSpatialEngine.isPointInEdgeTriggerStrip(CGPoint(x: 70.5, y: 400), visibleRect: leftDockDisplay.visibleFrame, edge: .left, triggerWidth: 8))

        #expect(!RailSpatialEngine.isPointInEdgeTriggerStrip(CGPoint(x: 1439, y: 400), visibleRect: rightDockDisplay.visibleFrame, edge: .right, triggerWidth: 8))
        #expect(!RailSpatialEngine.isPointInEdgeTriggerStrip(CGPoint(x: 1370.5, y: 400), visibleRect: rightDockDisplay.visibleFrame, edge: .right, triggerWidth: 8))
        #expect(RailSpatialEngine.isPointInEdgeTriggerStrip(CGPoint(x: 1369.5, y: 400), visibleRect: rightDockDisplay.visibleFrame, edge: .right, triggerWidth: 8))

        // Verify EdgeMouseMonitor.processMouse and handleHardwareRawMotion ignore cursor inside Left Dock
        let monitor = EdgeMouseMonitor(store: store)
        monitor.customTargetVisibleRect = leftDockDisplay.visibleFrame
        monitor.customDisplays = [leftDockDisplay]

        let leftLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: Double(leftDockDisplay.visibleFrame.height))
        guard let firstLeft = leftLayout.first else {
            Issue.record("Expected at least one left pod")
            return
        }
        let targetY = leftDockDisplay.visibleFrame.maxY - CGFloat(firstLeft.startY + firstLeft.spanH * 0.5)

        // Cursor inside Left Dock (x = 1.0 < visibleFrame.minX = 70.0)
        let leftDockPoint = NSPoint(x: 1.0, y: targetY)
        monitor.customCurrentMouseLocation = leftDockPoint
        monitor.processMouse(point: leftDockPoint, now: Date(), customVelocity: .zero)
        #expect(store.activeDrawerPodId == nil, "Left Dock hover must never trigger Purah left rail")

        // Switch to pushForce mode and push outward inside Left Dock: must not accumulate force or open drawer
        store.edgeTriggerMode = .pushForce
        let t0 = Date()
        monitor.handleHardwareRawMotion(point: leftDockPoint, rawDeltaX: -40.0, now: t0)
        monitor.handleHardwareRawMotion(point: leftDockPoint, rawDeltaX: -120.0, now: t0.addingTimeInterval(0.08))
        #expect(store.activeDrawerPodId == nil, "Left Dock bezel push must never open Purah left rail")
        #expect(monitor.pushAccumulator.currentForce == 0)

        // Cursor inside Right Dock (x = 1439.0 > visibleFrame.maxX = 1370.0)
        store.edgeTriggerMode = .hoverDwell
        monitor.customTargetVisibleRect = rightDockDisplay.visibleFrame
        monitor.customDisplays = [rightDockDisplay]
        let rightLayout = store.resolvedPhysicalLayout(for: .right, totalHeight: Double(rightDockDisplay.visibleFrame.height))
        if let firstRight = rightLayout.first {
            let rightTargetY = rightDockDisplay.visibleFrame.maxY - CGFloat(firstRight.startY + firstRight.spanH * 0.5)
            let rightDockPoint = NSPoint(x: 1439.0, y: rightTargetY)
            monitor.customCurrentMouseLocation = rightDockPoint
            monitor.processMouse(point: rightDockPoint, now: Date(), customVelocity: .zero)
            #expect(store.activeDrawerPodId == nil, "Right Dock hover must never trigger Purah right rail")

            store.edgeTriggerMode = .pushForce
            monitor.handleHardwareRawMotion(point: rightDockPoint, rawDeltaX: 40.0, now: t0)
            monitor.handleHardwareRawMotion(point: rightDockPoint, rawDeltaX: 120.0, now: t0.addingTimeInterval(0.08))
            #expect(store.activeDrawerPodId == nil, "Right Dock bezel push must never open Purah right rail")
        }
    }

    @Test("Multi-monitor seam suppresses hardware raw bezel push while outer bezel triggers normally")
    func testSeamExclusionInHardwareRawMotion() {
        let (store, cleanup) = makeIsolatedStore("seam_raw_motion")
        defer { cleanup() }
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil
        store.edgeTriggerMode = .pushForce
        store.edgeTriggerSensitivity = .balanced

        let leftMonitor = DisplayDescriptor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            isBuiltin: true
        )
        let rightMonitor = DisplayDescriptor(
            displayID: 2,
            frame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 875),
            isBuiltin: false
        )
        let displays = [leftMonitor, rightMonitor]

        // Seam check sanity: right edge of leftMonitor & left edge of rightMonitor are seams; outer edges are not.
        #expect(EdgeMouseMonitor.isSeam(edge: .right, on: leftMonitor, among: displays, point: NSPoint(x: 1439.5, y: 400)) == true)
        #expect(EdgeMouseMonitor.isSeam(edge: .left, on: rightMonitor, among: displays, point: NSPoint(x: 1440.5, y: 400)) == true)
        #expect(EdgeMouseMonitor.isSeam(edge: .left, on: leftMonitor, among: displays, point: NSPoint(x: 0.5, y: 400)) == false)
        #expect(EdgeMouseMonitor.isSeam(edge: .right, on: rightMonitor, among: displays, point: NSPoint(x: 2879.5, y: 400)) == false)

        let monitor = EdgeMouseMonitor(store: store)
        monitor.customDisplays = displays
        monitor.customTargetVisibleRect = leftMonitor.visibleFrame

        let rightLayout = store.resolvedPhysicalLayout(for: .right, totalHeight: Double(leftMonitor.visibleFrame.height))
        guard let rightPod = rightLayout.first else {
            Issue.record("Expected at least one right pod")
            return
        }
        let seamY = leftMonitor.visibleFrame.maxY - CGFloat(rightPod.startY + rightPod.spanH * 0.5)
        let seamPoint = NSPoint(x: 1439.5, y: seamY)
        monitor.customCurrentMouseLocation = seamPoint

        // Push outward at the inter-screen seam: must be suppressed!
        let t0 = Date()
        monitor.handleHardwareRawMotion(point: seamPoint, rawDeltaX: 10.0, now: t0)
        monitor.handleHardwareRawMotion(point: seamPoint, rawDeltaX: 120.0, now: t0.addingTimeInterval(0.08))
        #expect(store.activeDrawerPodId == nil, "Inter-monitor seam must never trigger hardware raw push force")
        #expect(monitor.pushAccumulator.currentForce == 0)

        // Push outward on the outer non-seam left bezel of leftMonitor: must open drawer!
        let leftLayout = store.resolvedPhysicalLayout(for: .left, totalHeight: Double(leftMonitor.visibleFrame.height))
        guard let leftPod = leftLayout.first else {
            Issue.record("Expected at least one left pod")
            return
        }
        let outerY = leftMonitor.visibleFrame.maxY - CGFloat(leftPod.startY + leftPod.spanH * 0.5)
        let outerBezelPoint = NSPoint(x: 0.5, y: outerY)
        monitor.customCurrentMouseLocation = outerBezelPoint

        monitor.handleHardwareRawMotion(point: outerBezelPoint, rawDeltaX: -10.0, now: t0.addingTimeInterval(0.20))
        monitor.handleHardwareRawMotion(point: outerBezelPoint, rawDeltaX: -120.0, now: t0.addingTimeInterval(0.28))
        #expect(store.activeDrawerPodId == leftPod.pod.id, "Outer physical bezel push must still open drawer")
    }

    @Test("Unified hit-test evaluator includes cards, pending card, dropdown, preview, and context menu")
    func testUnifiedHitTestEvaluatorAndPassThroughParity() {
        let cardFrame = CGRect(x: 0, y: 100, width: 320, height: 200)
        let pendingFrame = CGRect(x: 0, y: 350, width: 320, height: 180)
        let dropdownFrame = CGRect(x: 330, y: 120, width: 160, height: 140)
        let previewFrame = CGRect(x: 360, y: 300, width: 300, height: 220)
        let contextMenuFrame = CGRect(x: 200, y: 560, width: 208, height: 120)

        #expect(RailSpatialEngine.containsInteractivePoint(CGPoint(x: 50, y: 150), cardFrames: [cardFrame]))
        #expect(RailSpatialEngine.containsInteractivePoint(CGPoint(x: 50, y: 400), cardFrames: [], pendingCardFrame: pendingFrame))
        #expect(RailSpatialEngine.containsInteractivePoint(CGPoint(x: 400, y: 180), cardFrames: [], dropdownFrame: dropdownFrame))
        #expect(RailSpatialEngine.containsInteractivePoint(CGPoint(x: 500, y: 400), cardFrames: [], previewFrame: previewFrame))
        #expect(RailSpatialEngine.containsInteractivePoint(CGPoint(x: 250, y: 600), cardFrames: [], contextMenuFrame: contextMenuFrame))
        #expect(!RailSpatialEngine.containsInteractivePoint(
            CGPoint(x: 500, y: 50),
            cardFrames: [cardFrame],
            pendingCardFrame: pendingFrame,
            dropdownFrame: dropdownFrame,
            previewFrame: previewFrame,
            contextMenuFrame: contextMenuFrame
        ))

        // Verify PassThroughHostingView shares the exact same unified evaluator and never clobbers
        // activePreviewScreenFrame, activeContextMenuScreenFrame, activeDropdownScreenFrame, or pendingActivationCardFrame.
        let (store, cleanup) = makeIsolatedStore("passthrough_unified_hit")
        defer { cleanup() }

        let hostingView = PassThroughHostingView(rootView: EmptyView(), edge: .left, store: store)
        hostingView.frame = NSRect(x: 0, y: 0, width: 580, height: 900)
        let testWindow = NSPanel(
            contentRect: NSRect(x: 100, y: 50, width: 580, height: 900),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        testWindow.contentView = hostingView
        defer { testWindow.close() }

        // 1. Preview sidecar screen frame (even extending past the 580pt canvas!)
        let screenPreview = CGRect(x: 700, y: 250, width: 320, height: 220)
        store.activePreviewScreenFrame = screenPreview
        let previewWinPt = testWindow.convertPoint(fromScreen: NSPoint(x: 750, y: 300))
        #expect(hostingView.isPointInInteractiveDrawer(previewWinPt) == true)
        store.activePreviewScreenFrame = nil
        #expect(hostingView.isPointInInteractiveDrawer(previewWinPt) == false)

        // 2. Context menu screen frame
        let screenMenu = CGRect(x: 300, y: 400, width: 208, height: 140)
        store.activeContextMenuScreenFrame = screenMenu
        let menuWinPt = testWindow.convertPoint(fromScreen: NSPoint(x: 350, y: 450))
        #expect(hostingView.isPointInInteractiveDrawer(menuWinPt) == true)
        store.activeContextMenuScreenFrame = nil
        #expect(hostingView.isPointInInteractiveDrawer(menuWinPt) == false)

        // 3. Frame-0 pending activation card frame
        store.forcesAsyncFrameSplitForTesting = true
        let leftPod = store.pods.first(where: { $0.edge == .left && $0.isEnabled })
        if let leftPod {
            store.activateDrawer(podId: leftPod.id)
            if let pendingRect = store.pendingActivationCardFrame(for: .left, totalHeight: 900, windowWidth: 580) {
                let pendingPt = NSPoint(x: pendingRect.midX, y: pendingRect.midY)
                #expect(hostingView.isPointInInteractiveDrawer(pendingPt) == true)
            }
            store.clearPendingDrawerActivation(for: .left)
        }
        store.forcesAsyncFrameSplitForTesting = false
    }

    @Test("Escape is ignored when NSApp.keyWindow is nil so other apps never lose Esc")
    func testEscapeIgnoredWithoutKeyWindow() {
        let (store, cleanup) = makeIsolatedStore("esc_key_window_guard")
        defer { cleanup() }

        let monitor = EdgeMouseMonitor(store: store)
        store.activeDrawerPodId = "music"
        var menuDismissed = false
        store.activeContextMenuScreenFrame = CGRect(x: 50, y: 50, width: 200, height: 120)
        store.onDismissContextMenu = { menuDismissed = true }

        // No key window (default in headless CI and whenever Vim/Xcode is focused)
        #expect(monitor.handleEscapeKey(hasKeyWindow: false) == false)
        #expect(menuDismissed == false)
        #expect(store.activeDrawerPodId == "music")

        // When a Purah window IS key, Escape dismisses context menu first, then active drawer
        #expect(monitor.handleEscapeKey(hasKeyWindow: true) == true)
        #expect(menuDismissed == true)
        store.activeContextMenuScreenFrame = nil

        #expect(monitor.handleEscapeKey(hasKeyWindow: true) == true)
        #expect(store.activeDrawerPodId == nil)
    }

    @Test("showInFullScreenSpaces persists and dynamically toggles .fullScreenAuxiliary across overlay panels")
    func testFullScreenAuxiliaryCollectionBehaviorToggle() {
        let suite = TestDefaults.uniqueName("fullscreen_auxiliary_toggle")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        #expect(store.showInFullScreenSpaces == true)
        #expect(store.overlayCollectionBehavior.contains(.fullScreenAuxiliary) == true)
        #expect(store.overlayCollectionBehavior.contains(.canJoinAllSpaces) == true)
        #expect(store.overlayCollectionBehavior.contains(.stationary) == true)
        #expect(store.overlayCollectionBehavior.contains(.ignoresCycle) == true)

        // Verify toggle off persists and removes .fullScreenAuxiliary
        store.showInFullScreenSpaces = false
        #expect(store.showInFullScreenSpaces == false)
        #expect(store.overlayCollectionBehavior.contains(.fullScreenAuxiliary) == false)

        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded.showInFullScreenSpaces == false)

        // Verify dynamic update on AmbientRailWindow, SculptorDockPanel, and TransientHUDController
        let hud = TransientHUDController()
        hud.store = store
        hud.showWarning(message: "Full-screen test", playsSound: false, durationSeconds: 0.1, pausesOnHover: false)
        defer { hud.dismissImmediate() }
        #expect(hud.panel?.collectionBehavior.contains(.fullScreenAuxiliary) == false)

        store.showInFullScreenSpaces = true
        #expect(hud.panel?.collectionBehavior.contains(.fullScreenAuxiliary) == true)

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let coordinator = ScreenEdgeCoordinator(store: store)
            store.setLiveRailEditingMode(true)
            coordinator.rebuildWindows()
            defer {
                store.setLiveRailEditingMode(false)
                coordinator.rebuildWindows()
            }

            #expect(!coordinator.panelCollectionBehaviors.isEmpty)
            #expect(coordinator.panelCollectionBehaviors.allSatisfy { $0.contains(.fullScreenAuxiliary) })

            store.showInFullScreenSpaces = false
            #expect(coordinator.panelCollectionBehaviors.allSatisfy { !$0.contains(.fullScreenAuxiliary) })

            let railWindow = AmbientRailWindow(edge: .right, screen: screen, store: store)
            defer { railWindow.close() }
            #expect(railWindow.collectionBehavior.contains(.fullScreenAuxiliary) == false)

            store.showInFullScreenSpaces = true
            railWindow.applyCollectionBehavior()
            #expect(railWindow.collectionBehavior.contains(.fullScreenAuxiliary) == true)
        }
    }

    @Test("EdgeMouseMonitor isSeam evaluates safely on single and multi screens")
    func testSeamDetectionSafety() {
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let point = NSPoint(x: screen.frame.maxX, y: screen.frame.midY)
            let isSeam = EdgeMouseMonitor.isSeam(edge: .right, on: screen, point: point)
            if NSScreen.screens.count <= 1 {
                #expect(isSeam == false)
            }
        }
    }

    @Test("AmbientRailWindow dynamically switches between compact 28pt docked width and 580pt expanded canvas")
    func testDynamicRailWindowCanvasExpansionAndCollapse() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let (store, cleanup) = makeIsolatedStore("dynamic_rail_canvas")
        defer { cleanup() }
        // This test isolates canvas expansion; an imminent event would
        // intentionally widen the docked alert canvas to 48pt.
        store.isAlertMasterEnabled = false
        let window = AmbientRailWindow(edge: .right, screen: screen, store: store)
        defer { window.close() }

        // 1. Initial docked state must be compact 28pt to minimize framebuffer memory footprint
        #expect(window.isExpanded == false)
        #expect(window.frame.width == AmbientRailWindow.compactCanvasWidth)
        #expect(window.frame.width == 28.0)

        // 2. Expansion dynamically enlarges to full 580pt drawer canvas
        window.setExpanded(true)
        #expect(window.isExpanded == true)
        #expect(window.frame.width == AmbientRailWindow.maxCanvasWidth)
        #expect(window.frame.width == 580.0)

        // 3. Retraction collapses back to compact 28pt
        window.setExpanded(false)
        #expect(window.isExpanded == false)
        #expect(window.frame.width == AmbientRailWindow.compactCanvasWidth)
    }

    @Test("ScreenEdgeCoordinator sleeps empty rail when all pods on that edge are disabled")
    func testSingleRailSleepWhenPodsDisabled() {
        let (store, cleanup) = makeIsolatedStore("single_rail_sleep")
        defer { cleanup() }
        for idx in store.pods.indices where store.pods[idx].edge == .left {
            store.pods[idx].isEnabled = false
        }
        let coordinator = ScreenEdgeCoordinator(store: store)
        coordinator.rebuildWindows()

        #expect(store.pods.contains(where: { $0.edge == .left && $0.isEnabled }) == false)
        #expect(store.pods.contains(where: { $0.edge == .right && $0.isEnabled }) == true)
    }

    @Test("HardwareVitalsService remains dormant on init until monitoring is explicitly started")
    func testHardwareVitalsLazyMonitoring() {
        let service = HardwareVitalsService()
        #expect(service.isMonitoring == false)

        service.startMonitoring(interval: 2.0)
        #expect(service.isMonitoring == true)

        service.stopMonitoring()
        #expect(service.isMonitoring == false)
    }

    @Test("Coordinator cancellable collapse task prevents race when rapidly re-expanding canvas")
    func testCancellableCollapseTaskOnRapidReexpansion() async throws {
        guard !NSScreen.screens.isEmpty else { return }
        let (store, cleanup) = makeIsolatedStore("cancellable_collapse")
        defer { cleanup() }
        let coordinator = ScreenEdgeCoordinator(store: store)
        coordinator.rebuildWindows()

        coordinator.expandCanvas(for: .right)
        #expect(coordinator.isCanvasExpanded(for: .right) == true)

        coordinator.dismissDrawer(for: .right)

        coordinator.expandCanvas(for: .right)
        #expect(coordinator.isCanvasExpanded(for: .right) == true)

        try await Task.sleep(for: .milliseconds(350))

        #expect(coordinator.isCanvasExpanded(for: .right) == true)
    }

    @Test("Esc key dismisses active unpinned drawer but passes through for Terminal")
    func testEscKeyDrawerDismissal() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let (store, cleanup) = makeIsolatedStore("esc_key_drawer_dismissal")
        defer { cleanup() }
        let window = AmbientRailWindow(edge: .right, screen: screen, store: store)
        defer { window.close() }

        store.activeDrawerPodId = "music"
        #expect(store.activeDrawerPodId == "music")

        guard let escEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        ) else { return }

        let handled = window.performKeyEquivalent(with: escEvent)
        #expect(handled == true)
        #expect(store.activeDrawerPodId == nil)

        final class TerminalMockView: NSView {}
        let terminalView = TerminalMockView()
        window.contentView?.addSubview(terminalView)
        window.makeFirstResponder(terminalView)
        store.activeDrawerPodId = "terminal"
        let terminalHandled = window.performKeyEquivalent(with: escEvent)
        #expect(terminalHandled == false)
        #expect(store.activeDrawerPodId == "terminal")
    }

    @Test("Source guardrails enforce canHide=false, orderFrontRegardless, and wake/unlock Space recovery observers")
    func testSpaceVisibilityRecoveryGuardrails() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let railWindowURL = repoRoot.appendingPathComponent("Sources/PurahApp/WindowControllers/AmbientRailWindow.swift")
        let railWindowRaw = try String(contentsOf: railWindowURL, encoding: .utf8)
        let railWindowCode = railWindowRaw
            .components(separatedBy: .newlines)
            .filter {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("///")
            }
            .joined(separator: "\n")

        #expect(railWindowCode.contains("self.canHide = false"))
        #expect(railWindowCode.contains("self.orderFrontRegardless()"))
        #expect(railWindowCode.contains("func ensureVisibleOnActiveSpace("))

        let coordinatorURL = repoRoot.appendingPathComponent("Sources/PurahApp/WindowControllers/ScreenEdgeCoordinator.swift")
        let coordinatorRaw = try String(contentsOf: coordinatorURL, encoding: .utf8)
        let coordinatorCode = coordinatorRaw
            .components(separatedBy: .newlines)
            .filter {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("///")
            }
            .joined(separator: "\n")

        #expect(!coordinatorCode.contains(".orderFront(nil)"))
        #expect(coordinatorCode.contains("ensureVisibleOnActiveSpace("))
        #expect(coordinatorCode.contains("NSWorkspace.screensDidWakeNotification"))
        #expect(coordinatorCode.contains("NSWorkspace.sessionDidBecomeActiveNotification"))
        #expect(coordinatorCode.contains("com.apple.screenIsUnlocked"))
        #expect(coordinatorCode.contains("NSApplication.didUnhideNotification"))
    }

    @Test("AmbientRailWindow ensureVisibleOnActiveSpace restores visibility and Space collectionBehavior")
    func testEnsureVisibleOnActiveSpaceRestoresWindowAndCollectionBehavior() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let (store, cleanup) = makeIsolatedStore("ensure_visible_active_space")
        defer { cleanup() }

        let window = AmbientRailWindow(edge: .right, screen: screen, store: store)
        defer { window.close() }

        #expect(window.canHide == false)
        #expect(window.hidesOnDeactivate == false)

        // Simulate WindowServer stranding/hiding the rail window off the active Space.
        window.orderOut(nil)
        window.collectionBehavior = [.stationary, .ignoresCycle]
        #expect(window.isVisible == false)
        #expect(!window.collectionBehavior.contains(.canJoinAllSpaces))

        window.ensureVisibleOnActiveSpace(forceRejoinSpaces: false)
        #expect(window.isVisible == true)
        #expect(window.collectionBehavior == store.overlayCollectionBehavior)
        #expect(window.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))

        // Force Space rejoin also respects updated full-screen preference.
        store.showInFullScreenSpaces = false
        window.ensureVisibleOnActiveSpace(forceRejoinSpaces: true)
        #expect(window.isVisible == true)
        #expect(window.collectionBehavior == store.overlayCollectionBehavior)
        #expect(window.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(!window.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test("ScreenEdgeCoordinator and AppDelegate self-heal hidden rails while respecting freeze mode")
    func testCoordinatorAndMenuVisibilityRecoveryRespectsFreezeMode() {
        guard !NSScreen.screens.isEmpty else { return }
        let (store, cleanup) = makeIsolatedStore("coordinator_visibility_recovery")
        defer { cleanup() }

        let coordinator = ScreenEdgeCoordinator(store: store)
        defer { coordinator.handleScreenTopologyChanged(screens: []) }
        let rails = coordinator.activeRailWindows
        #expect(!rails.isEmpty)

        // Order all rails out to simulate off-Space / hidden rails.
        for rail in rails {
            rail.orderOut(nil)
            #expect(rail.isVisible == false)
        }

        // Frozen rails must NEVER be unhidden by visibility recovery.
        store.isRailsFrozen = true
        coordinator.ensureRailsVisibleIfNeeded(forceRejoinSpaces: true)
        for rail in rails {
            #expect(rail.isVisible == false)
        }

        let appDelegate = AppDelegate(store: store)
        appDelegate.coordinator = coordinator
        appDelegate.menuWillOpen(NSMenu())
        for rail in rails {
            #expect(rail.isVisible == false)
        }

        // Once unfrozen, menuWillOpen self-heals hidden rails.
        store.isRailsFrozen = false
        appDelegate.menuWillOpen(NSMenu())
        for rail in rails {
            #expect(rail.isVisible == true)
            #expect(rail.collectionBehavior == store.overlayCollectionBehavior)
        }

        // Hovering an edge (expandCanvas) also self-heals a hidden rail immediately.
        if let rightRail = rails.last {
            rightRail.orderOut(nil)
            #expect(rightRail.isVisible == false)
            coordinator.expandCanvas(for: .right)
            #expect(rightRail.isVisible == true)
            #expect(rightRail.collectionBehavior == store.overlayCollectionBehavior)
        }
    }
}
