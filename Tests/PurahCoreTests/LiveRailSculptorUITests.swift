// Tests/PurahCoreTests/LiveRailSculptorUITests.swift
import AppKit
import Observation
import os
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Live Rail Sculptor UI & Snap Tests", .serialized)
@MainActor
struct LiveRailSculptorUITests {
    private func makeIsolatedStore(_ suffix: String) -> PurahWorkspaceStore {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("sculptor_ui_\(suffix)"))
        return PurahWorkspaceStore(userDefaults: defaults)
    }

    private func renderInHost<V: View>(_ view: V, size: CGSize) -> NSHostingView<V> {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        // Drain one main-runloop pass so GeometryReader / preference callbacks settle.
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        hosting.layoutSubtreeIfNeeded()
        return hosting
    }

    @Test("LiveRailSculptorDockView reports measured content height and supports revert & preview across Light/Dark themes")
    func testDockHeightCallbackRevertAndPreviewAcrossThemes() {
        let savedThemeId = ThemeManager.shared.activeThemePackId
        defer { ThemeManager.shared.selectThemePack(id: savedThemeId) }

        let store = makeIsolatedStore("dock_height_revert_preview")
        store.setLiveRailEditingMode(true)
        #expect(store.canRevertSculptSession == false)
        #expect(store.isRehearsingBreathingInSculptor == false)

        // Mutate a pod so session revert becomes available
        if let firstPod = store.pods.first(where: { $0.isEnabled }) {
            store.unmountPod(id: firstPod.id)
        }
        #expect(store.canRevertSculptSession == true)

        // Toggle live preview state
        store.isRehearsingBreathingInSculptor = true
        #expect(store.isRehearsingBreathingInSculptor == true)

        let cases: [(pack: PurahThemePack, scheme: ColorScheme)] = [
            (BuiltInThemePacks.liquidNative, .dark),
            (BuiltInThemePacks.liquidNative, .light),
            (BuiltInThemePacks.daylightPaper, .light)
        ]

        for entry in cases {
            ThemeManager.shared.selectThemePack(id: entry.pack.id)
            var reportedHeights: [CGFloat] = []
            let dock = LiveRailSculptorDockView(store: store) { height in
                reportedHeights.append(height)
            }
            .environment(\.colorScheme, entry.scheme)

            let hosting = renderInHost(dock, size: CGSize(width: 720, height: 140))
            #expect(hosting.fittingSize.height >= 48)
            #expect(
                reportedHeights.contains(where: { $0 >= 48 }),
                "Expected LiveRailSculptorDockView to report measured content height for \(entry.pack.id) (\(entry.scheme))"
            )
        }

        // Revert restores pre-sculpt pod snapshot cleanly
        store.revertSculptSession()
        #expect(store.canRevertSculptSession == false)

        store.isRehearsingBreathingInSculptor = false
        store.setLiveRailEditingMode(false)
    }

    @Test("LiveRailSculptorStripView renders cleanly at 13-inch MBA (780pt) and 16-inch MBP (960pt) across liquidNative and daylightPaper")
    func testStripRendersOnMBAAndMBPHeightsAcrossThemes() {
        let savedThemeId = ThemeManager.shared.activeThemePackId
        defer { ThemeManager.shared.selectThemePack(id: savedThemeId) }

        let store = makeIsolatedStore("strip_mba_mbp_render")
        store.setLiveRailEditingMode(true)

        // Create a shared Major Stack on the left rail to exercise both cluster box and standalone capsule paths
        let leftPods = store.pods.filter { $0.isEnabled && $0.edge == .left }
        if leftPods.count >= 2 {
            store.addPodToMajorGroup(podId: leftPods[1].id, targetPodId: leftPods[0].id)
        }
        // Mark one standalone pod decomposed to exercise live chip preview rendering
        if let rightPod = store.pods.first(where: { $0.isEnabled && $0.edge == .right }) {
            store.togglePodDecomposedInSculptor(podId: rightPod.id)
        }

        let themes: [(pack: PurahThemePack, scheme: ColorScheme)] = [
            (BuiltInThemePacks.liquidNative, .dark),
            (BuiltInThemePacks.liquidNative, .light),
            (BuiltInThemePacks.daylightPaper, .light)
        ]
        let heights: [CGFloat] = [780, 960]

        for theme in themes {
            ThemeManager.shared.selectThemePack(id: theme.pack.id)
            for height in heights {
                for edge in [MountEdge.left, MountEdge.right] {
                    let strip = LiveRailSculptorStripView(
                        edge: edge,
                        store: store,
                        totalHeight: height
                    )
                    .environment(\.colorScheme, theme.scheme)

                    let hosting = renderInHost(strip, size: CGSize(width: 210, height: height))
                    #expect(hosting.bounds.width == 210)
                    #expect(hosting.bounds.height == height)
                }
            }
        }
    }

    @Test("SculptMagneticSnapEngine resolves top edge, bottom edge, neighbor kiss, free placement, and stack suppression accurately")
    func testMagneticSnapEngineZonesAndWYSIWYGMapping() {
        let safeTop = 72.0
        let safeHeight = 900.0
        let safeBottom = safeHeight - 16.0 // 884.0
        let draggedSpan = 120.0
        let lengthRatio = draggedSpan / safeHeight

        let store = makeIsolatedStore("magnetic_snap")
        let templatePod = store.pods.first!
        var neighborPod = templatePod
        neighborPod.edge = .left
        neighborPod.range = NormalizedRange(start: 0.30, length: 0.15)
        let neighborItem = ResolvedPodLayoutItem(
            pod: neighborPod,
            startY: 270.0,
            spanH: 135.0,
            drawerStartY: 270.0,
            drawerSpanH: 135.0,
            majorGroupId: nil
        )
        let neighborCluster = SculptRailCluster(id: "neighbor", groupId: nil, items: [neighborItem])

        // 1. Top Edge Magnetic Snap (within ±14pt of safeTop = 72)
        let topSnap = SculptMagneticSnapEngine.resolve(
            proposedTopY: 82.0,
            spanH: draggedSpan,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: [neighborCluster],
            isStackHovering: false
        )
        #expect(topSnap.kind == SculptSnapKind.topEdge)
        #expect(topSnap.snappedTopY == safeTop)
        #expect(topSnap.snapGuideY == CGFloat(safeTop))
        #expect(SculptMagneticSnapEngine.normalizedStart(for: topSnap, totalNormSpan: lengthRatio, safeHeight: safeHeight) == 0.018)

        // 2. Bottom Edge Magnetic Snap (within ±14pt of safeBottom = 884)
        let bottomSnap = SculptMagneticSnapEngine.resolve(
            proposedTopY: 874.0 - draggedSpan,
            spanH: draggedSpan,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: [neighborCluster],
            isStackHovering: false
        )
        #expect(bottomSnap.kind == SculptSnapKind.bottomEdge)
        #expect(bottomSnap.snappedTopY == safeBottom - draggedSpan)
        #expect(bottomSnap.snapGuideY == CGFloat(safeBottom))
        let persistedBottomStart = SculptMagneticSnapEngine.normalizedStart(
            for: bottomSnap,
            totalNormSpan: lengthRatio,
            safeHeight: safeHeight
        )
        #expect(abs((persistedBottomStart + lengthRatio) - 0.982) < 0.0001)

        // 3. Neighbor Kiss below neighbor (neighbor bottom = 405; even overlapping by 4pt at y = 401 snaps to 413 with guide at 409)
        let kissBelow = SculptMagneticSnapEngine.resolve(
            proposedTopY: 401.0,
            spanH: draggedSpan,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: [neighborCluster],
            isStackHovering: false
        )
        #expect(kissBelow.snappedTopY == 413.0)
        #expect(kissBelow.snapGuideY == 409.0)
        if case .neighborKiss(let clusterId, let guideY) = kissBelow.kind {
            #expect(clusterId == "neighbor")
            #expect(guideY == 409.0)
        } else {
            Issue.record("Expected neighborKiss below neighbor")
        }

        // 4. Free Placement (outside all snap zones -> WYSIWYG start = y / safeHeight)
        let freeSnap = SculptMagneticSnapEngine.resolve(
            proposedTopY: 540.0,
            spanH: draggedSpan,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: [neighborCluster],
            isStackHovering: false
        )
        #expect(freeSnap.kind == SculptSnapKind.free)
        #expect(freeSnap.snapGuideY == nil)
        let freeStart = SculptMagneticSnapEngine.normalizedStart(
            for: freeSnap,
            totalNormSpan: lengthRatio,
            safeHeight: safeHeight
        )
        #expect(abs((freeStart * safeHeight) - 540.0) < 0.01)

        // 5. Stack Hover suppresses magnetic snap guide
        let stackHover = SculptMagneticSnapEngine.resolve(
            proposedTopY: 80.0,
            spanH: draggedSpan,
            safeTop: safeTop,
            safeBottom: safeBottom,
            otherClusters: [neighborCluster],
            isStackHovering: true
        )
        #expect(stackHover.kind == SculptSnapKind.free)
        #expect(stackHover.snapGuideY == nil)
    }

    @Test("SculptorPodContextMenu builds localized entries for standalone and stacked pods")
    func testSculptorPodContextMenuEntries() throws {
        let store = makeIsolatedStore("context_menu_entries")
        let pod = try #require(store.pods.first(where: { $0.isEnabled }))

        let standaloneEntries = SculptorPodContextMenu.entries(
            for: pod,
            edge: pod.edge,
            pageCount: 2,
            isStacked: false,
            store: store
        )
        let standaloneItems = standaloneEntries.compactMap { entry -> PurahDropdownItem? in
            if case .item(let item) = entry { return item }
            return nil
        }
        #expect(standaloneItems.contains(where: { $0.id == "sculpt-fill-space" }))
        #expect(standaloneItems.contains(where: { $0.id == "sculpt-move-opposite-rail" }))
        #expect(standaloneItems.contains(where: { $0.id == "sculpt-move-to-page" && !$0.children.isEmpty }))
        #expect(standaloneItems.contains(where: { $0.id == "sculpt-open-settings" }))
        #expect(standaloneItems.contains(where: { $0.id == "sculpt-unmount" && $0.isDestructive }))

        // Stacked pod menu exposes Unstack / Detach
        let stackedEntries = SculptorPodContextMenu.entries(
            for: pod,
            edge: pod.edge,
            pageCount: 1,
            isStacked: true,
            store: store
        )
        let stackedItems = stackedEntries.compactMap { entry -> PurahDropdownItem? in
            if case .item(let item) = entry { return item }
            return nil
        }
        #expect(stackedItems.contains(where: { $0.id == "sculpt-unstack" }))
        #expect(!stackedItems.contains(where: { $0.id == "sculpt-fill-space" }))
    }

    private func captureBitmap<V: View>(
        of hosting: NSHostingView<V>,
        in window: NSWindow,
        appearance: NSAppearance
    ) throws -> NSBitmapImageRep {
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        return rep
    }

    private func differingPixelCount(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Int {
        let width = min(lhs.pixelsWide, rhs.pixelsWide)
        let height = min(lhs.pixelsHigh, rhs.pixelsHigh)
        guard width > 0, height > 0 else { return 0 }
        let stepX = max(1, width / 60)
        let stepY = max(1, height / 150)
        var diffCount = 0
        for y in stride(from: 0, to: height, by: stepY) {
            for x in stride(from: 0, to: width, by: stepX) {
                guard let c1 = lhs.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let c2 = rhs.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                let delta = abs(c1.redComponent - c2.redComponent)
                    + abs(c1.greenComponent - c2.greenComponent)
                    + abs(c1.blueComponent - c2.blueComponent)
                    + abs(c1.alphaComponent - c2.alphaComponent)
                if delta > 0.06 {
                    diffCount += 1
                }
            }
        }
        return diffCount
    }

    @Test("Sculpt Mode live edits register @Observable dependencies on warm cache hits and visually update LiveRailSculptorStripView before exiting Sculpt Mode")
    func testSculptModeWarmCacheObservationAndLiveNSWindowRenderUpdates() throws {
        let store = makeIsolatedStore("sculpt_live_update_regression")
        let railHeight = 900.0
        store.overriddenScreenHeight = CGFloat(railHeight)
        store.setLiveRailEditingMode(true)
        #expect(store.isLiveRailEditingMode == true)

        // Ensure we have distinct clusters on the right rail to resize and reorder
        let initialLayout = store.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        let initialClusters = RailSpatialEngine.groupAdjacentClusters(from: initialLayout)
        #expect(initialClusters.count >= 2)
        let firstCluster = try #require(initialClusters.first)
        let lastCluster = try #require(initialClusters.last)
        let resizeAnchorId = try #require(firstCluster.items.first?.pod.id)
        let reorderTargetId = try #require(lastCluster.items.first?.pod.id)
        #expect(resizeAnchorId != reorderTargetId)

        // Part A: Warm cache hit MUST still register @Observable dependencies via withObservationTracking
        // 1. Pre-warm layoutCache before tracking
        _ = store.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        _ = store.paginatedPods(for: .right, totalHeight: railHeight)
        _ = store.isBreathingActive(for: .right, totalHeight: railHeight)

        let resizeNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        } onChange: {
            resizeNotified.withLock { $0 = true }
        }
        let initialFirstSpan = firstCluster.items.count >= 2 ? firstCluster.items[0].drawerSpanH : firstCluster.items[0].spanH
        store.sculptResizeCluster(
            anchorPodId: resizeAnchorId,
            desiredVisualSpan: initialFirstSpan + 90.0,
            totalHeight: railHeight
        )
        #expect(
            resizeNotified.withLock { $0 },
            "Warm-cache resolvedPhysicalLayout must still notify observers when sculptResizeCluster mutates pods"
        )

        // 2. Re-warm cache and verify reorderCluster notifies warm-cache resolvedPhysicalLayout & paginatedPods
        _ = store.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        _ = store.paginatedPods(for: .right, totalHeight: railHeight)
        let reorderLayoutNotified = OSAllocatedUnfairLock(initialState: false)
        let reorderPagesNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        } onChange: {
            reorderLayoutNotified.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.paginatedPods(for: .right, totalHeight: railHeight)
        } onChange: {
            reorderPagesNotified.withLock { $0 = true }
        }
        store.reorderCluster(
            anchorPodId: resizeAnchorId,
            beforeOrAfterTargetPodId: reorderTargetId,
            placeAfter: true
        )
        #expect(
            reorderLayoutNotified.withLock { $0 },
            "Warm-cache resolvedPhysicalLayout must notify observers when reorderCluster mutates pods"
        )
        #expect(
            reorderPagesNotified.withLock { $0 },
            "Warm-cache paginatedPods must notify observers when reorderCluster mutates pods"
        )

        // 3. Re-warm cache and verify updatePodRange notifies warm-cache resolvedPhysicalLayout
        _ = store.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        let rangeNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        } onChange: {
            rangeNotified.withLock { $0 = true }
        }
        let targetPod = try #require(store.pods.first(where: { $0.id == resizeAnchorId }))
        store.updatePodRange(
            id: resizeAnchorId,
            newRange: NormalizedRange(
                start: max(0.02, targetPod.range.start - 0.04),
                length: targetPod.range.length
            )
        )
        #expect(
            rangeNotified.withLock { $0 },
            "Warm-cache resolvedPhysicalLayout must notify observers when updatePodRange mutates pods"
        )

        // Part B: Real NSWindow + NSHostingView live visual update while remaining in Sculpt Mode
        let renderStore = makeIsolatedStore("sculpt_live_window_render")
        renderStore.overriddenScreenHeight = CGFloat(railHeight)
        renderStore.setLiveRailEditingMode(true)
        #expect(renderStore.isLiveRailEditingMode == true)

        // Deliberately pre-warm layoutCache before mounting AmbientRailStripView
        // (matching the exact failure mode where a host/parent call warmed layoutCache first)
        let preWarmLayout = renderStore.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        _ = renderStore.paginatedPods(for: .right, totalHeight: railHeight)
        let preWarmClusters = RailSpatialEngine.groupAdjacentClusters(from: preWarmLayout)
        #expect(preWarmClusters.count >= 2)
        let liveFirstAnchor = try #require(preWarmClusters.first?.items.first?.pod.id)
        let liveLastAnchor = try #require(preWarmClusters.last?.items.first?.pod.id)
        let liveFirstSpanBefore = preWarmClusters[0].items.count >= 2
            ? preWarmClusters[0].items[0].drawerSpanH
            : preWarmClusters[0].items[0].spanH

        let size = NSSize(width: 240, height: railHeight)
        let appearance = try #require(NSAppearance(named: .darkAqua))
        let rootView = AmbientRailStripView(edge: .right, store: renderStore)
            .environment(\.colorScheme, .dark)
            .environment(\.purahContextMenuEnabled, false)
            .frame(width: size.width, height: size.height)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.contentView = hosting
        defer { window.close() }

        // Frame 1: Initial Sculpt Mode render
        let frame1 = try captureBitmap(of: hosting, in: window, appearance: appearance)

        // Edit 1: Resize cluster while remaining in Sculpt Mode
        renderStore.sculptResizeCluster(
            anchorPodId: liveFirstAnchor,
            desiredVisualSpan: liveFirstSpanBefore + 110.0,
            totalHeight: railHeight
        )
        #expect(renderStore.isLiveRailEditingMode == true)
        let layoutAfterResize = renderStore.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        let firstItemAfterResize = try #require(layoutAfterResize.first(where: { $0.pod.id == liveFirstAnchor }))
        let liveFirstSpanAfter = firstItemAfterResize.isSharedMajorSubBar
            ? firstItemAfterResize.drawerSpanH
            : firstItemAfterResize.spanH
        #expect(
            abs(liveFirstSpanAfter - liveFirstSpanBefore) > 20.0,
            "Expected sculptResizeCluster to noticeably resize cluster span"
        )

        let frame2 = try captureBitmap(of: hosting, in: window, appearance: appearance)
        let resizePixelDiff = differingPixelCount(frame1, frame2)
        #expect(
            resizePixelDiff > 40,
            "Expected LiveRailSculptorStripView pixels to update live on sculptResizeCluster while still in Sculpt Mode (diff=\(resizePixelDiff))"
        )

        // Edit 2: Reorder cluster while STILL remaining in Sculpt Mode
        renderStore.reorderCluster(
            anchorPodId: liveFirstAnchor,
            beforeOrAfterTargetPodId: liveLastAnchor,
            placeAfter: true
        )
        #expect(renderStore.isLiveRailEditingMode == true)
        let layoutAfterReorder = renderStore.resolvedPhysicalLayout(for: .right, totalHeight: railHeight)
        let clustersAfterReorder = RailSpatialEngine.groupAdjacentClusters(from: layoutAfterReorder)
        #expect(clustersAfterReorder.last?.items.contains(where: { $0.pod.id == liveFirstAnchor }) == true)

        let frame3 = try captureBitmap(of: hosting, in: window, appearance: appearance)
        let reorderPixelDiff = differingPixelCount(frame2, frame3)
        #expect(
            reorderPixelDiff > 40,
            "Expected LiveRailSculptorStripView pixels to update live on reorderCluster while still in Sculpt Mode (diff=\(reorderPixelDiff))"
        )
    }
}
