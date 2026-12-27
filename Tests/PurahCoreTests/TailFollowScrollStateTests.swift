// Tests/PurahCoreTests/TailFollowScrollStateTests.swift
import Testing
import Foundation
import CoreGraphics
import Observation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("Tail-Follow Scroll State Tests")
struct TailFollowScrollStateTests {

    @Test("Gentle upward trackpad scroll from pinned bottom immediately disengages tail-follow")
    func testGentleUpwardScrollFromBottomDisengages() {
        var state = TailFollowScrollState()
        // Pinned at bottom of a 900pt chat inside a 300pt viewport (distanceFromBottom == 0).
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 900, now: 10.0)
        #expect(state.followsTail == true)
        #expect(state.shouldAutoScrollOnContentUpdate == true)
        #expect(state.hasScrollableOverflow == true)
        #expect(state.distanceFromBottom == 0)
        #expect(state.showsJumpToBottom == false)

        // Single gentle upward trackpad gesture (0.4pt, previously dropped by > 1.0 & blocked by 12 < 16 Catch-22).
        let disengaged = state.handleScrollWheel(deltaY: 0.4, deltaX: 0.0, now: 10.1)
        #expect(disengaged == true)
        #expect(state.followsTail == false)
        #expect(state.shouldAutoScrollOnContentUpdate == false)
        #expect(state.showsJumpToBottom == true)
    }

    @Test("Fast upward flick from pinned bottom immediately disengages tail-follow")
    func testUpwardFlickFromBottomDisengages() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 650, now: 10.0)

        let disengaged = state.handleScrollWheel(deltaY: 12.0, deltaX: 0.5, now: 10.05)
        #expect(disengaged == true)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)
    }

    @Test("Subsequent streaming geometry updates never re-pin while disengaged")
    func testStreamingGrowthNeverRepinsAfterUpwardScroll() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 800, now: 20.0)
        state.handleScrollWheel(deltaY: 1.5, deltaX: 0, now: 20.1)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        // Streaming tokens grow the document beneath the user's reading position.
        let samples: [(TimeInterval, CGFloat)] = [(0.15, 2.0), (0.30, 8.0), (0.60, 40.0), (1.20, 200.0)]
        for (offset, distance) in samples {
            state.updateGeometry(
                bottomMaxY: 300 + distance,
                viewportHeight: 300,
                contentHeight: 800 + distance,
                now: 20.1 + offset
            )
            #expect(state.followsTail == false)
            #expect(state.shouldAutoScrollOnContentUpdate == false)
            #expect(state.showsJumpToBottom == true)
            #expect(state.distanceFromBottom == distance)
        }
    }

    @Test("Upward scroll cooldown prevents premature re-pinning near bottom")
    func testUpwardCooldownPreventsPrematureRepin() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 700, now: 30.0)
        state.handleScrollWheel(deltaY: 2.0, deltaX: 0, now: 30.0)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        // Geometry report 0.1s later with small distanceFromBottom (5pt <= 10pt) must NOT re-pin.
        state.updateGeometry(bottomMaxY: 305, viewportHeight: 300, contentHeight: 700, now: 30.1)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        // Even a slight downward bounce within the 0.45s cooldown must NOT re-pin.
        state.handleScrollWheel(deltaY: -1.0, deltaX: 0, now: 30.2)
        state.updateGeometry(bottomMaxY: 305, viewportHeight: 300, contentHeight: 700, now: 30.25)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)
    }

    @Test("Deliberately scrolling down to bottom past cooldown re-engages tail-follow")
    func testScrollingBackDownPastCooldownReengages() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 900, now: 40.0)
        state.handleScrollWheel(deltaY: 6.0, deltaX: 0, now: 40.0)
        state.updateGeometry(bottomMaxY: 420, viewportHeight: 300, contentHeight: 900, now: 40.1)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        // Scroll back down after cooldown (> 0.45s), still 60pt away -> stays disengaged.
        state.handleScrollWheel(deltaY: -8.0, deltaX: 0, now: 40.6)
        state.updateGeometry(bottomMaxY: 360, viewportHeight: 300, contentHeight: 900, now: 40.65)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        // Reach within reattachBottomThreshold (<= 10pt) -> re-engages and hides button.
        state.updateGeometry(bottomMaxY: 308, viewportHeight: 300, contentHeight: 900, now: 40.7)
        #expect(state.followsTail == true)
        #expect(state.shouldAutoScrollOnContentUpdate == true)
        #expect(state.showsJumpToBottom == false)
    }

    @Test("Downward scroll while already within bottom threshold past cooldown re-engages immediately")
    func testDownwardScrollAtBottomPastCooldownReengagesImmediately() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 900, now: 50.0)
        state.handleScrollWheel(deltaY: 3.0, deltaX: 0, now: 50.0)
        state.updateGeometry(bottomMaxY: 306, viewportHeight: 300, contentHeight: 900, now: 50.1)
        #expect(state.followsTail == false)

        state.handleScrollWheel(deltaY: -8.0, deltaX: 0, now: 50.6)
        #expect(state.followsTail == true)
        #expect(state.showsJumpToBottom == false)
    }

    @Test("jumpToBottom immediately re-engages tail-follow and hides button")
    func testJumpToBottomReengagesImmediately() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 900, now: 60.0)
        state.handleScrollWheel(deltaY: 5.0, deltaX: 0, now: 60.0)
        state.updateGeometry(bottomMaxY: 500, viewportHeight: 300, contentHeight: 900, now: 60.05)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        state.jumpToBottom()
        #expect(state.followsTail == true)
        #expect(state.shouldAutoScrollOnContentUpdate == true)
        #expect(state.showsJumpToBottom == false)
    }

    @Test("Horizontal trackpad swipes do not disengage tail-follow")
    func testHorizontalSwipesDoNotDisengage() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 300, viewportHeight: 300, contentHeight: 900, now: 70.0)

        let disengagedEqual = state.handleScrollWheel(deltaY: 4.0, deltaX: 4.0, now: 70.1)
        let disengagedHorizontal = state.handleScrollWheel(deltaY: 2.0, deltaX: -10.0, now: 70.2)
        #expect(disengagedEqual == false)
        #expect(disengagedHorizontal == false)
        #expect(state.followsTail == true)
        #expect(state.showsJumpToBottom == false)
    }

    @Test("Non-overflowing short chat never shows jump-to-bottom button")
    func testNonOverflowingChatDoesNotShowButton() {
        var state = TailFollowScrollState()
        state.updateGeometry(bottomMaxY: 180, viewportHeight: 300, contentHeight: 180, now: 80.0)
        #expect(state.hasScrollableOverflow == false)
        #expect(state.showsJumpToBottom == false)

        let disengaged = state.handleScrollWheel(deltaY: 10.0, deltaX: 0, now: 80.1)
        #expect(disengaged == false)
        #expect(state.followsTail == true)
        #expect(state.showsJumpToBottom == false)

        // Even if manually disengaged on short content, updateGeometry keeps button hidden.
        state.disengageForManualNavigation()
        state.updateGeometry(bottomMaxY: 180, viewportHeight: 300, contentHeight: 180, now: 80.2)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == false)
    }

    @Test("AppKit-to-SwiftUI coordinate conversion accurately tests viewport hit membership")
    func testEventLocationInSwiftUIGlobalRect() {
        // Window is 800pt tall; SwiftUI scroll viewport sits at x: [20, 414], y: [100, 360] from top.
        let viewportRect = CGRect(x: 20, y: 100, width: 394, height: 260)
        let windowHeight: CGFloat = 800

        // Center of viewport in SwiftUI coords: (217, 230) -> AppKit bottom-left Y = 800 - 230 = 570.
        #expect(
            TailFollowScrollState.isEventLocationInSwiftUIGlobalRect(
                appKitLocationInWindow: CGPoint(x: 217, y: 570),
                windowHeight: windowHeight,
                swiftUIGlobalRect: viewportRect
            ) == true
        )

        // Point below viewport (e.g. composer dock at SwiftUI y = 450 -> AppKit y = 350).
        #expect(
            TailFollowScrollState.isEventLocationInSwiftUIGlobalRect(
                appKitLocationInWindow: CGPoint(x: 217, y: 350),
                windowHeight: windowHeight,
                swiftUIGlobalRect: viewportRect
            ) == false
        )

        // Point above viewport (header at SwiftUI y = 40 -> AppKit y = 760).
        #expect(
            TailFollowScrollState.isEventLocationInSwiftUIGlobalRect(
                appKitLocationInWindow: CGPoint(x: 217, y: 760),
                windowHeight: windowHeight,
                swiftUIGlobalRect: viewportRect
            ) == false
        )

        // Guard against empty rect or invalid window height.
        #expect(
            TailFollowScrollState.isEventLocationInSwiftUIGlobalRect(
                appKitLocationInWindow: CGPoint(x: 217, y: 570),
                windowHeight: 0,
                swiftUIGlobalRect: viewportRect
            ) == false
        )
        #expect(
            TailFollowScrollState.isEventLocationInSwiftUIGlobalRect(
                appKitLocationInWindow: CGPoint(x: 217, y: 570),
                windowHeight: windowHeight,
                swiftUIGlobalRect: .zero
            ) == false
        )
    }

    // MARK: - Native macOS 15 Scroll Geometry & Phase State Machine Tests

    @Test("Native interacting upward scroll from bottom immediately disengages tail-follow and shows jump button")
    func testNativeInteractingUpwardScrollImmediatelyDisengages() {
        var state = TailFollowScrollState()
        let atBottom = TailScrollGeometry(offsetY: 600, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: .zero, to: atBottom, phase: .idle, now: 100.0)
        #expect(state.followsTail == true)
        #expect(state.showsJumpToBottom == false)
        #expect(state.hasScrollableOverflow == true)
        #expect(state.distanceFromBottom == 0)

        // User initiates upward scroll gesture (.interacting) and moves 15pt up.
        state.handlePhaseChange(from: .idle, to: .interacting, now: 100.1)
        let scrolledUp = TailScrollGeometry(offsetY: 585, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: atBottom, to: scrolledUp, phase: .interacting, now: 100.12)

        #expect(state.followsTail == false)
        #expect(state.shouldAutoScrollOnContentUpdate == false)
        #expect(state.showsJumpToBottom == true)
        #expect(state.distanceFromBottom == 15)
    }

    @Test("Streaming content growth while idle never re-engages tail-follow and keeps jump button visible")
    func testNativeStreamingContentGrowthNeverReengagesWhileDisengaged() {
        var state = TailFollowScrollState()
        let initial = TailScrollGeometry(offsetY: 100, contentHeight: 400, viewportHeight: 300)
        state.handleGeometryChange(from: .zero, to: initial, phase: .idle, now: 200.0)

        // User scrolls upward 20pt while streaming begins.
        state.handlePhaseChange(from: .idle, to: .interacting, now: 200.1)
        let userUp = TailScrollGeometry(offsetY: 80, contentHeight: 400, viewportHeight: 300)
        state.handleGeometryChange(from: initial, to: userUp, phase: .interacting, now: 200.12)
        state.handlePhaseChange(from: .interacting, to: .idle, now: 200.2)

        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        // Content grows rapidly while phase == .idle (400 -> 450 -> 600 -> 1200).
        let heights: [CGFloat] = [450, 600, 1200]
        var prev = userUp
        var t: TimeInterval = 200.5
        for h in heights {
            let next = TailScrollGeometry(offsetY: 80, contentHeight: h, viewportHeight: 300)
            state.handleGeometryChange(from: prev, to: next, phase: .idle, now: t)
            #expect(state.followsTail == false)
            #expect(state.shouldAutoScrollOnContentUpdate == false)
            #expect(state.showsJumpToBottom == true)
            #expect(state.distanceFromBottom == h - 380)
            prev = next
            t += 0.3
        }
    }

    @Test("Scrolling back down to bottom after cooldown re-attaches tail-follow and hides jump button")
    func testNativeScrollingDownToBottomAfterCooldownReattaches() {
        var state = TailFollowScrollState()
        let bottom = TailScrollGeometry(offsetY: 600, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: .zero, to: bottom, phase: .idle, now: 300.0)

        // Scroll up to distanceFromBottom = 180.
        state.handlePhaseChange(from: .idle, to: .interacting, now: 300.1)
        let scrolledUp = TailScrollGeometry(offsetY: 420, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: bottom, to: scrolledUp, phase: .interacting, now: 300.15)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        // Immediate downward bounce within 0.35s cooldown must NOT re-attach even near bottom.
        let nearBottomTooSoon = TailScrollGeometry(offsetY: 595, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: scrolledUp, to: nearBottomTooSoon, phase: .interacting, now: 300.30)
        #expect(state.followsTail == false)

        // Scroll downward through mid-document (> 24pt from bottom) after cooldown:
        // must NOT overwrite lastUpwardScrollAt, and reaching <= 10pt must re-attach.
        let midDown = TailScrollGeometry(offsetY: 500, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: scrolledUp, to: midDown, phase: .interacting, now: 300.60)
        #expect(state.followsTail == false)
        #expect(state.showsJumpToBottom == true)

        let reachedBottom = TailScrollGeometry(offsetY: 594, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: midDown, to: reachedBottom, phase: .interacting, now: 300.70)
        #expect(state.followsTail == true)
        #expect(state.shouldAutoScrollOnContentUpdate == true)
        #expect(state.showsJumpToBottom == false)
    }

    // MARK: - TailFollowScrollController Observation & Phase Tests

    @Test("TailFollowScrollController suppresses auto-scroll during interacting/decelerating and avoids redundant observable writes")
    @MainActor
    func testControllerPhaseSuppressionAndZeroRedundantWrites() {
        final class Counter: @unchecked Sendable {
            var count = 0
        }

        let controller = TailFollowScrollController()
        let atBottom = TailScrollGeometry(offsetY: 600, contentHeight: 900, viewportHeight: 300)
        controller.handleGeometryChange(old: .zero, new: atBottom, now: 10.0)
        #expect(controller.shouldAutoScrollOnContentUpdate == true)
        #expect(controller.showsJumpToBottom == false)

        // Track observation invalidations of `showsJumpToBottom` while nothing flips it.
        let invalidations = Counter()
        withObservationTracking {
            _ = controller.showsJumpToBottom
        } onChange: {
            invalidations.count += 1
        }

        // Phase changes to .interacting / .decelerating suppress auto-scroll immediately.
        controller.handlePhaseChange(.interacting, now: 10.1)
        #expect(controller.shouldAutoScrollOnContentUpdate == false)

        controller.handlePhaseChange(.decelerating, now: 10.2)
        #expect(controller.shouldAutoScrollOnContentUpdate == false)

        controller.handlePhaseChange(.idle, now: 10.3)
        #expect(controller.shouldAutoScrollOnContentUpdate == true)

        // Streaming growth while pinned at bottom must produce ZERO observable writes.
        let grown = TailScrollGeometry(offsetY: 700, contentHeight: 1000, viewportHeight: 300)
        controller.handleGeometryChange(old: atBottom, new: grown, now: 10.4)
        #expect(invalidations.count == 0, "Unchanged showsJumpToBottom must trigger ZERO @Observable invalidations")

        // Now scroll upward -> showsJumpToBottom flips false -> true (exactly 1 invalidation).
        controller.handlePhaseChange(.interacting, now: 10.5)
        let scrolledUp = TailScrollGeometry(offsetY: 640, contentHeight: 1000, viewportHeight: 300)
        controller.handleGeometryChange(old: grown, new: scrolledUp, now: 10.55)
        #expect(controller.showsJumpToBottom == true)
        #expect(controller.shouldAutoScrollOnContentUpdate == false)
        #expect(invalidations.count == 1)

        // Subsequent streaming updates while disengaged must trigger ZERO additional writes.
        let followUpInvalidations = Counter()
        withObservationTracking {
            _ = controller.showsJumpToBottom
        } onChange: {
            followUpInvalidations.count += 1
        }
        controller.handlePhaseChange(.idle, now: 10.6)
        controller.handleGeometryChange(
            old: scrolledUp,
            new: TailScrollGeometry(offsetY: 640, contentHeight: 1300, viewportHeight: 300),
            now: 10.8
        )
        #expect(followUpInvalidations.count == 0)

        // Clicking jumpToBottom re-engages and runs action.
        var didRunScrollAction = false
        controller.jumpToBottom {
            didRunScrollAction = true
        }
        #expect(didRunScrollAction == true)
        #expect(controller.followsTail == true)
        #expect(controller.showsJumpToBottom == false)
    }

    @Test("Bottom elastic rubber-band rebound never falsely disengages tail-follow")
    func testBottomRubberBandReboundDoesNotDisengageFollowsTail() {
        var state = TailFollowScrollState()
        // Content 900pt in a 300pt viewport; bottom sits at offsetY == 600.
        let atBottom = TailScrollGeometry(offsetY: 600, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: .zero, to: atBottom, phase: .idle, now: 400.0)
        #expect(state.followsTail == true)
        #expect(state.showsJumpToBottom == false)

        // User drags slightly past bottom into rubber-band overscroll (offsetY == 618, 618 + 300 = 918 > 900).
        state.handlePhaseChange(from: .idle, to: .interacting, now: 400.1)
        let overscrolled = TailScrollGeometry(offsetY: 618, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: atBottom, to: overscrolled, phase: .interacting, now: 400.12)
        #expect(state.followsTail == true)
        #expect(state.showsJumpToBottom == false)

        // Elastic spring rebounds upward (deltaOffsetY = -18) back to resting bottom (distanceFromBottom == 0).
        state.handlePhaseChange(from: .interacting, to: .decelerating, now: 400.16)
        let rebounded = TailScrollGeometry(offsetY: 600, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: overscrolled, to: rebounded, phase: .decelerating, now: 400.20)
        #expect(rebounded.distanceFromBottom == 0)
        #expect(state.followsTail == true)
        #expect(state.shouldAutoScrollOnContentUpdate == true)
        #expect(state.showsJumpToBottom == false)

        // Even a tiny residual spring wobble to 4pt from bottom (<= 12pt) stays pinned.
        let minorWobble = TailScrollGeometry(offsetY: 596, contentHeight: 900, viewportHeight: 300)
        state.handleGeometryChange(from: rebounded, to: minorWobble, phase: .decelerating, now: 400.24)
        #expect(state.followsTail == true)
        #expect(state.showsJumpToBottom == false)
    }

    @Test("Scrolling back down within 32pt threshold re-attaches tail-follow, hides jump button, and fires onReattachedToTail")
    @MainActor
    func testScrollingBackDownWithin32ptReattachesAndFiresCallback() {
        let controller = TailFollowScrollController()
        var reattachCount = 0
        controller.onReattachedToTail = {
            reattachCount += 1
        }

        let bottom = TailScrollGeometry(offsetY: 600, contentHeight: 900, viewportHeight: 300)
        controller.handleGeometryChange(old: .zero, new: bottom, now: 500.0)
        #expect(controller.followsTail == true)

        // Disengage by scrolling up 200pt.
        controller.handlePhaseChange(.interacting, now: 500.1)
        let scrolledUp = TailScrollGeometry(offsetY: 400, contentHeight: 900, viewportHeight: 300)
        controller.handleGeometryChange(old: bottom, new: scrolledUp, now: 500.15)
        #expect(controller.followsTail == false)
        #expect(controller.showsJumpToBottom == true)
        #expect(reattachCount == 0)

        // Scroll back down after cooldown (> 0.45s) to distanceFromBottom == 24pt (<= 32pt).
        let within32pt = TailScrollGeometry(offsetY: 576, contentHeight: 900, viewportHeight: 300)
        #expect(within32pt.distanceFromBottom == 24)
        controller.handleGeometryChange(old: scrolledUp, new: within32pt, now: 500.70)

        #expect(controller.followsTail == true)
        #expect(controller.showsJumpToBottom == false)
        #expect(reattachCount == 1)
    }

    @Test("Phase transition to idle within 32pt after downward deceleration re-attaches tail-follow")
    @MainActor
    func testPhaseTransitionToIdleWithin32ptReattaches() {
        let controller = TailFollowScrollController()
        var reattachCount = 0
        controller.onReattachedToTail = {
            reattachCount += 1
        }

        let bottom = TailScrollGeometry(offsetY: 600, contentHeight: 900, viewportHeight: 300)
        controller.handleGeometryChange(old: .zero, new: bottom, now: 600.0)

        controller.handlePhaseChange(.interacting, now: 600.1)
        let scrolledUp = TailScrollGeometry(offsetY: 450, contentHeight: 900, viewportHeight: 300)
        controller.handleGeometryChange(old: bottom, new: scrolledUp, now: 600.15)
        #expect(controller.followsTail == false)

        // User scrolls downward quickly within cooldown (so geometry change alone doesn't yet re-attach),
        // then finishes decelerating into .idle past cooldown at 24pt from bottom.
        let nearBottom = TailScrollGeometry(offsetY: 576, contentHeight: 900, viewportHeight: 300)
        controller.handlePhaseChange(.decelerating, now: 600.30)
        controller.handleGeometryChange(old: scrolledUp, new: nearBottom, now: 600.35)
        #expect(controller.followsTail == false)
        #expect(reattachCount == 0)

        controller.handlePhaseChange(.idle, now: 600.70)
        #expect(controller.followsTail == true)
        #expect(controller.showsJumpToBottom == false)
        #expect(reattachCount == 1)
    }

    @Test("CachedInlineMarkdownView Equatable ignores closure identity and compares value inputs")
    @MainActor
    func testCachedInlineMarkdownViewEquatableIgnoresClosures() {
        let first = CachedInlineMarkdownView(
            markdown: "### Title\n- [ ] Task A",
            fontSize: 11.5,
            accentColor: .blue,
            isDark: true,
            themePackId: "sheikah",
            rendersChecklists: true,
            onToggleChecklist: { _ in },
            onRequestEdit: {}
        )
        let secondWithDifferentClosures = CachedInlineMarkdownView(
            markdown: "### Title\n- [ ] Task A",
            fontSize: 11.5,
            accentColor: .blue,
            isDark: true,
            themePackId: "sheikah",
            rendersChecklists: true,
            onToggleChecklist: { idx in _ = idx + 1 },
            onRequestEdit: { _ = 42 }
        )
        let differentMarkdown = CachedInlineMarkdownView(
            markdown: "### Title\n- [x] Task A",
            fontSize: 11.5,
            accentColor: .blue,
            isDark: true,
            themePackId: "sheikah",
            rendersChecklists: true,
            onToggleChecklist: { _ in }
        )
        let differentColorScheme = CachedInlineMarkdownView(
            markdown: "### Title\n- [ ] Task A",
            fontSize: 11.5,
            accentColor: .blue,
            isDark: false,
            themePackId: "sheikah",
            rendersChecklists: true,
            onToggleChecklist: { _ in }
        )

        #expect(first == secondWithDifferentClosures)
        #expect(first != differentMarkdown)
        #expect(first != differentColorScheme)
    }

    // MARK: - Mandatory Black-Screen Regression Snapshot Test

    @Test("AIAssistantDrawerView hosted in transparent borderless NSWindow with liquidDrawerBackground renders non-black post-send streaming frame in Dark and Light modes")
    @MainActor
    func testAIAssistantDrawerPostSendNotBlackScreenInDarkAndLightModes() throws {
        let outputDir = URL(fileURLWithPath: "/Users/char/.optimus/tmp/ses_-e5efd5f1933ffe9o2yjnuQ7Dw", isDirectory: true)
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        for isDark in [true, false] {
            let modeLabel = isDark ? "dark" : "light"
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-black-screen-test-\(modeLabel)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let suiteName = TestDefaults.uniqueName("ai_blackscreen_\(modeLabel)")
            let defaults = TestDefaults.make(suiteName)
            defer {
                defaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempDir)
            }

            let storage = ScopedPluginStorage(pluginId: "ai_blackscreen_\(modeLabel)", defaults: defaults)
            let fileStorage = PurahPluginFileStorage(pluginId: "ai_blackscreen_\(modeLabel)", customBaseDirectory: tempDir)
            let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_blackscreen_\(modeLabel)", customStorage: fileStorage)
            let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
            let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
            let store = PurahWorkspaceStore(userDefaults: defaults)
            let state = AIAssistantPluginState(
                storage: storage,
                repository: repo,
                memoryStore: memoryStore,
                transcriptStore: transcriptStore
            )
            state.boundStore = store

            // Ensure emptyWelcomeState on frame 1 (0 messages, not streaming).
            state.sessions[0].messages = []
            state.isStreaming = false

            let drawerSize = CGSize(width: 410, height: 480)
            let drawerShape = UnevenRoundedRectangle(
                topLeadingRadius: 16,
                bottomLeadingRadius: 16,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
            let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))

            let hostedRoot = AIAssistantDrawerView(state: state, store: store)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(width: drawerSize.width, height: drawerSize.height)
                .liquidDrawerBackground(shape: drawerShape, accentColor: Color(hex: AIRolePreset.from(action: .ask).colorHex))
                .environment(\.colorScheme, isDark ? .dark : .light)
                .environment(\.purahContextMenuEnabled, false)

            let hostingView = NSHostingView(rootView: hostedRoot)
            hostingView.frame = NSRect(origin: .zero, size: drawerSize)
            hostingView.appearance = appearance

            // Real borderless transparent NSWindow mirroring AmbientRailWindow.
            let window = NSWindow(
                contentRect: NSRect(x: 80, y: 80, width: drawerSize.width, height: drawerSize.height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.appearance = appearance
            window.contentView = hostingView
            defer { window.orderOut(nil) }

            // Frame 1: Render emptyWelcomeState.
            window.orderBack(nil)
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))

            // Frame 2: Simulate sending a user question + streaming assistant answer with reasoning + 6 lines of Markdown.
            let userMsg = AIChatMessage(
                role: .user,
                content: "How does macOS 15 native scroll geometry tracking prevent auto-scroll fights during streaming?"
            )
            let streamingMarkdown = """
            ### Native Scroll Phase & Geometry Tracking
            - Reads `onScrollGeometryChange` directly from `ScrollView` with **zero** `NSViewRepresentable` overlays.
            - Disengages tail-follow immediately when `ScrollPhase` enters `.interacting` with upward offset delta.
            - Keeps `VStack` exact content height so streaming updates never jump or trigger layout preference loops.
            - Only mutates `showsJumpToBottom` when its boolean value changes, preventing body re-render churn.
            - Re-attaches automatically once you intentionally scroll back to the bottom past cooldown.
            """
            let assistantMsg = AIChatMessage(
                role: .assistant,
                content: streamingMarkdown,
                reasoningContent: "Checking ScrollGeometry offsetY, contentSize, containerSize, and ScrollPhase transitions so upward trackpad scroll cancels programmatic tail-follow cleanly."
            )
            state.sessions[0].messages = [userMsg, assistantMsg]
            state.isStreaming = true
            state.liveStatusText = "Streaming response…"

            hostingView.needsLayout = true
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.16))
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()

            // Capture bitmap of the live window content view.
            let rep = try #require(
                hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds),
                "Failed to allocate bitmapImageRep for \(modeLabel) mode"
            )
            hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

            if let pngData = rep.representation(using: .png, properties: [:]) {
                let pngURL = outputDir.appendingPathComponent("ai_post_send_\(modeLabel).png")
                try? pngData.write(to: pngURL)
            }

            // Measure pixel luminance statistics inside the drawer interior (avoiding outer shadow border).
            let width = rep.pixelsWide
            let height = rep.pixelsHigh
            #expect(width > 100 && height > 100)

            let insetX = max(16, width / 12)
            let insetY = max(16, height / 12)
            var sampledCount = 0
            var nonBlackCount = 0
            var sumLuma: Double = 0
            var sumSqLuma: Double = 0
            var minChannel: Double = 255
            var maxChannel: Double = 0

            for y in stride(from: insetY, to: height - insetY, by: 2) {
                for x in stride(from: insetX, to: width - insetX, by: 2) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let r = Double(color.redComponent) * 255.0
                    let g = Double(color.greenComponent) * 255.0
                    let b = Double(color.blueComponent) * 255.0
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b

                    sampledCount += 1
                    if r > 12 || g > 12 || b > 12 {
                        nonBlackCount += 1
                    }
                    sumLuma += luma
                    sumSqLuma += luma * luma
                    minChannel = min(minChannel, min(r, min(g, b)))
                    maxChannel = max(maxChannel, max(r, max(g, b)))
                }
            }

            #expect(sampledCount > 500)
            let nonBlackRatio = Double(nonBlackCount) / Double(sampledCount)
            let meanLuma = sumLuma / Double(sampledCount)
            let variance = max(0, (sumSqLuma / Double(sampledCount)) - (meanLuma * meanLuma))
            let channelSpread = maxChannel - minChannel

            #expect(
                nonBlackRatio > 0.35,
                "\(modeLabel) mode drawer rendered mostly black (nonBlackRatio=\(nonBlackRatio), meanLuma=\(meanLuma))"
            )
            #expect(
                variance > 5.0,
                "\(modeLabel) mode drawer has flat/black luminance variance (variance=\(variance), meanLuma=\(meanLuma))"
            )
            #expect(
                channelSpread > 30.0,
                "\(modeLabel) mode drawer lacks visible RGB channel spread (spread=\(channelSpread))"
            )
        }
    }

    // MARK: - Connecting… State Core Animation & Leave/Re-Enter Regression Tests

    private static func extractTypeBlock(from source: String, declarationPrefix: String) -> String? {
        guard let startRange = source.range(of: declarationPrefix) else { return nil }
        var depth = 0
        var sawOpenBrace = false
        var idx = startRange.lowerBound
        while idx < source.endIndex {
            let ch = source[idx]
            if ch == "{" {
                depth += 1
                sawOpenBrace = true
            } else if ch == "}" {
                depth -= 1
                if sawOpenBrace && depth == 0 {
                    return String(source[startRange.lowerBound...idx])
                }
            }
            idx = source.index(after: idx)
        }
        return nil
    }

    private static func stripLineComments(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .filter {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("///")
            }
            .joined(separator: "\n")
    }

    @Test("AIShimmerSingleLineView and StreamingCursorPulseView avoid SwiftUI TimelineView, GeometryReader, and repeatForever")
    func testConnectingAnimationViewsStayPureCoreAnimation() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let drawerURL = repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/AIAssistantDrawerView.swift")
        let threadURL = repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/AIAssistantThreadView.swift")

        let drawerSource = try String(contentsOf: drawerURL, encoding: .utf8)
        let threadSource = try String(contentsOf: threadURL, encoding: .utf8)

        let shimmerBlock = try #require(
            Self.extractTypeBlock(from: drawerSource, declarationPrefix: "struct AIShimmerSingleLineView: View"),
            "Could not locate AIShimmerSingleLineView in AIAssistantDrawerView.swift"
        )
        let shimmerCode = Self.stripLineComments(shimmerBlock)
        #expect(!shimmerCode.contains("TimelineView"), "AIShimmerSingleLineView must not use TimelineView")
        #expect(!shimmerCode.contains("GeometryReader"), "AIShimmerSingleLineView must not use GeometryReader")
        #expect(shimmerCode.contains("PurahAIShimmerBarRepresentable"))

        let cursorBlock = try #require(
            Self.extractTypeBlock(from: threadSource, declarationPrefix: "private struct StreamingCursorPulseView: View"),
            "Could not locate StreamingCursorPulseView in AIAssistantThreadView.swift"
        )
        let cursorCode = Self.stripLineComments(cursorBlock)
        #expect(!cursorCode.contains("TimelineView"), "StreamingCursorPulseView must not use TimelineView")
        #expect(!cursorCode.contains(".repeatForever"), "StreamingCursorPulseView must not use .repeatForever")
        #expect(cursorCode.contains("PurahStreamingCursorPulseRepresentable"))
    }

    @Test("TailFollowScrollController tracks scrollable overflow and fires onOverflowBecameAvailable on next tick only when appropriate")
    @MainActor
    func testControllerOverflowTrackingAndCallback() async {
        let controller = TailFollowScrollController()
        var overflowCallbacks = 0
        controller.onOverflowBecameAvailable = {
            overflowCallbacks += 1
        }

        // Zero-height viewport must not mark overflow or schedule callback.
        controller.handleGeometryChange(old: .zero, new: .zero, now: 1.0)
        #expect(controller.hasScrollableOverflow == false)
        #expect(controller.lastDistanceFromBottom == 0)
        try? await Task.sleep(for: .milliseconds(15))
        #expect(overflowCallbacks == 0)

        // Short non-overflowing thread (contentHeight <= viewportHeight + 1).
        let shortGeo = TailScrollGeometry(offsetY: 0, contentHeight: 160, viewportHeight: 300)
        controller.handleGeometryChange(old: .zero, new: shortGeo, now: 1.1)
        #expect(controller.hasScrollableOverflow == false)
        #expect(controller.lastDistanceFromBottom == 0)
        try? await Task.sleep(for: .milliseconds(15))
        #expect(overflowCallbacks == 0)

        // Thread grows into real scrollable overflow while at top (distanceFromBottom == 220 > 2).
        let overflowGeo = TailScrollGeometry(offsetY: 0, contentHeight: 520, viewportHeight: 300)
        controller.handleGeometryChange(old: shortGeo, new: overflowGeo, now: 1.2)
        #expect(controller.hasScrollableOverflow == true)
        #expect(controller.lastDistanceFromBottom == 220)
        #expect(overflowCallbacks == 0, "Callback must fire asynchronously on the next tick")
        try? await Task.sleep(for: .milliseconds(15))
        #expect(overflowCallbacks == 1)

        // When user disengages tail-follow, subsequent overflow transition must not fire callback.
        controller.handleGeometryChange(old: overflowGeo, new: shortGeo, now: 1.3)
        #expect(controller.hasScrollableOverflow == false)
        controller.disengageForManualNavigation()
        controller.handleGeometryChange(old: shortGeo, new: overflowGeo, now: 1.4)
        try? await Task.sleep(for: .milliseconds(15))
        #expect(overflowCallbacks == 1)
    }

    @Test("AIAssistantThreadView.timelineArea and QuickNoteDrawerView.scrollableDocumentContent avoid LazyVStack inside ScrollView")
    func testTimelineAreaAvoidsLazyVStack() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let threadURL = repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/AIAssistantThreadView.swift")
        let threadSource = try String(contentsOf: threadURL, encoding: .utf8)
        let timelineBlock = try #require(
            Self.extractTypeBlock(from: threadSource, declarationPrefix: "private var timelineArea: some View"),
            "Could not locate timelineArea in AIAssistantThreadView.swift"
        )
        let timelineCode = Self.stripLineComments(timelineBlock)
        #expect(
            !timelineCode.contains("LazyVStack"),
            "AIAssistantThreadView.timelineArea must use an eager VStack so .move(edge:) drawer slide-ins never materialize 0 rows"
        )

        let notesURL = repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/QuickNoteDrawerView.swift")
        let notesSource = try String(contentsOf: notesURL, encoding: .utf8)
        let notesScrollBlock = try #require(
            Self.extractTypeBlock(from: notesSource, declarationPrefix: "private var scrollableDocumentContent: some View"),
            "Could not locate scrollableDocumentContent in QuickNoteDrawerView.swift"
        )
        let notesScrollCode = Self.stripLineComments(notesScrollBlock)
        #expect(
            !notesScrollCode.contains("LazyVStack"),
            "QuickNoteDrawerView.scrollableDocumentContent must use an eager VStack"
        )
    }

    @MainActor
    private static func findPrimaryTimelineScrollView(in root: NSView) -> NSScrollView? {
        var candidates: [NSScrollView] = []
        func collect(_ view: NSView) {
            if let scroll = view as? NSScrollView,
               scroll.bounds.width >= 180,
               scroll.bounds.height >= 80 {
                candidates.append(scroll)
            }
            for subview in view.subviews {
                collect(subview)
            }
        }
        collect(root)
        return candidates.max(by: { $0.bounds.height < $1.bounds.height })
    }

    @Test("Leaving and re-entering AIAssistantDrawerView during Connecting… state renders visible middle timeline content in Dark and Light modes")
    @MainActor
    func testAIAssistantDrawerConnectingLeaveAndReenterNotBlackScreenInDarkAndLightModes() throws {

        for isDark in [true, false] {
            let modeLabel = isDark ? "dark" : "light"
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah-connecting-reenter-\(modeLabel)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let suiteName = TestDefaults.uniqueName("ai_connecting_reenter_\(modeLabel)")
            let defaults = TestDefaults.make(suiteName)
            defer {
                defaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: tempDir)
            }

            let storage = ScopedPluginStorage(pluginId: "ai_connecting_\(modeLabel)", defaults: defaults)
            let fileStorage = PurahPluginFileStorage(pluginId: "ai_connecting_\(modeLabel)", customBaseDirectory: tempDir)
            let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_connecting_\(modeLabel)", customStorage: fileStorage)
            let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
            let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
            let store = PurahWorkspaceStore(userDefaults: defaults)
            let state = AIAssistantPluginState(
                storage: storage,
                repository: repo,
                memoryStore: memoryStore,
                transcriptStore: transcriptStore
            )
            state.boundStore = store

            // Mirror the real screenshot: pre-meeting reminder card above the timeline +
            // exact Connecting… state ("ping" user bubble + empty streaming assistant placeholder).
            state.activeRitualBrief = AIRitualBrief(
                id: "pre-meeting-test-\(modeLabel)",
                kind: .preMeetingBrief,
                title: "Design Sync",
                subtitle: "In 8m",
                highlights: [
                    "Review drawer slide-in animation and timeline layout",
                    "Confirm Dark and Light mode contrast tokens"
                ],
                synthesisPrompt: "Prepare a brief for Design Sync.",
                markdownNoteBody: "## Design Sync\n- Review drawer timeline",
                createdAt: Date()
            )
            state.sessions[0].messages = [
                AIChatMessage(role: .user, content: "ping"),
                AIChatMessage(role: .assistant, content: "", reasoningContent: nil)
            ]
            state.isStreaming = true
            state.liveStatusText = "ai.status.connecting".localized

            let mountController = DrawerMountController()
            let drawerSize = CGSize(width: 410, height: 480)
            let drawerShape = UnevenRoundedRectangle(
                topLeadingRadius: 16,
                bottomLeadingRadius: 16,
                bottomTrailingRadius: 0,
                topTrailingRadius: 0,
                style: .continuous
            )
            let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))

            let hostedRoot = ToggleableDrawerHost(
                mountController: mountController,
                state: state,
                store: store,
                drawerSize: drawerSize,
                drawerShape: drawerShape
            )
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.purahContextMenuEnabled, false)

            let hostingView = NSHostingView(rootView: hostedRoot)
            hostingView.frame = NSRect(origin: .zero, size: drawerSize)
            hostingView.appearance = appearance

            let window = NSWindow(
                contentRect: NSRect(x: 120, y: 120, width: drawerSize.width, height: drawerSize.height),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.appearance = appearance
            window.contentView = hostingView
            defer { window.orderOut(nil) }

            // 1. Initial mount in Connecting… state.
            window.orderBack(nil)
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))

            // 2. Leave / collapse drawer with PurahMotionPolicy.drawerExit (.move(edge: .trailing) + .clipped()).
            mountController.collapse()
            for _ in 0..<7 {
                hostingView.needsLayout = true
                hostingView.layoutSubtreeIfNeeded()
                hostingView.displayIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }

            // 3. Re-enter / remount drawer with spring .move(edge: .trailing) slide-in while still Connecting…
            mountController.expand()
            for _ in 0..<12 {
                hostingView.needsLayout = true
                hostingView.layoutSubtreeIfNeeded()
                hostingView.displayIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }

            let rep = try #require(
                hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds),
                "Failed to allocate bitmapImageRep for Connecting… re-entry in \(modeLabel) mode"
            )
            hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

            let width = rep.pixelsWide
            let height = rep.pixelsHigh
            #expect(width > 100 && height > 100)

            // Locate the exact middle timelineArea NSScrollView strictly between the meeting brief card and composer dock.
            let timelineScrollView = try #require(
                Self.findPrimaryTimelineScrollView(in: hostingView),
                "Could not locate middle timelineArea NSScrollView in \(modeLabel) mode"
            )
            let scrollRectInHost = timelineScrollView.convert(timelineScrollView.bounds, to: hostingView)
            #expect(scrollRectInHost.minY > 60, "timelineArea should sit below the ritual brief banner")
            #expect(scrollRectInHost.maxY < drawerSize.height - 30, "timelineArea should sit above the composer dock")
            #expect(scrollRectInHost.height >= 120, "timelineArea should have substantial visible height")

            let scaleX = CGFloat(width) / hostingView.bounds.width
            let scaleY = CGFloat(height) / hostingView.bounds.height
            let flippedMinY = hostingView.isFlipped
                ? scrollRectInHost.minY
                : (hostingView.bounds.height - scrollRectInHost.maxY)
            let flippedMaxY = hostingView.isFlipped
                ? scrollRectInHost.maxY
                : (hostingView.bounds.height - scrollRectInHost.minY)

            let bandMinX = max(8, Int((scrollRectInHost.minX + 8) * scaleX))
            let bandMaxX = min(width - 8, Int((scrollRectInHost.maxX - 8) * scaleX))
            let bandMinY = max(8, Int((flippedMinY + 4) * scaleY))
            let bandMaxY = min(height - 8, Int((flippedMaxY - 4) * scaleY))
            #expect(bandMaxX > bandMinX + 40 && bandMaxY > bandMinY + 60)

            // Sample the empty lower quarter of the short 2-message timeline as the background baseline.
            let baselineMinY = bandMinY + ((bandMaxY - bandMinY) * 3) / 4
            var baselineCount = 0
            var baselineSumR: Double = 0
            var baselineSumG: Double = 0
            var baselineSumB: Double = 0
            var baselineSumLuma: Double = 0
            var baselineSumSqLuma: Double = 0
            for y in stride(from: baselineMinY, to: bandMaxY, by: 2) {
                for x in stride(from: bandMinX, to: bandMaxX, by: 2) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let r = Double(color.redComponent) * 255.0
                    let g = Double(color.greenComponent) * 255.0
                    let b = Double(color.blueComponent) * 255.0
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    baselineCount += 1
                    baselineSumR += r
                    baselineSumG += g
                    baselineSumB += b
                    baselineSumLuma += luma
                    baselineSumSqLuma += luma * luma
                }
            }
            #expect(baselineCount > 100)
            let baseR = baselineSumR / Double(baselineCount)
            let baseG = baselineSumG / Double(baselineCount)
            let baseB = baselineSumB / Double(baselineCount)
            let baseMeanLuma = baselineSumLuma / Double(baselineCount)
            let baselineVariance = max(0, (baselineSumSqLuma / Double(baselineCount)) - (baseMeanLuma * baseMeanLuma))

            // Now analyze the middle timelineArea Y-band strictly between the meeting brief card and composer dock.
            var sampledCount = 0
            var foregroundCount = 0
            var sumLuma: Double = 0
            var sumSqLuma: Double = 0
            var minChannel: Double = 255
            var maxChannel: Double = 0

            for y in stride(from: bandMinY, to: bandMaxY, by: 2) {
                for x in stride(from: bandMinX, to: bandMaxX, by: 2) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let r = Double(color.redComponent) * 255.0
                    let g = Double(color.greenComponent) * 255.0
                    let b = Double(color.blueComponent) * 255.0
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b

                    sampledCount += 1
                    let dr = r - baseR
                    let dg = g - baseG
                    let db = b - baseB
                    let rgbDelta = sqrt(dr * dr + dg * dg + db * db)
                    if rgbDelta > 12.0 {
                        foregroundCount += 1
                    }
                    sumLuma += luma
                    sumSqLuma += luma * luma
                    minChannel = min(minChannel, min(r, min(g, b)))
                    maxChannel = max(maxChannel, max(r, max(g, b)))
                }
            }

            #expect(sampledCount > 500)
            let foregroundRatio = Double(foregroundCount) / Double(sampledCount)
            let meanLuma = sumLuma / Double(sampledCount)
            let variance = max(0, (sumSqLuma / Double(sampledCount)) - (meanLuma * meanLuma))
            let channelSpread = maxChannel - minChannel

            #expect(
                foregroundRatio > 0.03,
                "\(modeLabel) mode middle timelineArea rendered blank after Connecting… leave & re-enter (foregroundRatio=\(foregroundRatio), variance=\(variance), baselineVariance=\(baselineVariance))"
            )
            #expect(
                variance > baselineVariance + 10.0,
                "\(modeLabel) mode middle timelineArea lacks foreground contrast above empty background baseline (variance=\(variance), baselineVariance=\(baselineVariance))"
            )
            #expect(
                channelSpread > 30.0,
                "\(modeLabel) mode middle timelineArea lacks visible RGB channel spread after Connecting… leave & re-enter (spread=\(channelSpread))"
            )
        }
    }

    @Test("Live AIAssistantThreadView with defaultScrollAnchor(.bottom, for: .initialOffset) opens at bottom and keeps 0.0pt drift when user scrolls up mid-stream")
    @MainActor
    func testLiveTimelineDefaultScrollAnchorOpensAtBottomAndZeroDriftOnMidStreamScrollUp() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-live-scroll-anchor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let suiteName = TestDefaults.uniqueName("ai_live_scroll_anchor")
        let defaults = TestDefaults.make(suiteName)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let storage = ScopedPluginStorage(pluginId: "ai_live_scroll_anchor", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_live_scroll_anchor", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_live_scroll_anchor", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        state.boundStore = store

        let paragraph = String(repeating: "Detailed streaming explanation line for scroll anchor verification.\n", count: 8)
        state.sessions[0].messages = [
            AIChatMessage(role: .user, content: "Explain initial scroll anchor behavior."),
            AIChatMessage(role: .assistant, content: "### Overview\n\(paragraph)", resolvedModel: "gpt-4o"),
            AIChatMessage(role: .user, content: "Stream a longer breakdown now."),
            AIChatMessage(role: .assistant, content: "### Streaming Part 1\n\(paragraph)", resolvedModel: "gpt-4o")
        ]
        state.isStreaming = true
        state.liveStatusText = "Streaming…"

        let size = CGSize(width: 394, height: 340)
        let appearance = try #require(NSAppearance(named: .darkAqua))
        let rootView = AIAssistantThreadView(
            role: AIRolePreset.from(action: .ask),
            state: state,
            store: store,
            cardWidth: size.width,
            cardHeight: size.height,
            initialComposerExpanded: false
        )
        .environment(\.colorScheme, .dark)
        .environment(\.purahContextMenuEnabled, false)
        .frame(width: size.width, height: size.height)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = appearance

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: size.width, height: size.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.contentView = hostingView
        defer {
            state.isStreaming = false
            window.orderOut(nil)
        }

        window.orderBack(nil)
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        hostingView.layoutSubtreeIfNeeded()

        let scrollView = try #require(
            Self.findPrimaryTimelineScrollView(in: hostingView),
            "Could not locate timeline NSScrollView"
        )
        let docView = try #require(scrollView.documentView, "Timeline NSScrollView missing documentView")
        let clipView = scrollView.contentView

        let initialViewportHeight = clipView.bounds.height
        let initialDocHeight = docView.bounds.height
        #expect(initialDocHeight > initialViewportHeight + 60, "Seeded 4-message timeline must overflow viewport")

        // 1. Frame-0 initial scroll offset must already be anchored at the bottom (no top-to-bottom jump).
        let maxInitialOffsetY = max(0, initialDocHeight - initialViewportHeight)
        let initialOffsetY = clipView.bounds.origin.y
        let initialDistanceFromBottom: CGFloat = docView.isFlipped
            ? max(0, maxInitialOffsetY - initialOffsetY)
            : max(0, initialOffsetY)
        #expect(
            initialDistanceFromBottom <= 8.0,
            "Timeline with defaultScrollAnchor(.bottom, for: .initialOffset) must open at bottom (distanceFromBottom=\(initialDistanceFromBottom), offsetY=\(initialOffsetY), maxOffsetY=\(maxInitialOffsetY))"
        )

        // 2. Simulate user scrolling upward mid-stream via a real scrollWheel event.
        if let cgScroll = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: 120,
            wheel2: 0,
            wheel3: 0
        ), let nsScroll = NSEvent(cgEvent: cgScroll) {
            scrollView.scrollWheel(with: nsScroll)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            scrollView.scrollWheel(with: nsScroll)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        }

        let scrolledUpOriginY = clipView.bounds.origin.y
        let scrolledUpDistanceFromBottom: CGFloat = docView.isFlipped
            ? max(0, max(0, docView.bounds.height - clipView.bounds.height) - scrolledUpOriginY)
            : max(0, scrolledUpOriginY)
        #expect(
            scrolledUpDistanceFromBottom >= 40.0,
            "Upward scrollWheel event should move viewport away from bottom (got distanceFromBottom=\(scrolledUpDistanceFromBottom))"
        )

        // 3. Append multiple streaming token chunks while user remains scrolled up.
        let heightBeforeStream = docView.bounds.height
        for chunkIdx in 1...8 {
            state.sessions[0].messages[3].content += "\n- Streaming chunk #\(chunkIdx): verifying zero scroll drift while reading earlier turns.\n"
            hostingView.needsLayout = true
            hostingView.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        }
        // Let any throttled 80ms streaming scroll task flush if it were mistakenly scheduled.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.16))
        hostingView.layoutSubtreeIfNeeded()

        let heightAfterStream = docView.bounds.height
        #expect(heightAfterStream > heightBeforeStream + 40, "Streaming chunks must grow timeline document height")

        // 4. Verify 0.0pt drift: visible reading position stays rock-solid while content grows below.
        let finalOriginY = clipView.bounds.origin.y
        let drift = abs(finalOriginY - scrolledUpOriginY)
        #expect(
            drift <= 0.5,
            "Mid-stream user scroll-up drifted by \(drift)pt (from \(scrolledUpOriginY) to \(finalOriginY))"
        )
    }
}

@Observable
@MainActor
private final class DrawerMountController {
    var isExpanded: Bool = true

    func collapse() {
        withAnimation(PurahMotionPolicy.drawerExit) {
            isExpanded = false
        }
    }

    func expand() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
            isExpanded = true
        }
    }
}

private struct ToggleableDrawerHost: View {
    @Bindable var mountController: DrawerMountController
    @Bindable var state: AIAssistantPluginState
    let store: PurahWorkspaceStore
    let drawerSize: CGSize
    let drawerShape: UnevenRoundedRectangle

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.clear
                .frame(width: drawerSize.width, height: drawerSize.height)

            if mountController.isExpanded {
                AIAssistantDrawerView(state: state, store: store)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(width: drawerSize.width, height: drawerSize.height)
                    .liquidDrawerBackground(
                        shape: drawerShape,
                        accentColor: Color(hex: AIRolePreset.from(action: .ask).colorHex)
                    )
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .trailing),
                            removal: .move(edge: .trailing)
                        )
                    )
            }
        }
        .frame(width: drawerSize.width, height: drawerSize.height)
        .clipped()
    }
}
