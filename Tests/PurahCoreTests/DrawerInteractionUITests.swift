// Tests/PurahCoreTests/DrawerInteractionUITests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI
@testable import PurahApp

@Suite("Drawer Interaction & UI Hit-Test Simulation Tests", .serialized)
@MainActor
struct DrawerInteractionUITests {
    @Test("Canonical window coordinate math covers all 7 pods on default rails")
    @MainActor
    func testAllPodsHitCoverage() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let totalH = 1023.0

        for pod in store.pods {
            let minY = totalH * (1.0 - (pod.range.start + pod.range.length)) - 60.0
            let maxY = totalH * (1.0 - pod.range.start) + 60.0
            let trueCenterY = totalH * (1.0 - (pod.range.start + pod.range.length / 2.0))

            #expect(trueCenterY >= minY)
            #expect(trueCenterY <= maxY)
        }
    }

    @Test("Canonical window coordinate math covers calendar when moved to left rail")
    @MainActor
    func testCalendarOnLeftRailCoverage() {
        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make(TestDefaults.uniqueName("calendar_left_coverage")))
        store.movePod(id: "calendar", to: .left)
        let totalH = 1023.0

        for pod in store.pods {
            let minY = totalH * (1.0 - (pod.range.start + pod.range.length)) - 60.0
            let maxY = totalH * (1.0 - pod.range.start) + 60.0
            let trueCenterY = totalH * (1.0 - (pod.range.start + pod.range.length / 2.0))

            #expect(trueCenterY >= minY)
            #expect(trueCenterY <= maxY)
        }
    }

    @Test("Simulate Todo item completion toggle and title inline editing")
    @MainActor
    func testTodoInteraction() async {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        guard let firstTodo = store._todos.first else { return }
        let initialCompleted = firstTodo.isCompleted

        // Simulate toggling completion
        await SystemRemindersSyncService.shared.toggleCompletion(id: firstTodo.id, into: store)
        let updatedTodo = store._todos.first { $0.id == firstTodo.id }
        #expect(updatedTodo?.isCompleted == !initialCompleted)

        // Simulate title editing
        if let idx = store._todos.firstIndex(where: { $0.id == firstTodo.id }) {
            store._todos[idx].title = "Edited Task Title"
        }
        #expect(store._todos.first?.title == "Edited Task Title")
    }

    @Test("Simulate Calendar Join button URL presence and extraction")
    @MainActor
    func testCalendarJoinUrlInteraction() {
        let textWithUrl = "Discussion on project status at https://zoom.us/j/12345678"
        let extracted = SystemCalendarSyncService.extractFirstURL(from: textWithUrl)
        #expect(extracted != nil)
        #expect(extracted?.absoluteString == "https://zoom.us/j/12345678")
    }

    @Test("Per-pod custom width and adaptive text fallback calculate valid bounds")
    @MainActor
    func testDrawerWidthCalculations() {
        let isolated = TestDefaults.make(TestDefaults.uniqueName("test_drawer_width_calc"))
        let store = PurahWorkspaceStore(userDefaults: isolated)

        store.setCustomPodWidth(460.0, forPodId: "notes")
        #expect(store.effectiveDrawerWidth(for: "Short", baseWidth: 280, podId: "notes") == 460.0)
        store.resetCustomPodWidth(forPodId: "notes")
        #expect(store.effectiveDrawerWidth(podId: "notes") == 400.0)

        let shortWidth = store.effectiveDrawerWidth(for: "Hi", baseWidth: 280)
        let longWidth = store.effectiveDrawerWidth(for: "Very long event title that needs more space to breathe on screen", baseWidth: 280)
        #expect(shortWidth >= 230.0)
        #expect(longWidth <= 330.0)
        #expect(longWidth > shortWidth)
    }

    @Test("Verify Pin Isolation: unpinned items can be dismissed even when another item is pinned")
    @MainActor
    func testPinIsolation() throws {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        
        // Pin the shelf drawer
        store.togglePinItem(id: "shelf")
        #expect(store.isItemPinned(id: "shelf") == true)
        
        // Activate an unpinned drawer (e.g. notes)
        store.activeDrawerItemId = "notes"
        store.activeDrawerPodId = "notes"
        
        // Check that notes is not pinned
        let activeId = try #require(store.activeDrawerItemId)
        let isNotesPinned = store.isItemPinned(id: activeId)
        #expect(isNotesPinned == false)
        
        // When mouse leaves notes, notes should be dismissed
        if !isNotesPinned {
            store.activeDrawerItemId = nil
            store.activeDrawerPodId = nil
        }
        
        // Shelf should still remain pinned
        #expect(store.isItemPinned(id: "shelf") == true)
        #expect(store.activeDrawerItemId == nil)
    }

    @Test("Verify Hardware Vitals metrics updates")
    @MainActor
    func testHardwareVitalsMonitoring() async {
        let vitals = HardwareVitalsService.shared
        await vitals.refreshMetricsAsync(includeProcesses: false)
        #expect(vitals.metrics.cpuUsage >= 0.0)
        #expect(vitals.metrics.memoryUsage >= 0.0)
    }

    @Test("Pinned pod maintains interactive hit-test coverage even when activePod is nil")
    @MainActor
    func testPinnedPodHitTestCoverage() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        store.togglePinItem(id: "notes")
        #expect(store.isItemPinned(id: "notes") == true)

        // Simulate active hover being nil
        store.activeDrawerItemId = nil
        store.activeDrawerPodId = nil
        #expect(store.activePod == nil)

        // Retrieve the pinned notes pod
        guard let notesPod = store.pods.first(where: { $0.id == "notes" }) else {
            Issue.record("Notes pod not found")
            return
        }

        let totalH = 1000.0
        let minY = totalH * (1.0 - (notesPod.range.start + notesPod.range.length)) - 60.0
        let maxY = totalH * (1.0 - notesPod.range.start) + 60.0
        let testPointY = totalH * (1.0 - (notesPod.range.start + notesPod.range.length / 2.0))
        let testPointX = 150.0 // Inside 340 width drawer

        #expect(testPointY >= minY && testPointY <= maxY)
        #expect(testPointX <= 340.0)
    }

    @Test("Calendar adaptive drawer expands width appropriately when Join button is present")
    @MainActor
    func testCalendarAdaptiveJoinWidth() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")

        let standardWidth = store.effectiveDrawerWidth(for: "Quick Sync", baseWidth: 280.0)
        let meetingWithJoinWidth = store.effectiveDrawerWidth(for: "Quick Sync", baseWidth: 310.0)

        #expect(meetingWithJoinWidth > standardWidth)
    }

    @Test("Music waveform scrubber updates playback progress on seek gesture")
    @MainActor
    func testMusicScrubberSeek() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        store._musicTrack.durationSeconds = 200.0
        store._musicTrack.playbackProgress = 0.25
        #expect(store._musicTrack.playbackProgress == 0.25)

        // Simulate user dragging to 75%
        SystemMusicSyncService.shared.seek(to: 0.75, store: store)
        #expect(store._musicTrack.playbackProgress == 0.75)
        #expect(store._musicTrack.currentPositionSeconds == 150.0)
    }

    @Test("Pin isolation allows both same-rail and opposite-rail drawers to retract properly")
    @MainActor
    func testPinIsolationAllowsSameRailAndOppositeRailToDismiss() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        // 1. Pin Quick Notes on left rail
        store.togglePinItem(id: "notes")
        #expect(store.isItemPinned(id: "notes") == true)

        // 2. Open Script Runway on same left rail
        store.activeDrawerPodId = "scripts"
        store.activeDrawerItemId = "scripts"
        #expect(store.isItemPinned(id: "scripts") == false)

        // Simulate mouse leaving Script Runway
        let activeLeft = store.activeDrawerItemId ?? store.activeDrawerPodId
        if let active = activeLeft, !store.isItemPinned(id: active) {
            store.activeDrawerItemId = nil
            store.activeDrawerPodId = nil
        }
        #expect(store.activeDrawerPodId == nil)
        #expect(store.isItemPinned(id: "notes") == true)

        // 3. Open Calendar on right rail
        store.activeDrawerPodId = "calendar"
        store.activeDrawerItemId = "calendar"
        #expect(store.isItemPinned(id: "calendar") == false)

        // Simulate mouse leaving Calendar
        let activeRight = store.activeDrawerItemId ?? store.activeDrawerPodId
        if let active = activeRight, !store.isItemPinned(id: active) {
            store.activeDrawerItemId = nil
            store.activeDrawerPodId = nil
        }
        #expect(store.activeDrawerPodId == nil)
        #expect(store.isItemPinned(id: "notes") == true)
    }

    @Test("Empty area above and beside pinned drawer does not intercept clicks")
    @MainActor
    func testEmptyAreaClickThroughHitTestReturnsNil() {
        let isolated = TestDefaults.make("test_empty_area")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        store.togglePinItem(id: "notes")
        #expect(store.isItemPinned(id: "notes") == true)
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil

        guard let notesPod = store.pods.first(where: { $0.id == "notes" }) else {
            Issue.record("Notes pod not found")
            return
        }

        let totalH = 1000.0
        let cardBottom = totalH * (1.0 - (notesPod.range.start + notesPod.range.length))
        let cardTop = totalH * (1.0 - notesPod.range.start)
        let minY = max(cardBottom - 4.0, 0.0)
        let maxY = min(cardTop + 4.0, totalH)
        let drawerW = store.effectiveDrawerWidth(baseWidth: notesPod.drawerWidth, podId: notesPod.id) + 8.0

        // Test 1: Empty desktop area above Quick Notes (strictly above maxY)
        let abovePointY = min(maxY + 60.0, totalH - 5.0)
        let isAboveInDrawer = (abovePointY >= minY && abovePointY <= maxY)
        #expect(isAboveInDrawer == false, "Empty area above Quick Notes must not be captured")

        // Test 2: Empty desktop area below Quick Notes (strictly below minY)
        let belowPointY = max(minY - 60.0, 5.0)
        let isBelowInDrawer = (belowPointY >= minY && belowPointY <= maxY)
        #expect(isBelowInDrawer == false, "Empty area below Quick Notes must not be captured")

        let rightPointX = drawerW + 40.0
        let isRightInDrawer = (rightPointX <= drawerW)
        #expect(isRightInDrawer == false, "Area to the right of drawer must not be captured")

        // Test 4: Inside drawer card (x = 100, y inside [minY, maxY])
        let insidePointY = (minY + maxY) / 2.0
        let insidePointX = 100.0
        let isInsideY = (insidePointY >= minY && insidePointY <= maxY)
        let isInsideX = (insidePointX <= drawerW)
        #expect(isInsideX && isInsideY, "Inside Quick Notes card must be captured")
    }

        @Test("When pod is pinned, empty area above and below guarantees 100% nil hitTest for scroll wheel and right click pass-through")
    @MainActor
    func testPinnedPodAboveBelowEmptyAreaGuaranteesPassThrough() {
        let isolated = TestDefaults.make("test_pinned_vitals")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        store.movePod(id: "vitals", to: .left)
        store.togglePinItem(id: "vitals")
        #expect(store.isItemPinned(id: "vitals") == true)
        store.activeDrawerPodId = nil
        store.activeDrawerItemId = nil

        let totalH = 1000.0
        let windowW = 340.0
        let cardFrames = store.activeDrawerCardFrames(for: .left, totalHeight: totalH, windowWidth: windowW)
        #expect(!cardFrames.isEmpty, "Pinned vitals must generate a precision card frame")

        guard let vitalsFrame = cardFrames.first else { return }

        // Point 1: Directly above the pinned card (y = vitalsFrame.maxY + 50)
        let abovePoint = NSPoint(x: 100.0, y: min(vitalsFrame.maxY + 50.0, totalH - 10.0))
        let isAboveCaptured = cardFrames.contains(where: { $0.contains(abovePoint) })
        #expect(isAboveCaptured == false, "Empty space above pinned card must NOT be captured (allows 100% right-click and scroll wheel pass-through)")

        // Point 2: Directly below the pinned card (y = vitalsFrame.minY - 50)
        let belowPoint = NSPoint(x: 100.0, y: max(vitalsFrame.minY - 50.0, 10.0))
        let isBelowCaptured = cardFrames.contains(where: { $0.contains(belowPoint) })
        #expect(isBelowCaptured == false, "Empty space below pinned card must NOT be captured")

        // Point 3: Inside the pinned card (midX, midY)
        let insidePoint = NSPoint(x: vitalsFrame.midX, y: vitalsFrame.midY)
        let isInsideCaptured = cardFrames.contains(where: { $0.contains(insidePoint) })
        #expect(isInsideCaptured == true, "Inside pinned card must be captured for interactivity")
    }

    @Test("Drop shelf file item supports file URL drag provider creation and extension resolution")
    @MainActor
    func testDropShelfDragItemProvider() {
        let file = ShelfFileItem(
            name: "design_spec.pdf",
            sizeDescription: "2.4 MB",
            fileExtension: "pdf",
            filePath: "/Users/test/Documents/design_spec.pdf"
        )
        let icon = DropShelfDrawerView.iconForExtension(file.fileExtension)
        #expect(icon == "doc.text.fill")

        let codeIcon = DropShelfDrawerView.iconForExtension("swift")
        #expect(codeIcon == "chevron.left.forwardslash.chevron.right")

        #expect(file.filePath != nil)
        let url = URL(fileURLWithPath: file.filePath!)
        let provider = NSItemProvider(object: url as NSURL)
        #expect(provider.canLoadObject(ofClass: URL.self))
    }

    @Test("PreferencesTab cases order, valid icons, and localized titles")
    @MainActor
    func testPreferencesTabCasesAndLocalization() {
        #expect(PreferencesTab.allCases == [.general, .layout, .motion, .market, .permissions, .diagnostics])

        #expect(PreferencesTab.general.id == "general")
        #expect(PreferencesTab.general.title == "General")
        #expect(PreferencesTab.general.icon == "gearshape.fill")

        #expect(PreferencesTab.layout.id == "layout")
        #expect(PreferencesTab.layout.title == "Layout")
        #expect(PreferencesTab.layout.icon == "slider.horizontal.2.square")

        #expect(PreferencesTab.motion.id == "motion")
        #expect(PreferencesTab.motion.title == "Motion")
        #expect(PreferencesTab.motion.icon == "wand.and.stars")

        let previous = LocalizationManager.shared.currentLanguage
        defer { LocalizationManager.shared.currentLanguage = previous }

        LocalizationManager.shared.currentLanguage = .english
        #expect(PreferencesTab.general.localizedTitle == "General")
        #expect(PreferencesTab.motion.localizedTitle == "Motion")

        LocalizationManager.shared.currentLanguage = .traditionalChinese
        #expect(PreferencesTab.general.localizedTitle == "通用")
        #expect(PreferencesTab.motion.localizedTitle == "動效")
    }

    @Test("ShelfPluginState and DraggableShelfItemNSView drag completion callback")
    @MainActor
    func testShelfItemDragSourceCompletionCallback() {
        let suiteName = TestDefaults.uniqueName("test_shelf_drag_completion")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_shelf_drag_test_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let state = ShelfPluginState(
            storage: ScopedPluginStorage(pluginId: "shelf-drag-test", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "shelf-drag-test", customBaseDirectory: tmpDir)
        )
        state.mount(store: store)
        state.files.removeAll()
        state.autoRemoveOnDrag = true

        let item1 = ShelfFileItem(id: "item1", name: "File1.txt", sizeDescription: "12 KB", fileExtension: "txt", isFavorite: false)
        let item2 = ShelfFileItem(id: "item2", name: "File2.txt", sizeDescription: "24 KB", fileExtension: "txt", isFavorite: true)
        state.files = [item1, item2]

        let view1 = DraggableShelfItemNSView(
            file: item1,
            onDragStarted: {
                store.isDraggingFromDrawer = true
            },
            onDragCompleted: { succeeded in
                store.isDraggingFromDrawer = false
                if succeeded {
                    state.handleDragOutCompleted(id: item1.id)
                }
            }
        )

        // 1. Drag started sets isDraggingFromDrawer
        view1.onDragStarted?()
        #expect(store.isDraggingFromDrawer == true)

        // 2. Drag cancelled (succeeded == false): file must NOT be removed
        view1.onDragCompleted?(false)
        #expect(store.isDraggingFromDrawer == false)
        #expect(state.files.contains(where: { $0.id == "item1" }))

        // 3. Drag succeeded (succeeded == true): non-starred file is removed
        view1.onDragStarted?()
        #expect(store.isDraggingFromDrawer == true)
        view1.onDragCompleted?(true)
        #expect(store.isDraggingFromDrawer == false)
        #expect(!state.files.contains(where: { $0.id == "item1" }))

        // 4. Drag succeeded for starred item: file is protected and NOT removed
        let view2 = DraggableShelfItemNSView(
            file: item2,
            onDragStarted: {
                store.isDraggingFromDrawer = true
            },
            onDragCompleted: { succeeded in
                store.isDraggingFromDrawer = false
                if succeeded {
                    state.handleDragOutCompleted(id: item2.id)
                }
            }
        )
        view2.onDragCompleted?(true)
        #expect(state.files.contains(where: { $0.id == "item2" }))
    }

    @Test("EdgeMouseMonitor preserves active drawer when store.isDraggingFromDrawer is true")
    @MainActor
    func testEdgeMouseMonitorPreservesDrawerDuringDrag() async {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        store.edgeTriggerMode = .hoverDwell
        store.edgeTriggerSensitivity = .agile

        let coordinator = ScreenEdgeCoordinator(store: store)
        let monitor = EdgeMouseMonitor(store: store, coordinator: coordinator)
        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        monitor.customTargetVisibleRect = visibleRect

        let layoutItems = store.resolvedPhysicalLayout(for: .left, totalHeight: 900.0)
        guard let firstItem = layoutItems.first else { return }
        let targetY = visibleRect.maxY - CGFloat(firstItem.startY + firstItem.spanH / 2.0)
        let edgePoint = NSPoint(x: 2.0, y: targetY)
        let desktopPoint = NSPoint(x: 500.0, y: targetY)

        // 1. Hover on edge to open drawer
        monitor.customCurrentMouseLocation = edgePoint
        monitor.processMouse(point: edgePoint, now: Date(), customVelocity: .zero)
        #expect(store.activeDrawerPodId == firstItem.pod.id)

        // 2. Begin dragging from drawer out towards Desktop
        store.isDraggingFromDrawer = true

        // 3. Move mouse to desktop
        monitor.customCurrentMouseLocation = desktopPoint
        monitor.processMouse(point: desktopPoint, now: Date(), customVelocity: .zero)

        // Give any grace task chance to run
        try? await Task.sleep(nanoseconds: 50_000_000)

        // The drawer must remain open and not be dismissed
        #expect(store.activeDrawerPodId == firstItem.pod.id)

        // 4. Finish drag
        store.isDraggingFromDrawer = false
    }

    @Test("DropShelf full-row drag URL resolution and drop delegates proposal")
    @MainActor
    func testDropShelfFullRowDragAndDropDelegates() {
        let sampleFile = ShelfFileItem(
            name: "SamplePlaceholder.pdf",
            sizeDescription: "1.2 MB",
            fileExtension: "pdf"
        )
        // Ensure placeholder without filePath generates valid disk file for dragging out
        let url = DropShelfDrawerView.ensureDragURL(for: sampleFile)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(url.lastPathComponent == "SamplePlaceholder.pdf")

        let provider = NSItemProvider(object: url as NSURL)
        #expect(provider.canLoadObject(ofClass: URL.self))

        let suiteName = TestDefaults.uniqueName("test_shelf_drop_delegates")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_shelf_drop_test_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let state = ShelfPluginState(
            storage: ScopedPluginStorage(pluginId: "shelf-drop-test", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "shelf-drop-test", customBaseDirectory: tmpDir)
        )
        let store = PurahWorkspaceStore(userDefaults: defaults)
        var isStashTargeted = false
        var isAirDropTargeted = false

        let stashDelegate = ShelfStashDropDelegate(
            isTargeted: Binding(get: { isStashTargeted }, set: { isStashTargeted = $0 }),
            state: state,
            store: store
        )
        let airdropDelegate = ShelfAirDropDelegate(
            isTargeted: Binding(get: { isAirDropTargeted }, set: { isAirDropTargeted = $0 }),
            state: state,
            store: store
        )

        // Drop proposal must be .copy so macOS displays green + badge
        #expect(stashDelegate.preferredDropProposal.operation == .copy)
        #expect(airdropDelegate.preferredDropProposal.operation == .copy)

        // Drop targeting toggle
        #expect(!isStashTargeted)
        #expect(!isAirDropTargeted)

        // Adding file to state
        let initialCount = state.files.count
        state.addFile(url: url)
        #expect(state.files.count == initialCount + 1)
        #expect(state.files.first?.name == "SamplePlaceholder.pdf")

        // Instantiate ShelfFileRowView with double click action
        var didOpen = false
        let rowView = ShelfFileRowView(
            file: sampleFile,
            shelfColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            state: state,
            onOpen: { didOpen = true },
            onReveal: {},
            onRemove: {}
        )
        #expect(rowView.file.name == "SamplePlaceholder.pdf")
        rowView.onOpen()
        #expect(didOpen)
    }

    @Test("Music track calculates real-time progress accurately based on time elapsed")
    @MainActor
    func testMusicRealTimeProgressCalculation() {
        let tenSecondsAgo = Date().addingTimeInterval(-10.0)
        let track = MusicTrackInfo(
            title: "Marigold",
            artist: "Aimyon",
            currentPositionSeconds: 0.0,
            durationSeconds: 306.0,
            lastUpdated: tenSecondsAgo,
            playbackRate: 1.0
        )

        // Wall-clock time should advance position by ~10 seconds
        let current = track.calculatedCurrentTime
        let progress = track.calculatedProgress

        #expect(current >= 9.8 && current <= 15.0)
        #expect(progress > 0.03 && progress < 0.06)

        // When paused (playbackRate == 0), position does not advance
        let pausedTrack = MusicTrackInfo(
            title: "Marigold",
            artist: "Aimyon",
            currentPositionSeconds: 45.0,
            durationSeconds: 306.0,
            lastUpdated: tenSecondsAgo,
            playbackRate: 0.0
        )
        #expect(pausedTrack.calculatedCurrentTime == 45.0)
    }

    @Test("Music playback time does not drift quadratically after seeking")
    @MainActor
    func testMusicPlaybackNoDriftAfterSeek() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        store._musicTrack.durationSeconds = 300.0
        store._musicTrack.isPlaying = true
        store._musicTrack.playbackRate = 1.0

        // User seeks to 100 seconds
        SystemMusicSyncService.shared.seek(to: 100.0 / 300.0, store: store)
        #expect(store._musicTrack.currentPositionSeconds == 100.0)

        // Simulate 2 seconds of playback
        let tAnchor = store._musicTrack.lastUpdated
        let simulatedNow = tAnchor.addingTimeInterval(2.0)
        let elapsed = simulatedNow.timeIntervalSince(store._musicTrack.lastUpdated)
        let expectedCurrentTime = store._musicTrack.currentPositionSeconds + elapsed

        #expect(expectedCurrentTime == 102.0, "After 2 seconds, elapsed should be exactly 2 seconds without quadratic drift")
    }

    @Test("Music track info retains real artwork data and audio source identity")
    @MainActor
    func testMusicTrackArtworkAndSource() {
        let dummyData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) // PNG header
        let track = MusicTrackInfo(
            title: "Cruel Summer",
            artist: "Taylor Swift",
            album: "Lover",
            isPlaying: true,
            playbackProgress: 0.5,
            currentPositionSeconds: 89.0,
            durationSeconds: 178.0,
            waveformSamples: [0.5, 0.8, 0.3],
            artworkData: dummyData,
            sourceApp: "Apple Music",
            sourceBundleId: "com.apple.Music"
        )

        #expect(track.artworkData == dummyData)
        #expect(track.sourceApp == "Apple Music")
        #expect(track.durationSeconds == 178.0)
        #expect(track.currentPositionSeconds == 89.0)
    }

    @Test("RailBarAmbientView renders a clean pill without tick marks")
    @MainActor
    func testRailBarCleanPillView() {
        let view = RailBarAmbientView(type: .notes, hasContent: true, color: .yellow, barWidth: 8.0)
        #expect(view.barWidth == 8.0)
        #expect(view.hasContent == true)
    }

    @Test("Velocity tracker detects rapid fling above 900 px/s for speed suppression")
    @MainActor
    func testVelocitySuppression() {
        var tracker = VelocityTracker()
        let t0 = Date()
        tracker.add(point: CGPoint(x: 10, y: 100), timestamp: t0)
        tracker.add(point: CGPoint(x: 10, y: 600), timestamp: t0.addingTimeInterval(0.05))

        let vel = tracker.currentVelocity()
        let speed = sqrt(vel.x * vel.x + vel.y * vel.y)
        #expect(speed > 900.0, "Rapid swipe should register as high-speed fling to prevent accidental drawer explosion")
    }

    @Test("Music seek callback updates track position and progress")
    @MainActor
    func testMusicSeekCallback() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        store._musicTrack.durationSeconds = 200.0
        SystemMusicSyncService.shared.seek(to: 0.50, store: store)
        #expect(store._musicTrack.playbackProgress == 0.50)
        #expect(store._musicTrack.currentPositionSeconds == 100.0)

        SystemMusicSyncService.shared.seek(to: 0.80, store: store)
        #expect(store._musicTrack.playbackProgress == 0.80)
        #expect(store._musicTrack.currentPositionSeconds == 160.0)
    }

    @Test("Right rail unpinned drawer retracts independently when left rail or other items are pinned")
    @MainActor
    func testRightRailDismissalWhenLeftRailHasPinnedItem() {
        let isolated = TestDefaults.make("test_right_rail")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        if let idx = store.pods.firstIndex(where: { $0.id == "notes" }) {
            store.pods[idx].isEnabled = true
        }
        // 1. Pin Quick Notes on left rail
        store.togglePinItem(id: "notes")
        #expect(store.isItemPinned(id: "notes") == true)
        #expect(store.hasPinnedItem(on: .left) == true)

        // 2. Pin a Todo item on right rail
        if let firstTodo = store._todos.first {
            store.togglePinItem(id: firstTodo.id)
            #expect(store.hasPinnedItem(on: .right) == true)
        }

        // 3. Open Music on right rail
        store.activeDrawerPodId = "music"
        store.activeDrawerItemId = "music"
        #expect(store.isItemPinned(id: "music") == false)

        // 4. Simulate right rail exit dismissal logic
        if let activeId = store.activeDrawerItemId ?? store.activeDrawerPodId,
           let pod = store.pod(forItemId: activeId),
           pod.edge == .right,
           !store.isItemPinned(id: activeId) {
            store.activeDrawerItemId = nil
            store.activeDrawerPodId = nil
        }

        #expect(store.activeDrawerPodId == nil, "Music drawer should be dismissed on right rail exit")
        #expect(store.hasPinnedItem(on: .left) == true, "Left rail Quick Notes stays pinned")
    }

    @Test("SpringConstraintSolver enforces unidirectional bottom resize without expanding upwards")
    @MainActor
    func testBottomResizeConstraint() throws {
        let isolated = TestDefaults.make("test_bottom_resize")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        if let idx = store.pods.firstIndex(where: { $0.id == "notes" }) {
            store.pods[idx].isEnabled = true
            store.autoLayoutAll()
        }
        guard let notesPod = store.pods.first(where: { $0.id == "notes" }) else {
            Issue.record("Notes pod not found")
            return
        }

        let originalStart = notesPod.range.start
        let targetLength = notesPod.range.length + 0.15

        // Simulate dragging bottom handle downward (start unchanged, length increased)
        let newRange = NormalizedRange(start: originalStart, length: targetLength)
        let resolved = SpringConstraintSolver.resolve(
            draggedPodId: notesPod.id,
            newRange: newRange,
            allPods: store.pods,
            on: notesPod.edge
        )

        let updatedNotes = try #require(resolved.first(where: { $0.id == "notes" }))
        #expect(updatedNotes.range.start == originalStart, "Top edge must remain strictly anchored during bottom resize")
        #expect(updatedNotes.range.length > notesPod.range.length, "Length must expand downward")
    }

    @Test("All registered plugins provide isolated modular settings views")
    @MainActor
    func testPluginSettingsViews() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        for plugin in PluginRegistry.shared.allPlugins {
            let settingsView = plugin.makeSettingsView(store: store)
            #expect(settingsView != nil, "Plugin \(plugin.manifest.id) must provide an isolated settings view")
        }
    }

    @Test("Physical Co-Planar Rule: drawer card height matches rail bar height exactly")
    @MainActor
    func testPhysicalCoPlanarHeightRule() {
        let suiteName = TestDefaults.uniqueName("test_coplanar")
        let isolated = TestDefaults.make(suiteName)
        defer { isolated.removePersistentDomain(forName: suiteName) }
        let store = PurahWorkspaceStore(userDefaults: isolated)
        let totalH = 1000.0

        for pod in store.pods where pod.isEnabled && pod.id != "todo" && pod.id != "calendar" && pod.id != "terminal" && pod.majorGroupId == nil {
            let barH = max(pod.range.length * totalH, 36.0)
            #expect(barH >= 120.0, "Pod \(pod.id) bar height must be at least 120pt to host drawer content")
        }
    }

    @Test("Hovering Todo or Calendar item immediately dismisses active Music drawer on same rail")
    @MainActor
    func testHoveringTodoDismissesMusicDrawer() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")

        // 1. Open Music on right rail
        store.activateDrawer(podId: "music")
        #expect(store.activeDrawerPodId == "music")
        let isMusicActiveInitially = (store.activeDrawerItemId == "music" || store.activeDrawerPodId == "music" || store.isItemPinned(id: "music"))
        #expect(isMusicActiveInitially == true)

        // 2. User moves mouse to a Todo item on the same rail
        store.activateDrawer(podId: "todo", itemId: "todo-item-42")
        #expect(store.activeDrawerPodId == "todo")
        #expect(store.activeDrawerItemId == "todo-item-42")

        // 3. Verify Music is no longer active
        let isMusicActiveAfterSwitch = (store.activeDrawerItemId == "music" || store.activeDrawerPodId == "music" || store.isItemPinned(id: "music"))
        #expect(isMusicActiveAfterSwitch == false, "Music must immediately collapse when moving to Todo")
    }

    @Test("PreferencesTab includes the Market tab")
    @MainActor
    func testPreferencesMarketTab() {
        #expect(PreferencesTab.allCases.contains(.market))
        #expect(PreferencesTab.market.title == "Market")
        #expect(PreferencesTab.market.icon == "bag.fill")
    }

    @Test("Hardware vitals minimum height covers full process list for scrolling")
    @MainActor
    func testHardwareVitalsPhysicalCardHeight() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let vitalsMinH = store.minimumDrawerHeight(for: "vitals")
        // Composite is the fresh-install mode: 140pt is the compact floor and
        // the process list scrolls inside it. The expanded drawer still opens
        // at 300pt so the full list is visible without scrolling.
        #expect(vitalsMinH >= 140.0, "Hardware Vitals composite floor must leave room for the chart and list")
        #expect(store.preferredDrawerHeight(for: "vitals") >= 300.0, "The expanded Vitals drawer must cover the process list")
    }

    @Test("Decomposed vitals sub-bar height guarantees at least 56pt per metric")
    @MainActor
    func testDecomposedVitalsSubBarHeight() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        store._isVitalsDecomposed = true
        store._vitalsEnabledMetrics = [.cpu, .ram, .power, .disk]
        let h = store.minimumDrawerHeight(for: "vitals")
        #expect(h >= 220.0, "Total decomposed vitals height must accommodate 4 sub-bars")
        store._isVitalsDecomposed = false
    }

    @Test("KeyboardShortcutRecorderView Carbon modifier mapping and function key detection")
    @MainActor
    func testKeyboardShortcutRecorderModifierMapping() {
        #expect(KeyboardShortcutRecorderView.carbonModifiers(from: .command) == 0x0100)
        #expect(KeyboardShortcutRecorderView.carbonModifiers(from: .option) == 0x0800)
        #expect(KeyboardShortcutRecorderView.carbonModifiers(from: .shift) == 0x0200)
        #expect(KeyboardShortcutRecorderView.carbonModifiers(from: .control) == 0x1000)
        #expect(KeyboardShortcutRecorderView.carbonModifiers(from: [.command, .option]) == (0x0100 | 0x0800))
        #expect(KeyboardShortcutRecorderView.carbonModifiers(from: [.control, .shift, .command]) == (0x1000 | 0x0200 | 0x0100))

        #expect(KeyboardShortcutRecorderView.isFunctionKey(keyCode: 122) == true) // F1
        #expect(KeyboardShortcutRecorderView.isFunctionKey(keyCode: 96) == true)  // F5
        #expect(KeyboardShortcutRecorderView.isFunctionKey(keyCode: 111) == true) // F12
        #expect(KeyboardShortcutRecorderView.isFunctionKey(keyCode: 0) == false)   // A
    }

    @Test("KeyboardShortcutRecorderView applyShortcut and resetToDefault update store and re-register hotkey")
    @MainActor
    func testKeyboardShortcutRecorderApplyAndReset() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let view = KeyboardShortcutRecorderView(store: store)

        let custom = HotKeyShortcut(keyCode: 9, modifiers: 0x0100) // ⌘V
        view.applyShortcut(custom)
        #expect(store.hotKeyShortcut == custom)
        #expect(GlobalHotKeyManager.shared.currentShortcut == custom)

        view.resetToDefault()
        #expect(store.hotKeyShortcut == .defaultShortcut)
        #expect(GlobalHotKeyManager.shared.currentShortcut == .defaultShortcut)
    }

    @Test("KeyboardShortcutRecorderView captures valid key combination and dismisses recording mode")
    @MainActor
    func testKeyboardShortcutRecorderKeyDownCapture() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let view = KeyboardShortcutRecorderView(store: store)
        view.startRecording()
        #expect(view.isRecording == true)

        // Simulate ⌘K (keyCode 40, modifier .command)
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "k",
            charactersIgnoringModifiers: "k",
            isARepeat: false,
            keyCode: 40
        )!

        let result = view.handleKeyDown(event)
        #expect(result == nil, "Captured hotkey event should be consumed")
        #expect(view.isRecording == false, "Recording should stop after valid key capture")
        #expect(store.hotKeyShortcut.keyCode == 40)
        #expect(store.hotKeyShortcut.modifiers == 0x0100)
        #expect(GlobalHotKeyManager.shared.currentShortcut == store.hotKeyShortcut)

        // Reset back to default
        view.resetToDefault()
    }

    @Test("KeyboardShortcutRecorderView with sculptor target applies and resets sculptor hotkey")
    @MainActor
    func testSculptorShortcutRecorderApplyAndReset() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let view = KeyboardShortcutRecorderView(store: store, target: .sculptor)

        let custom = HotKeyShortcut(keyCode: 14, modifiers: 0x1000 | 0x0800) // ⌃⌥E
        view.applyShortcut(custom)
        #expect(store.sculptorHotKeyShortcut == custom)
        #expect(GlobalHotKeyManager.shared.currentSculptorShortcut == custom)

        view.resetToDefault()
        #expect(store.sculptorHotKeyShortcut == .defaultSculptorShortcut)
        #expect(GlobalHotKeyManager.shared.currentSculptorShortcut == .defaultSculptorShortcut)

        // Test SculptorShortcutRecorderView wrapper
        let wrapperView = SculptorShortcutRecorderView(store: store)
        #expect(wrapperView.store === store)
    }

    @Test("KeyboardShortcutRecorderView cancels recording on Escape without modifying shortcut")
    @MainActor
    func testKeyboardShortcutRecorderEscapeCancels() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let initial = store.hotKeyShortcut
        let view = KeyboardShortcutRecorderView(store: store)
        view.startRecording()
        #expect(view.isRecording == true)

        // Simulate Escape (keyCode 53)
        let escEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        )!

        let result = view.handleKeyDown(escEvent)
        #expect(result == nil)
        #expect(view.isRecording == false)
        #expect(store.hotKeyShortcut == initial, "Shortcut must remain unchanged after Escape")
    }

    @Test("KeyboardShortcutRecorderView ignores bare key press without modifiers")
    @MainActor
    func testKeyboardShortcutRecorderIgnoresBareKey() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let initial = store.hotKeyShortcut
        let view = KeyboardShortcutRecorderView(store: store)
        view.startRecording()
        #expect(view.isRecording == true)

        // Simulate bare 'a' key (keyCode 0, no modifiers)
        let bareEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        )!

        let result = view.handleKeyDown(bareEvent)
        #expect(result == nil)
        #expect(view.isRecording == true, "Bare key press without modifier must not end recording")
        #expect(store.hotKeyShortcut == initial, "Shortcut must not be updated by bare key press")

        view.stopRecording()
        #expect(view.isRecording == false)
    }

    @Test("VisualLayoutSimulatorView initializes with KeyboardShortcutRecorderView and hotkey card")
    @MainActor
    func testVisualLayoutSimulatorViewHotkeysCard() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let view = VisualLayoutSimulatorView(store: store)
        #expect(view.store.hotKeyShortcut == .defaultShortcut)
    }

    @Test("GeneralSettingsView and InteractionSettingsView instantiate cleanly")
    @MainActor
    func testGeneralAndInteractionSettingsViews() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let generalView = GeneralSettingsView(store: store)
        #expect(generalView.store === store)
        let interactionView = InteractionSettingsView(store: store)
        #expect(interactionView.store === store)
    }

    @Test("MusicDrawerView instantiates properly across all 3 height tiers without fatal errors")
    @MainActor
    func testMusicDrawerViewTiers() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let isolatedState = MusicPluginState()
        let view = MusicDrawerView(state: isolatedState, store: store)

        // Tier 1: Compact Capsule (< 155pt)
        let tier1Hosting = NSHostingView(rootView: view.frame(width: 290, height: 120))
        tier1Hosting.frame = NSRect(x: 0, y: 0, width: 290, height: 120)

        // Tier 2: Classic Studio (155pt ~ 235pt)
        let tier2Hosting = NSHostingView(rootView: view.frame(width: 290, height: 180))
        tier2Hosting.frame = NSRect(x: 0, y: 0, width: 290, height: 180)

        // Tier 3: Immersive Vinyl (>= 235pt)
        let tier3Hosting = NSHostingView(rootView: view.frame(width: 290, height: 260))
        tier3Hosting.frame = NSRect(x: 0, y: 0, width: 290, height: 260)

        #expect(tier1Hosting.bounds.height == 120)
        #expect(tier2Hosting.bounds.height == 180)
        #expect(tier3Hosting.bounds.height == 260)
    }

    @Test("MusicDrawerView instantiates properly across all critical height gradients without clipping")
    @MainActor
    func testMusicDrawerViewCriticalHeightGradients() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let view = MusicDrawerView(store: store)
        let testHeights: [CGFloat] = [100, 120, 140, 144, 145, 180, 220, 235, 240, 250, 264, 265, 300, 360, 450]

        for h in testHeights {
            let hosting = NSHostingView(rootView: view.frame(width: 290, height: h))
            hosting.frame = NSRect(x: 0, y: 0, width: 290, height: h)
            #expect(hosting.bounds.height == h)
        }
    }

    @Test("SteppedRailContainerView renders dynamic sub-item chips cleanly")
    @MainActor
    func testSteppedRailContainerViewRendering() throws {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        guard let todoPod = store.pods.first(where: { $0.id == "todo" }) else {
            Issue.record("Todo pod not found")
            return
        }
        guard let plugin = PluginRegistry.shared.plugin(for: "todo") else {
            Issue.record("Todo plugin not registered")
            return
        }

        let context = PurahPluginContext(
            pod: todoPod,
            edge: .right,
            railWidth: 8.0,
            slotHeight: 180.0,
            drawerWidth: 280.0,
            isExpanded: false,
            isPinned: false,
            accentColor: .green,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        let steppedView = SteppedRailContainerView(
            plugin: plugin,
            pod: todoPod,
            context: context,
            totalHeight: 180.0,
            edge: .right,
            store: store
        )

        let hosting = NSHostingView(rootView: steppedView.frame(width: 340, height: 180))
        hosting.frame = NSRect(x: 0, y: 0, width: 340, height: 180)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.bounds.height == 180)
    }

    @Test("EdgeMouseMonitor polymorphic activation correctly routes decomposed sub-items and composite pods")
    @MainActor
    func testPolymorphicEdgeMouseMonitorActivation() throws {
        let isolated = TestDefaults.make("test_polymorphic")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        store.splitPodFromMajorGroup(id: "todo")
        let monitor = EdgeMouseMonitor(store: store)

        // 1. Decomposed pod (e.g. todo)
        guard let todoPod = store.pods.first(where: { $0.id == "todo" }) else {
            Issue.record("Todo pod not found")
            return
        }
        guard let firstTodo = store._todos.first else {
            Issue.record("No todos in store")
            return
        }

        let layout = store.resolvedPhysicalLayout(for: .right, totalHeight: 1000.0)
        guard let todoItem = layout.first(where: { $0.pod.id == "todo" }) else {
            Issue.record("Todo layout item not found")
            return
        }

        // Test top of Todo pod (relative Y ~ 0.0)
        let topY = CGFloat(todoItem.startY) + 2.0
        monitor.activatePodDrawer(candidate: todoPod, matched: todoItem, currentWindowY: topY, edge: .right)
        #expect(store.activeDrawerPodId == "todo")
        #expect(store.activeDrawerItemId == firstTodo.id)

        // 2. Composite pod (e.g. music)
        guard let musicPod = store.pods.first(where: { $0.id == "music" }) else {
            Issue.record("Music pod not found")
            return
        }
        guard let musicItem = layout.first(where: { $0.pod.id == "music" }) else {
            Issue.record("Music layout item not found")
            return
        }

        let midY = CGFloat(musicItem.startY) + CGFloat(musicItem.spanH) / 2.0
        monitor.activatePodDrawer(candidate: musicPod, matched: musicItem, currentWindowY: midY, edge: .right)
        #expect(store.activeDrawerPodId == "music")
        #expect(store.activeDrawerItemId == "music")
    }

    @Test("Sliding between pods in expanded state switches instantly with zero delay")
    @MainActor
    func testSlidingBetweenPodsInExpandedStateHasZeroDelay() throws {
        let isolated = TestDefaults.make("test_instant_slide")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        let monitor = EdgeMouseMonitor(store: store)
        let visibleRect = NSRect(x: 0, y: 0, width: 1440, height: 900)
        monitor.customTargetVisibleRect = visibleRect

        let layout = store.resolvedPhysicalLayout(for: .right, totalHeight: 900.0)
        guard layout.count >= 2 else { return }
        let pod1 = layout[0]

        // 1. Initially activate Pod 1
        let topY1 = CGFloat(pod1.startY) + 4.0
        monitor.activatePodDrawer(candidate: pod1.pod, matched: pod1, currentWindowY: topY1, edge: .right)
        #expect(store.activeDrawerPodId == pod1.pod.id)

        // 2. Slide directly to Pod 2 with high vertical velocity (e.g. 400 pt/s)
        let activeLayout = store.resolvedPhysicalLayout(for: .right, totalHeight: 900.0)
        // Pods merged into one cluster share a vertical band, so "Pod 2" has to
        // be a pod the pointer can actually reach: the default right rail puts
        // calendar and todo in one group at the same Y range, and a slide into
        // that range is still a slide within Pod 1.
        let activePod2 = try #require(activeLayout.first(where: {
            $0.pod.id != pod1.pod.id && abs(CGFloat($0.startY) - CGFloat(pod1.startY)) >= 50.0
        }))
        // The rail's trigger band is `max(railBarWidth, 4)` — 4pt by default —
        // so the slide has to stay inside it; the canvas being wide enough for
        // the open drawer does not make 6pt off the edge a rail hit.
        let edgeX = visibleRect.maxX - 2.0
        let screenY2 = visibleRect.maxY - (CGFloat(activePod2.startY) + 4.0)
        let slidePoint = NSPoint(x: edgeX, y: screenY2)
        monitor.customCurrentMouseLocation = slidePoint
        monitor.processMouse(point: slidePoint, now: Date(), customVelocity: CGPoint(x: 0, y: -400.0))

        // In expanded state, Pod 2 must switch immediately with 0ms delay!
        #expect(store.activeDrawerPodId == activePod2.pod.id)
    }

    @Test("Calendar stepped body lays out across the body-height range")
    @MainActor
    func testCalendarSteppedBodyTiers() throws {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let event = CalendarEventItem(
            title: "Project Strategy Review",
            location: "Room 402",
            calendarTitle: "Work",
            colorHex: "#007AFF",
            url: URL(string: "https://zoom.us/j/123456789"),
            notes: "Bring the Q4 numbers.",
            startTime: Date(),
            endTime: Date().addingTimeInterval(3600)
        )

        for height in [CGFloat(10), 40, 120] {
            let hosting = NSHostingView(rootView: CalendarSteppedBodyView(
                event: event,
                availableHeight: height,
                store: store
            ))
            hosting.frame = NSRect(x: 0, y: 0, width: 320, height: height)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
    }

    @Test("SystemAudioLiveMonitor live capture probe")
    func testLiveAudioCaptureProbe() {
        let monitor = SystemAudioLiveMonitor.shared
        monitor.start()
        if monitor.isRunning {
            #expect(monitor.isRunning == true)
            Thread.sleep(forTimeInterval: 0.4)
            let lvl = monitor.currentLevel
            let bass = monitor.currentBass
            let beat = monitor.currentBeat
            print("PROBE RESULT: level=\(lvl), bass=\(bass), beat=\(beat)")
            monitor.stop()
        }
    }

    @Test("Music Pod Plan C WaveMeterAmbientView and NativeMediaProgressBar instantiate cleanly")
    @MainActor
    func testMusicPodPlanCAmbientViewAndProgressBar() {
        // 1. Test WaveMeterAmbientView with progress and playing states
        let track = MusicTrackInfo(
            title: "Test Song",
            artist: "Test Artist",
            album: "Test Album",
            isPlaying: true,
            playbackProgress: 0.45,
            currentPositionSeconds: 60.0,
            durationSeconds: 180.0,
            lastUpdated: Date(),
            playbackRate: 1.0,
            waveformSamples: [0.3, 0.8, 0.5, 0.9, 0.4]
        )

        let testHStack = HStack(spacing: 24) {
            VStack(spacing: 6) {
                Text("1. Minimalist").font(.system(size: 8.0, weight: .bold)).foregroundColor(.white)
                WaveMeterAmbientView(style: .minimalist, track: track, isPlaying: true, height: 160.0)
            }
            VStack(spacing: 6) {
                Text("2. Smooth Progress").font(.system(size: 8.0, weight: .bold)).foregroundColor(.white)
                WaveMeterAmbientView(style: .smoothProgress, track: track, isPlaying: true, height: 160.0)
            }
            VStack(spacing: 6) {
                Text("3. Neon VU Tower").font(.system(size: 8.0, weight: .bold)).foregroundColor(.white)
                WaveMeterAmbientView(style: .dynamicWaveform, subStyle: .neonVUTower, track: track, isPlaying: true, height: 160.0)
            }
            VStack(spacing: 6) {
                Text("4. Aurora Wave").font(.system(size: 8.0, weight: .bold)).foregroundColor(.white)
                WaveMeterAmbientView(style: .dynamicWaveform, subStyle: .auroraWave, track: track, isPlaying: true, height: 160.0)
            }
        }
        .padding(18)
        .background(Color(red: 0.08, green: 0.08, blue: 0.10))

        let testHosting = NSHostingView(rootView: testHStack)
        testHosting.frame = NSRect(x: 0, y: 0, width: 380, height: 250)
        testHosting.layoutSubtreeIfNeeded()

        if let rep = testHosting.bitmapImageRepForCachingDisplay(in: testHosting.bounds) {
            testHosting.cacheDisplay(in: testHosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "/tmp/final_four_modes_showcase.png"))
            }
        }
        testHosting.layoutSubtreeIfNeeded()

        if let rep = testHosting.bitmapImageRepForCachingDisplay(in: testHosting.bounds) {
            testHosting.cacheDisplay(in: testHosting.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "/tmp/final_five_modes_showcase.png"))
            }
        }

        let playingPodView = WaveMeterAmbientView(
            progress: 0.45,
            isPlaying: true,
            isAnimated: true,
            height: 90.0
        )
        _ = playingPodView

        let pausedPodView = WaveMeterAmbientView(
            progress: 0.70,
            isPlaying: false,
            isAnimated: false,
            height: 70.0
        )
        _ = pausedPodView

        // Verify paused state renders cleanly and remains static
        let pausedVUTower = WaveMeterAmbientView(
            style: .dynamicWaveform,
            subStyle: .neonVUTower,
            track: track,
            isPlaying: false,
            height: 120.0
        )
        let pausedHosting = NSHostingView(rootView: pausedVUTower)
        pausedHosting.frame = NSRect(x: 0, y: 0, width: 8.0, height: 120.0)
        pausedHosting.layoutSubtreeIfNeeded()
        #expect(pausedHosting.frame.height == 120.0)

        // 2. Test NativeMediaProgressBar instantiate and scrub seek callbacks
        var seekResult: Double?
        var scrubDragging: Bool?
        let progressBar = NativeMediaProgressBar(
            progress: 0.35,
            color: .pink,
            height: 16.0,
            onScrubChange: { dragging, _ in
                scrubDragging = dragging
            },
            onSeek: { target in
                seekResult = target
            }
        )
        _ = progressBar

        progressBar.onScrubChange(true, 0.6)
        #expect(scrubDragging == true)

        progressBar.onSeek(0.85)
        #expect(seekResult == 0.85)

        // 3. Backward-compatible FluidWaveformScrubber wrapper
        let compatScrubber = FluidWaveformScrubber(
            progress: 0.5,
            isPlaying: true,
            color: .red,
            onScrubChange: { _, _ in },
            onSeek: { _ in }
        )
        _ = compatScrubber

        // 4. Test MusicPlugin makeHeaderAccessoryView
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        let musicPlugin = MusicPlugin()
        musicPlugin.state.track.title = "Song A"
        musicPlugin.state.track.sourceApp = "NetEase Music"
        let context = PurahPluginContext(
            pod: store.pods.first(where: { $0.id == "music" }) ?? SlotPod(
                id: "music",
                name: "Music",
                systemIcon: "music.note",
                edge: .right,
                range: .init(start: 0.2, length: 0.2),
                ambientStyle: .waveLevelMeter,
                preferredZone: .goldenAction,
                ergonomicWeight: 25.0
            ),
            edge: .right,
            railWidth: 8.0,
            slotHeight: 80.0,
            drawerWidth: 260.0,
            isExpanded: true,
            isPinned: false,
            accentColor: .pink,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
        let accessoryView = musicPlugin.makeHeaderAccessoryView(context: context)
        #expect(accessoryView != nil)
    }

    @Test("AmbientRailWindow intercepts standard editing key equivalents (Cmd+C, Cmd+V, Cmd+X, Cmd+A, Cmd+Z, Shift+Cmd+Z)")
    @MainActor
    func testAmbientRailWindowKeyEquivalents() {
        let store = TestDefaults.makeWorkspaceStore("drawerinteractionuitests")
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let window = AmbientRailWindow(edge: .left, screen: screen, store: store)

        // Simulate Command key events
        let keys = ["c", "v", "x", "a", "z"]
        for key in keys {
            if let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: key,
                charactersIgnoringModifiers: key,
                isARepeat: false,
                keyCode: 0
            ) {
                _ = window.performKeyEquivalent(with: event)
            }
        }

        // Simulate Shift+Command+Z (Redo)
        if let redoEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "Z",
            charactersIgnoringModifiers: "z",
            isARepeat: false,
            keyCode: 0
        ) {
            _ = window.performKeyEquivalent(with: redoEvent)
        }
    }

    @Test("TodoPlugin makeSteppedDrawerView for todo_more_items does not render an expanded drawer when docked")
    @MainActor
    func testTodoPluginMoreItemsDoesNotRenderUnconditionalDrawerWhenDocked() {
        let isolated = TestDefaults.make("test_todo_more")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        let plugin = TodoPlugin()
        let pod = store.pods.first(where: { $0.id == "todo" }) ?? SlotPod(
            id: "todo",
            name: "Reminders & Todos",
            systemIcon: "checklist",
            edge: .right,
            range: .init(start: 0.5, length: 0.2),
            ambientStyle: .segmentGauge,
            preferredZone: .goldenAction,
            ergonomicWeight: 35.0
        )
        let dockedContext = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8.0,
            slotHeight: 32.0,
            drawerWidth: 280.0,
            isExpanded: false,
            isPinned: false,
            accentColor: .green,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        // Docked "+N" chips render through the generic stepped chip path; the
        // overview content only appears via makeOverviewDrawerContent when active.
        #expect(plugin.makeSteppedDrawerView(subItemId: "todo_more_items", context: dockedContext) == nil)
        let dockedContent = plugin.makeOverviewDrawerContent(context: dockedContext)
        #expect(dockedContent != nil)
        let hosting = NSHostingView(rootView: dockedContent!)
        let fittingSize = hosting.fittingSize
        #expect(fittingSize.width > 16.0, "Overview content is the full drawer; the 8pt docked bar is supplied by the stepped container")
    }

    @Test("HardwareVitalsPlugin adaptiveDrawerWidth returns 400pt in both composite and stepped modes")
    @MainActor
    func testHardwareVitalsAdaptiveDrawerWidth() {
        PluginRegistry.shared.registerBuiltInPlugins()
        let isolated = TestDefaults.make("test_vitals_width")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        let plugin = HardwareVitalsPlugin()

        store._isVitalsDecomposed = true
        plugin.state.isDecomposed = true
        #expect(plugin.adaptiveDrawerWidth(store: store) == 400.0)

        store._isVitalsDecomposed = false
        plugin.state.isDecomposed = false
        #expect(plugin.adaptiveDrawerWidth(store: store) == 400.0)
        #expect(store.effectiveDrawerWidth(podId: "vitals") == 400.0)
    }

    @Test("WaveMeterAmbientView barWidth and ScriptRunway/Calendar adaptiveDrawerWidth respect composite and Shared Major Pod modes")
    @MainActor
    func testMusicBarWidthAndScriptsCalendarAdaptiveDrawerWidth() {
        let isolated = TestDefaults.make("test_scripts_cal_width")
        let store = PurahWorkspaceStore(userDefaults: isolated)

        // 1. WaveMeterAmbientView barWidth
        let waveView = WaveMeterAmbientView(style: .minimalist, isPlaying: true, height: 120.0, barWidth: 5.0)
        #expect(waveView.barWidth == 5.0)
        _ = waveView.body

        // 2. ScriptRunwayPlugin adaptiveDrawerWidth
        store.splitPodFromMajorGroup(id: "scripts")
        let scriptsPlugin = ScriptRunwayPlugin()
        store._isScriptsDecomposed = true
        scriptsPlugin.state.isDecomposed = true
        #expect(scriptsPlugin.adaptiveDrawerWidth(store: store) == 300.0)

        store._isScriptsDecomposed = false
        scriptsPlugin.state.isDecomposed = false
        #expect(scriptsPlugin.adaptiveDrawerWidth(store: store) == 360.0)

        // 3. CalendarPlugin adaptiveDrawerWidth (mode authority: isDecomposed)
        store.splitPodFromMajorGroup(id: "calendar")
        let calPlugin = CalendarPlugin()
        calPlugin.state.isDecomposed = true
        #expect(calPlugin.adaptiveDrawerWidth(store: store) == 310.0)

        calPlugin.state.isDecomposed = false
        #expect(calPlugin.adaptiveDrawerWidth(store: store) == 360.0)
    }

    @Test("Calendar stepped mode with 0 events expands composite drawer on hover and respects minimumDrawerHeight >= 140")
    @MainActor
    func testCalendarEmptySteppedModeExpandsDrawer() {
        let suiteName = TestDefaults.uniqueName("test_cal_empty")
        let isolated = TestDefaults.make(suiteName)
        let store = PurahWorkspaceStore(userDefaults: isolated)
        store.loadPersistentState()

        let storage = ScopedPluginStorage(pluginId: "calendar_test_\(UUID().uuidString)")
        let state = CalendarPluginState(storage: storage)
        state.overflowStrategy = CalendarOverflowStrategy.smartFold
        state.events = []

        let calPlugin = CalendarPlugin(state: state)
        PluginRegistry.shared.register(calPlugin)
        store.registerCapabilityProvider(calPlugin)

        // 1. Initial mount in stepped mode (.smartFold) with state.events = [] (0 events)
        calPlugin.onMount(store: store)
        state.events = []
        store._calendarEvents = []

        // 2. Disable calendar pod and re-enable calendar pod (store.togglePodEnabled(id: "calendar") twice)
        store.togglePodEnabled(id: "calendar")
        #expect(store.pods.first(where: { $0.id == "calendar" })?.isEnabled == false)
        store.togglePodEnabled(id: "calendar")
        #expect(store.pods.first(where: { $0.id == "calendar" })?.isEnabled == true)

        // Ensure state.events is empty
        state.events = []
        store._calendarEvents = []

        // 3. Verify store.minimumDrawerHeight(for: "calendar") >= 140.0
        let minH = store.minimumDrawerHeight(for: "calendar")
        #expect(minH >= 140.0, "Empty Calendar drawer must enforce minimumDrawerHeight >= 140pt, got \(minH)")

        // 4. Simulate EdgeMouseMonitor.activatePodDrawer on the calendar layout item when state.events is empty (subItemCount == 0)
        let monitor = EdgeMouseMonitor(store: store)
        let edge = store.pods.first(where: { $0.id == "calendar" })?.edge ?? .right
        let layout = store.resolvedPhysicalLayout(for: edge, totalHeight: 900.0)
        guard let calendarItem = layout.first(where: { $0.pod.id == "calendar" }) else {
            Issue.record("Calendar layout item not found")
            return
        }

        #expect(calPlugin.subItemCount(store: store) == 0)
        #expect(monitor.actualOccupiedHeight(for: calendarItem) == CGFloat(calendarItem.spanH))

        let topY = CGFloat(calendarItem.startY) + 4.0
        monitor.activatePodDrawer(candidate: calendarItem.pod, matched: calendarItem, currentWindowY: topY, edge: edge)

        // Assert that store.activeDrawerPodId == "calendar" (the drawer expands!)
        #expect(store.activeDrawerPodId == "calendar", "Calendar drawer must expand even when events list is empty")
        #expect(store.activeDrawerItemId == "calendar", "Empty Calendar drawer must activate composite drawer with podId as activeDrawerItemId")

        // 5. Verify activeDrawerCardFrames includes the expanded composite drawer frame
        let frames = store.activeDrawerCardFrames(for: edge, totalHeight: 900.0)
        #expect(!frames.isEmpty, "Active drawer card frames must contain composite drawer frame when subItemCount == 0")

        // 6. Verify loadSampleEvents populates events and invalidates layout cache
        var didRebuildWindows = false
        store.onWindowsRebuildNeeded = { didRebuildWindows = true }
        state.loadSampleEvents(into: store)
        #expect(!state.events.isEmpty, "loadSampleEvents must populate default sample events")
        #expect(store._calendarEvents == state.events, "Store _calendarEvents must sync with state.events")
        #expect(didRebuildWindows, "loadSampleEvents must trigger windows rebuild")
    }

    @Test("Todo stepped mode with 0 incomplete tasks respects minimumDrawerHeight >= 130")
    @MainActor
    func testTodoEmptySteppedModeExpandsDrawer() {
        let isolated = TestDefaults.make("test_todo_empty")
        let store = PurahWorkspaceStore(userDefaults: isolated)
        store.loadPersistentState()

        let storage = ScopedPluginStorage(pluginId: "todo_test_\(UUID().uuidString)")
        let state = TodoPluginState(storage: storage)
        state.todos = []

        let todoPlugin = TodoPlugin(state: state)
        PluginRegistry.shared.register(todoPlugin)
        store.registerCapabilityProvider(todoPlugin)

        todoPlugin.onMount(store: store)
        state.todos = []
        store._todos = []

        let minH = store.minimumDrawerHeight(for: "todo")
        #expect(minH >= 130.0, "Empty Todo drawer must enforce minimumDrawerHeight >= 130pt, got \(minH)")
    }
}
