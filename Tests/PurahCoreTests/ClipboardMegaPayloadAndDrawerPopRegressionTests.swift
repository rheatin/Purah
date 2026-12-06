// Tests/PurahCoreTests/ClipboardMegaPayloadAndDrawerPopRegressionTests.swift
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PurahApp
@testable import PurahCore
@testable import PurahUI

@Suite("Clipboard Mega-Payload & Drawer Pop-Out Regression Tests", .serialized)
@MainActor
struct ClipboardMegaPayloadAndDrawerPopRegressionTests {

    private static func maxSubviewHeight(in view: NSView) -> CGFloat {
        var maxH = view.frame.height
        if let scrollView = view as? NSScrollView, let doc = scrollView.documentView {
            maxH = max(maxH, doc.frame.height)
            maxH = max(maxH, doc.fittingSize.height)
        }
        for sub in view.subviews {
            maxH = max(maxH, maxSubviewHeight(in: sub))
        }
        return maxH
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0
    }

    @Test("Mega-text summary, AI context, formatter check, and addItem stay under 25ms and keep index.json under 256KB")
    func testMegaTextSummaryAIContextFormatterAndSaveLatencyAndIndexSize() throws {
        let (service, cleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanup() }

        // 4,000,000 chars with 100,000 newlines (40 bytes per line)
        let line = "Log line 0123456789abcdef payload entry\n"
        let mega = String(repeating: line, count: 100_000)
        let item = ClipboardItem(type: .text(mega))

        let start = CFAbsoluteTimeGetCurrent()
        let summary = item.type.summary
        let aiLine = AIContextFormatter.clipboardLine(item)
        let actions = ClipboardTextFormatter.availableActions(for: mega)
        service.addItem(item)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        #expect(!summary.isEmpty)
        #expect(!aiLine.isEmpty)
        #expect(actions.isEmpty, "Oversized text must skip formatter actions immediately")

        service.flushPendingSave()

        let stored = try #require(service.history.first)
        #expect(stored.textAssetFileName != nil, "Mega-text must spill to assets/text_<id>.txt")
        #expect(stored.fullTextByteCount == mega.utf8.count)
        #expect(service.fullText(for: stored) == mega, "fullText(for:) must recover 100% of spilled payload")

        let indexURL = service.storageDirectory.appendingPathComponent("metadata/index.json")
        let attrs = try FileManager.default.attributesOfItem(atPath: indexURL.path)
        let indexBytes = (attrs[.size] as? NSNumber)?.intValue ?? 0

        let elapsedMsText = String(format: "%.1f", elapsedMs)
        #expect(
            elapsedMs < 25.0,
            "Mega-text main-actor path took \(elapsedMsText)ms (budget: < 25ms)"
        )
        #expect(
            indexBytes < 256_000,
            "Persisted metadata/index.json bloated to \(indexBytes) bytes (budget: < 256,000 bytes)"
        )
    }

    @Test("Mega-text hover preview aperture and clipboard card stay under 4000pt height and 50ms layout")
    func testMegaTextHoverApertureAndCardLayoutBoundedHeightAndLatency() throws {
        let (service, cleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanup() }

        let suiteName = TestDefaults.uniqueName("mega_text_hover_and_card_layout")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 2,000,000 chars with 50,000 lines (multi-megabyte multiline payload)
        let line = "Log line 0123456789abcdef payload entry\n"
        let mega = String(repeating: line, count: 50_000)
        let megaItem = ClipboardItem(id: "mega-text-item", type: .text(mega))

        // Lightweight one-time warm-up NSHostingView layout pass before starting ContinuousClock
        // so parallel runs never flake on cold-start CoreText / SF Symbol font loading.
        let warmupItem = ClipboardItem(id: "warmup-item", type: .text("Warm-up clip"))
        let warmupApertureHost = NSHostingView(
            rootView: ClipboardHoverApertureView(
                item: warmupItem,
                palette: ThemeManager.shared.palette,
                isPinned: false
            )
        )
        warmupApertureHost.sizingOptions = [.intrinsicContentSize]
        warmupApertureHost.frame = NSRect(x: 0, y: 0, width: 340, height: 220)
        warmupApertureHost.layoutSubtreeIfNeeded()
        _ = warmupApertureHost.fittingSize

        let clock = ContinuousClock()

        // 1. Hover preview aperture layout (mirrors ClipboardHoverPreviewController.presentApertureView)
        let apertureView = ClipboardHoverApertureView(
            item: megaItem,
            palette: ThemeManager.shared.palette,
            isPinned: false
        )
        let apertureHost = NSHostingView(rootView: apertureView)
        apertureHost.sizingOptions = [.intrinsicContentSize]
        apertureHost.frame = NSRect(x: 0, y: 0, width: 340, height: 220)

        let apertureStart = clock.now
        apertureHost.layoutSubtreeIfNeeded()
        let apertureFitting = apertureHost.fittingSize
        let apertureElapsedMs = Self.milliseconds(apertureStart.duration(to: clock.now))
        let apertureMaxInnerH = Self.maxSubviewHeight(in: apertureHost)

        let apertureMsText = String(format: "%.1f", apertureElapsedMs)
        #expect(
            apertureFitting.height <= 4_000.0,
            "Aperture fittingSize.height exploded to \(apertureFitting.height)pt (budget: <= 4000pt)"
        )
        #expect(
            apertureMaxInnerH <= 4_000.0,
            "Aperture inner scroll/layer height exploded to \(apertureMaxInnerH)pt (budget: <= 4000pt)"
        )
        #expect(
            apertureElapsedMs < 50.0,
            "Aperture layout took \(apertureMsText)ms (budget: < 50ms)"
        )

        // 2. Full drawer card layout (mirrors ClipboardFullDrawerView rendering a mega-text card)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: defaults)
        let pluginState = ClipboardPluginState(storage: storage, service: service)

        let pod = try #require(store.pods.first(where: { $0.id == "clipboard" }))
        let context = PurahPluginContext(
            pod: pod,
            edge: .left,
            railWidth: 4,
            slotHeight: 360,
            drawerWidth: 340,
            isExpanded: true,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        // Warm up ClipboardFullDrawerView font/symbol caches with a tiny item before timing the mega payload
        pluginState.items = [warmupItem]
        let warmupDrawerHost = NSHostingView(
            rootView: ClipboardFullDrawerView(state: pluginState, context: context)
                .frame(width: 340, height: 360)
        )
        warmupDrawerHost.frame = NSRect(x: 0, y: 0, width: 340, height: 360)
        warmupDrawerHost.layoutSubtreeIfNeeded()
        _ = warmupDrawerHost.fittingSize

        pluginState.items = [megaItem]
        let drawerView = ClipboardFullDrawerView(state: pluginState, context: context)
            .frame(width: 340, height: 360)
        let drawerHost = NSHostingView(rootView: drawerView)
        drawerHost.frame = NSRect(x: 0, y: 0, width: 340, height: 360)

        let cardStart = clock.now
        drawerHost.layoutSubtreeIfNeeded()
        let cardFitting = drawerHost.fittingSize
        let cardElapsedMs = Self.milliseconds(cardStart.duration(to: clock.now))

        let cardMsText = String(format: "%.1f", cardElapsedMs)
        #expect(
            cardFitting.height <= 4_000.0,
            "ClipboardFullDrawerView fittingSize.height exploded to \(cardFitting.height)pt (budget: <= 4000pt)"
        )
        #expect(
            cardElapsedMs < 50.0,
            "ClipboardFullDrawerView layout took \(cardMsText)ms (budget: < 50ms)"
        )
    }

    @Test("Hover dwell pre-expansion collapses canvas when dwell aborts off the 4pt edge")
    func testAbortedHoverDwellCollapsesPreExpandedCanvas() async throws {
        let suiteName = TestDefaults.uniqueName("aborted_hover_dwell_canvas")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil
        store.edgeTriggerMode = .hoverDwell
        store.edgeTriggerSensitivity = .custom
        store.customInitialDwellMs = 80.0
        store.railBarWidth = 4.0

        let coordinator = ScreenEdgeCoordinator(store: store)
        let monitor = EdgeMouseMonitor(store: store, coordinator: coordinator)
        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        monitor.customTargetVisibleRect = visibleRect

        let layoutItems = store.resolvedPhysicalLayout(for: .left, totalHeight: 900.0)
        let firstItem = try #require(layoutItems.first)
        let targetY = visibleRect.maxY - CGFloat(firstItem.startY + firstItem.spanH / 2.0)

        // 1. Arrive on the 4pt left rail over a pod: pre-expands Left Rail to 580pt and starts 80ms dwell
        let edgePoint = NSPoint(x: 1.0, y: targetY)
        monitor.customCurrentMouseLocation = edgePoint
        monitor.processMouse(point: edgePoint, now: Date(), customVelocity: .zero)
        #expect(store.activeDrawerPodId == nil)
        #expect(coordinator.isCanvasExpanded(for: .left), "Pre-expand runs when hover dwell starts")

        // 2. Cursor drifts just off the 4pt edge before the 80ms dwell fires (without a trailing processMouse)
        monitor.customCurrentMouseLocation = NSPoint(x: 12.0, y: targetY)
        try await Task.sleep(for: .milliseconds(140))
        // Allow initialDwellTask to drain on @MainActor even when parallel test suites contend for MainActor
        for _ in 0..<20 where coordinator.isCanvasExpanded(for: .left) {
            try await Task.sleep(for: .milliseconds(25))
        }

        // Dwell aborted without opening a drawer; Left Rail MUST NOT remain stuck at W=580!
        #expect(store.activeDrawerPodId == nil, "Dwell aborted so no drawer should open")
        #expect(
            !coordinator.isCanvasExpanded(for: .left),
            "Left Rail window remained stuck expanded at W=580 after hover dwell aborted with no drawer"
        )
    }

    @Test("Sliding vertically along rail into empty gap collapses pre-expanded canvas")
    func testSlidingToEmptyRailSpaceCollapsesPreExpandedCanvas() throws {
        let suiteName = TestDefaults.uniqueName("empty_rail_gap_canvas")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil
        store.edgeTriggerMode = .hoverDwell
        store.edgeTriggerSensitivity = .custom
        store.customInitialDwellMs = 200.0
        store.railBarWidth = 4.0

        let coordinator = ScreenEdgeCoordinator(store: store)
        let monitor = EdgeMouseMonitor(store: store, coordinator: coordinator)
        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        monitor.customTargetVisibleRect = visibleRect

        let layoutItems = store.resolvedPhysicalLayout(for: .left, totalHeight: 900.0)
        let firstItem = try #require(layoutItems.first)
        let podMidY = visibleRect.maxY - CGFloat(firstItem.startY + firstItem.spanH / 2.0)

        // 1. Touch pod on left rail -> pre-expands Left Rail to W=580
        let t0 = Date()
        let podPoint = NSPoint(x: 1.0, y: podMidY)
        monitor.customCurrentMouseLocation = podPoint
        monitor.processMouse(point: podPoint, now: t0, customVelocity: .zero)
        #expect(coordinator.isCanvasExpanded(for: .left))

        // 2. Slide vertically on the 4pt bezel to empty top margin (y outside any pod)
        let emptyRailPoint = NSPoint(x: 1.0, y: visibleRect.maxY - 2.0)
        monitor.customCurrentMouseLocation = emptyRailPoint
        monitor.processMouse(point: emptyRailPoint, now: t0.addingTimeInterval(0.03), customVelocity: .zero)

        #expect(store.activeDrawerPodId == nil)
        #expect(
            !coordinator.isCanvasExpanded(for: .left),
            "Left Rail window remained stuck expanded at W=580 after moving into empty rail space"
        )
    }

    @Test("Async Frame-0 to Frame-1 drawer activation survives intermediate mouse move into incoming drawer")
    func testAsyncFrameZeroToFrameOneDrawerActivationSurvivesIntermediateMouseMove() async throws {
        let suiteName = TestDefaults.uniqueName("async_frame0_frame1_drawer_race")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.forcesAsyncFrameSplitForTesting = true
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil
        store.railBarWidth = 4.0

        let coordinator = ScreenEdgeCoordinator(store: store)
        store.onRequestExpandCanvas = { [weak coordinator] edge in
            coordinator?.expandCanvas(for: edge)
        }
        let monitor = EdgeMouseMonitor(store: store, coordinator: coordinator)
        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        monitor.customTargetVisibleRect = visibleRect

        let layoutItems = store.resolvedPhysicalLayout(for: .left, totalHeight: 900.0)
        let firstItem = try #require(layoutItems.first)
        let podMidY = CGFloat(firstItem.startY + firstItem.spanH / 2.0)
        let targetScreenY = visibleRect.maxY - podMidY

        // Frame 0: docked Left Rail activates drawer -> expands canvas to 580pt, sets pendingHoverPodId,
        // defers activeDrawerPodId assignment to DispatchQueue.main.async (Frame 1)
        monitor.activatePodDrawer(
            candidate: firstItem.pod,
            matched: firstItem,
            currentWindowY: podMidY,
            edge: .left
        )
        #expect(store.activeDrawerPodId == nil, "Frame 0 must defer activeDrawerPodId until Frame 1")
        #expect(coordinator.isCanvasExpanded(for: .left), "Frame 0 expands canvas to 580pt")
        #expect(coordinator.isCanvasInteractive(for: .left), "Frame 0 makes canvas interactive")

        // BEFORE DispatchQueue.main.async drains, a mouseMoved arrives at x = 24pt (off the 4pt edge,
        // inside the incoming drawer width)
        let incomingDrawerPoint = NSPoint(x: 24.0, y: targetScreenY)
        monitor.customCurrentMouseLocation = incomingDrawerPoint
        monitor.processMouse(point: incomingDrawerPoint, now: Date(), customVelocity: .zero)

        // Drain DispatchQueue.main.async / RunLoop.main so Frame 1 executes
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }

        #expect(store.activeDrawerPodId != nil, "Frame 1 must complete drawer activation")
        #expect(
            coordinator.isCanvasExpanded(for: .left),
            "Intermediate mouseMoved during Frame 0 prematurely collapsed the 580pt canvas back to 28pt"
        )
        #expect(
            coordinator.isCanvasInteractive(for: .left),
            "Intermediate mouseMoved during Frame 0 prematurely disabled interactivity"
        )
    }

    @Test("Legacy bloated index.json auto-migrates mega-text to assets/ under 256KB with 100% fullText recovery and cleanup")
    func testLegacyBloatedIndexAutoMigratesAndPreservesFullText() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_clipboard_legacy_migration_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metaDir = tempDir.appendingPathComponent("metadata", isDirectory: true)
        try FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        let indexURL = metaDir.appendingPathComponent("index.json")

        // Write a legacy bloated index.json with a 3 MB inline text item (no textAssetFileName/fullTextByteCount)
        // containing multibyte UTF-8 characters to also verify UTF-8 boundary slicing safety.
        let line = "Legacy payload line 🚀 中文测试 0123456789abcdef\n"
        let multiMB = String(repeating: line, count: 60_000)
        let legacyItem = ClipboardItem(id: "legacy-mega-1", type: .text(multiMB))
        let legacyData = try JSONEncoder().encode([legacyItem])
        try legacyData.write(to: indexURL, options: .atomic)
        #expect(legacyData.count > 2_000_000, "Legacy fixture should be multi-MB before migration")

        // Cold-start load triggers self-healing migration + slimmed index.json re-save
        let service = SystemClipboardSyncService(storageDirectory: tempDir)
        service.loadFromDisk()
        service.flushPendingSave()

        let migrated = try #require(service.history.first)
        let assetName = try #require(migrated.textAssetFileName)
        #expect(assetName == "text_legacy-mega-1.txt")
        #expect(migrated.fullTextByteCount == multiMB.utf8.count)
        #expect(migrated.plainTextToCopy.utf8.count <= SystemClipboardSyncService.inlinePreviewByteLimit)

        // index.json must now be slimmed below 256 KB
        let attrs = try FileManager.default.attributesOfItem(atPath: indexURL.path)
        let slimBytes = (attrs[.size] as? NSNumber)?.intValue ?? 0
        #expect(slimBytes < 256_000, "Migrated index.json should be < 256KB, got \(slimBytes) bytes")

        // 100% full text recovery with zero data loss
        #expect(service.fullText(for: migrated) == multiMB)

        // Deleting the item must unlink the spilled text asset file cleanly
        let assetPath = tempDir.appendingPathComponent("assets/\(assetName)").path
        #expect(FileManager.default.fileExists(atPath: assetPath))
        service.deleteItem(id: migrated.id)
        service.flushPendingSave()
        #expect(!FileManager.default.fileExists(atPath: assetPath))
    }

    @Test("Interior 1-char edit past 8KB preserves both distinct spilled clips and deduplicates exact re-copy")
    func testInteriorEditPastInlinePreviewPreservesDistinctClipsAndDeduplicatesRecopy() throws {
        let (service, cleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanup() }

        // 40 KB payload (> 32 KB spill threshold) with a single-character edit at byte offset 25,000
        // (identical 8 KB inline preview prefix AND identical 14,999-byte tail).
        let prefix = String(repeating: "A", count: 25_000)
        let suffix = String(repeating: "Z", count: 14_999)
        let textV1 = prefix + "1" + suffix
        let textV2 = prefix + "2" + suffix
        #expect(textV1.utf8.count == 40_000)
        #expect(textV2.utf8.count == 40_000)
        #expect(textV1.prefix(8_192) == textV2.prefix(8_192))

        // 1. Copy v1 then copy v2 -> BOTH must be stored as distinct clips with distinct fullText
        service.addItem(ClipboardItem(type: .text(textV1)))
        service.addItem(ClipboardItem(type: .text(textV2)))
        service.flushPendingSave()

        #expect(service.history.count == 2, "Interior edit past 8 KB must NOT collide with v1")
        let latestV2 = try #require(service.history.first)
        let storedV1 = try #require(service.history.last)
        #expect(latestV2.textAssetFileName != nil)
        #expect(storedV1.textAssetFileName != nil)
        #expect(latestV2.textAssetFileName != storedV1.textAssetFileName)
        #expect(latestV2.fullTextSHA256 != nil)
        #expect(storedV1.fullTextSHA256 != nil)
        #expect(latestV2.fullTextSHA256 != storedV1.fullTextSHA256)
        #expect(service.fullText(for: latestV2) == textV2)
        #expect(service.fullText(for: storedV1) == textV1)

        // 2. Re-copying v2 deduplicates cleanly without creating a 3rd entry
        service.addItem(ClipboardItem(type: .text(textV2)))
        service.flushPendingSave()
        #expect(service.history.count == 2, "Exact re-copy of v2 must deduplicate without creating a 3rd entry")

        // 3. Re-copying v1 promotes & deduplicates cleanly without creating a 3rd entry
        service.addItem(ClipboardItem(type: .text(textV1)))
        service.flushPendingSave()
        #expect(service.history.count == 2, "Re-copy of v1 must promote & deduplicate without creating a 3rd entry")
        let promotedV1 = try #require(service.history.first)
        #expect(service.fullText(for: promotedV1) == textV1)
    }

    @Test("Stationary Esc / dismissActiveDrawer during Frame 0 collapses canvas immediately and blocks Frame 1 pop-out")
    func testStationaryDismissDuringFrameZeroCollapsesCanvasWithoutFrameOnePopOut() async throws {
        let suiteName = TestDefaults.uniqueName("stationary_esc_frame0_dismiss")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.forcesAsyncFrameSplitForTesting = true
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil
        store.railBarWidth = 4.0

        let coordinator = ScreenEdgeCoordinator(store: store)
        store.onRequestExpandCanvas = { [weak coordinator] edge in
            coordinator?.expandCanvas(for: edge)
            coordinator?.setInteractive(true, for: edge)
        }
        store.onRequestDismissCanvas = { [weak coordinator, weak store] edge in
            guard let store else { return }
            let targetEdges: [MountEdge] = edge.map { [$0] } ?? [.left, .right]
            for targetEdge in targetEdges {
                if !store.hasPinnedItem(on: targetEdge) {
                    coordinator?.setInteractive(false, for: targetEdge)
                    coordinator?.collapseCanvas(for: targetEdge)
                }
            }
        }

        let monitor = EdgeMouseMonitor(store: store, coordinator: coordinator)
        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        monitor.customTargetVisibleRect = visibleRect

        let layoutItems = store.resolvedPhysicalLayout(for: .left, totalHeight: 900.0)
        let firstItem = try #require(layoutItems.first)
        let podMidY = CGFloat(firstItem.startY + firstItem.spanH / 2.0)

        // Frame 0: expand W=580 canvas and defer activeDrawerPodId to DispatchQueue.main.async (Frame 1)
        monitor.activatePodDrawer(
            candidate: firstItem.pod,
            matched: firstItem,
            currentWindowY: podMidY,
            edge: .left
        )
        #expect(store.activeDrawerPodId == nil, "Frame 0 must defer activeDrawerPodId until Frame 1")
        #expect(store.isPendingDrawerActivation(on: .left))
        #expect(coordinator.isCanvasExpanded(for: .left), "Frame 0 expands canvas to W=580")
        #expect(coordinator.isCanvasInteractive(for: .left), "Frame 0 sets canvas interactive")

        // Stationary Esc / dismissActiveDrawer() during Frame 0 (no mouse movement)
        store.dismissActiveDrawer()

        #expect(
            !coordinator.isCanvasExpanded(for: .left),
            "dismissActiveDrawer() during Frame 0 must immediately collapse the W=580 canvas"
        )
        #expect(
            !coordinator.isCanvasInteractive(for: .left),
            "dismissActiveDrawer() during Frame 0 must immediately reset isInteractive == false"
        )
        #expect(store.activeDrawerPodId == nil)
        #expect(!store.isPendingDrawerActivation(on: .left))

        // Drain DispatchQueue.main.async (Frame 1): drawer MUST NOT pop back out
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }

        #expect(store.activeDrawerPodId == nil, "Drawer must NOT pop back out when Frame 1 drains after dismiss")
        #expect(store.activeDrawerItemId == nil)
        #expect(!coordinator.isCanvasExpanded(for: .left), "Canvas must stay collapsed after Frame 1 drains")
        #expect(!coordinator.isCanvasInteractive(for: .left), "Canvas must stay non-interactive after Frame 1 drains")
    }
}
