// Tests/PurahCoreTests/LiveRailSculptorUITests.swift
import AppKit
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
}
