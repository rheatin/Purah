// Tests/PurahCoreTests/EdgeInteractionPolishTests.swift
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI
@testable import PurahApp

@Suite("Edge Interaction & Feel Polish Tests")
@MainActor
struct EdgeInteractionPolishTests {

    // MARK: - Velocity Tracker & Deceleration Stability

    @Test("VelocityTracker handles zero or sub-millisecond dt without NaN or infinite spikes")
    func velocityTrackerSubMillisecondProtection() {
        var tracker = VelocityTracker()
        let t0 = Date()
        tracker.add(point: CGPoint(x: 100, y: 100), timestamp: t0)
        // Sub-millisecond sample (e.g. 0.0001s)
        tracker.add(point: CGPoint(x: 101, y: 100), timestamp: t0.addingTimeInterval(0.0001))
        let v = tracker.currentVelocity()
        #expect(!v.x.isNaN)
        #expect(!v.y.isNaN)
        #expect(!v.x.isInfinite)
        #expect(!v.y.isInfinite)
    }

    @Test("VelocityTracker adapts quickly to sharp braking without ghost trailing velocity")
    func velocityTrackerBrakingAdaptation() {
        var tracker = VelocityTracker()
        var t = Date()
        // Fast fling inwards
        for i in 0..<5 {
            t = t.addingTimeInterval(0.016) // 60Hz
            tracker.add(point: CGPoint(x: CGFloat(i * 30), y: 200), timestamp: t)
        }
        let fastVx = tracker.currentVelocity().x
        #expect(fastVx > 1000)

        // Sharp dead-stop braking for 50ms
        for _ in 0..<3 {
            t = t.addingTimeInterval(0.016)
            tracker.add(point: CGPoint(x: 150, y: 200), timestamp: t)
        }
        let stoppedVx = tracker.currentVelocity().x
        #expect(stoppedVx < 100, "After sharp braking, trailing anchor selection must drop velocity near zero")
    }

    // MARK: - Fling Intent Detector Edge Normalization

    @Test("FlingIntentDetector normalizes edge distance symmetrically for left and right edges")
    func flingIntentDetectorSymmetricMargins() {
        let detector = FlingIntentDetector()

        // Left edge: x = 4 in 8pt margin
        let leftIntent = detector.evaluate(
            point: CGPoint(x: 4.0, y: 300.0),
            velocity: CGPoint(x: -200.0, y: 40.0),
            edge: .left,
            edgeMargin: 8.0
        )
        #expect(leftIntent == .candidateDwell)

        // Right edge with signed coordinate: x = -4 relative to right bezel (in -8...0 margin)
        let rightSignedIntent = detector.evaluate(
            point: CGPoint(x: -4.0, y: 300.0),
            velocity: CGPoint(x: 200.0, y: 40.0),
            edge: .right,
            edgeMargin: 8.0
        )
        #expect(rightSignedIntent == .candidateDwell)

        // Right edge with absolute distance: x = 4 from right bezel
        let rightAbsIntent = detector.evaluate(
            point: CGPoint(x: 4.0, y: 300.0),
            velocity: CGPoint(x: 200.0, y: 40.0),
            edge: .right,
            edgeMargin: 8.0
        )
        #expect(rightAbsIntent == .candidateDwell)
    }

    @Test("FlingIntentDetector suppresses steep vertical movement racing to corners or scrollbars")
    func flingIntentDetectorVerticalFlingSuppression() {
        let detector = FlingIntentDetector()
        let intent = detector.evaluate(
            point: CGPoint(x: 3.0, y: 150.0),
            velocity: CGPoint(x: 50.0, y: 1400.0),
            edge: .left,
            edgeMargin: 8.0
        )
        #expect(intent == .verticalFlingSuppressed)
    }

    // MARK: - Push Force Accumulation & Decay

    @Test("PushForceAccumulator accumulates inward push and resets on retreat")
    func pushForceAccumulationAndRetreat() {
        var acc = PushForceAccumulator()
        let t0 = Date()

        // Outward push against bezel
        let triggered1 = acc.push(outwardDelta: 10.0, timestamp: t0, threshold: 25.0)
        #expect(!triggered1)
        #expect(acc.accumulatedForce == 10.0)

        let triggered2 = acc.push(outwardDelta: 18.0, timestamp: t0.addingTimeInterval(0.016), threshold: 25.0)
        #expect(triggered2, "Accumulating >25pt push force must trigger activation")

        // Inward retreat resets accumulator immediately (anti-accidental touch protection)
        let triggered3 = acc.push(outwardDelta: -10.0, timestamp: t0.addingTimeInterval(0.05), threshold: 25.0)
        #expect(!triggered3)
        #expect(acc.accumulatedForce == 0, "Inward retreat must reset accumulated force")
    }

    // MARK: - Motion Policy Gating

    @Test("PurahMotionPolicy fastSpring respects reduceMotion flag")
    func motionPolicyFastSpringReduceMotion() {
        let spring = PurahMotionPolicy.fastSpring(reduceMotion: false)
        let reduced = PurahMotionPolicy.fastSpring(reduceMotion: true)
        #expect(spring != reduced)

        let appKitResolved = PurahMotionPolicy.resolved(PurahMotionPolicy.drawerEntrance)
        #expect(appKitResolved == PurahMotionPolicy.animation(PurahMotionPolicy.drawerEntrance, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
    }

    // MARK: - Transient HUD Panel Frame Clamping

    @Test("TransientHUDController resolves panel frame clamped within screen visibleFrame")
    func transientHUDFrameClamping() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let screenVisible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let contentSize = CGSize(width: 320, height: 50)

        // Default layout positioning near top center
        let resolved = TransientHUDController.resolvedPanelFrame(
            contentSize: contentSize,
            visibleFrame: screenVisible
        )

        #expect(resolved.width == contentSize.width)
        #expect(resolved.height == contentSize.height)
        #expect(resolved.minX >= screenVisible.minX)
        #expect(resolved.maxX <= screenVisible.maxX)
        #expect(resolved.minY >= screenVisible.minY)
        #expect(resolved.maxY <= screenVisible.maxY)
    }

    // MARK: - Escape Key Routing Hierarchy

    @Test("EdgeMouseMonitor Escape routing prioritizes context menu over dropdown and drawer")
    func escapeRoutingPriority() {
        let store = TestDefaults.makeWorkspaceStore("escape-priority")

        store.activeDrawerPodId = "shelf"
        store.activeDropdownScreenFrame = CGRect(x: 100, y: 100, width: 150, height: 200)
        store.activeContextMenuScreenFrame = CGRect(x: 120, y: 120, width: 100, height: 100)

        var contextMenuDismissed = false
        store.onDismissContextMenu = {
            contextMenuDismissed = true
        }

        // First escape dismisses context menu
        let handled1 = EdgeMouseMonitor.dispatchEscape(store: store)
        #expect(handled1 == true)
        #expect(contextMenuDismissed == true)
        #expect(store.activeDrawerPodId == "shelf", "Context menu dismiss must not prematurely close active drawer")

        // Reset context menu state
        store.activeContextMenuScreenFrame = nil

        // Second escape dismisses inline dropdown
        let handled2 = EdgeMouseMonitor.dispatchEscape(store: store)
        #expect(handled2 == true)
        #expect(store.activeDropdownScreenFrame == nil)
        #expect(store.activeDrawerPodId == "shelf")

        // Third escape dismisses the active drawer
        let handled3 = EdgeMouseMonitor.dispatchEscape(store: store)
        #expect(handled3 == true)
        #expect(store.activeDrawerPodId == nil)
    }

    @Test("EdgeMouseMonitor yields Escape when active text editor or Terminal is in use")
    func escapeRoutingYieldsToActiveEditor() {
        let store = TestDefaults.makeWorkspaceStore("escape-yield")
        store.activeDrawerPodId = "terminal"

        let fieldEditor = NSTextView()
        fieldEditor.isFieldEditor = true

        let shouldYield = EdgeMouseMonitor.shouldYieldEscape(to: fieldEditor)
        #expect(shouldYield == true)

        let handled = EdgeMouseMonitor.dispatchEscape(store: store, firstResponder: fieldEditor)
        #expect(handled == false, "Escape must yield when field editor is active so user can cancel editing")
    }

    // MARK: - Ambient Rail Window Keyboard Ergonomics

    @Test("AmbientRailWindow keyboard shortcuts step pods and toggle pin")
    func ambientRailWindowKeyboardErgonomics() {
        let store = TestDefaults.makeWorkspaceStore("keyboard-ergonomics")
        let activePodId = store.pods.first(where: \.isEnabled)?.id ?? "notes"
        store.activeDrawerPodId = activePodId

        #expect(!store.isItemPinned(id: activePodId))

        // Simulate ⌘⇧P pin toggle
        AmbientRailWindow.toggleActiveDrawerPin(in: store)
        #expect(store.isItemPinned(id: activePodId))

        // Unpin
        AmbientRailWindow.toggleActiveDrawerPin(in: store)
        #expect(!store.isItemPinned(id: activePodId))

        // ⌘W closes unpinned drawer
        AmbientRailWindow.closeActiveDrawerIfUnpinned(in: store)
        #expect(store.activeDrawerPodId == nil)
    }
}
