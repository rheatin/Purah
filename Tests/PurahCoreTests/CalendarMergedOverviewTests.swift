// Tests/PurahCoreTests/CalendarMergedOverviewTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

/// Merged overview state: when a smart-fold "+N" chip is hovered-open or
/// pinned, its pod collapses the other chips into one full-span slot and the
/// overview drawer is exactly pod-height. The hit box must follow.
@Suite @MainActor
struct CalendarMergedOverviewTests {

    private func makeStore() -> (PurahWorkspaceStore, CalendarPlugin, CalendarPluginState) {
        let isolated = TestDefaults.make(TestDefaults.uniqueName("test_merged_overview"))
        let store = PurahWorkspaceStore(userDefaults: isolated)
        store.loadPersistentState()

        let storage = ScopedPluginStorage(pluginId: "calendar_test_\(UUID().uuidString)")
        let state = CalendarPluginState(storage: storage)
        state.overflowStrategy = .smartFold
        state.isDecomposed = true
        state.maxRailEvents = 4

        let now = Date()
        var events: [CalendarEventItem] = []
        // Two ended, four upcoming — enough to guarantee a "+N" chip.
        for (idx, offset) in [(-14400.0, 3600.0), (-7200.0, 3600.0), (900.0, 1800.0), (7200.0, 1800.0), (14400.0, 1800.0), (28800.0, 1800.0)].enumerated() {
            events.append(CalendarEventItem(
                id: "evt_\(idx)",
                title: "Event \(idx)",
                startTime: now.addingTimeInterval(offset.0),
                endTime: now.addingTimeInterval(offset.0 + offset.1)
            ))
        }
        state.events = events

        let plugin = CalendarPlugin(state: state)
        store.splitPodFromMajorGroup(id: "calendar")
        store.registerCapabilityProvider(plugin)
        plugin.onMount(store: store)

        // `mount` calls `syncEvents`, which with no calendar permission
        // replaces whatever we just set with `defaultEvents` — fixed clock
        // times on *today*. Those are in the past for any CI run after 15:00
        // local, so the fixture's "one upcoming event" assumption evaporates
        // and the tests below would be reading an empty list. Put our events
        // back after the mount so the fixture is what the assertions see.
        state.events = events
        return (store, plugin, state)
    }

    @Test("mergedOverviewChip activates on open and pin, stays nil otherwise")
    func testMergedChipActivation() {
        let items = [
            PurahPluginSubItem(id: "evt_1", title: "One", systemIcon: "circle"),
            PurahPluginSubItem(id: "calendar_more_events", title: "+3 More", systemIcon: "ellipsis")
        ]

        #expect(PurahPluginSubItem.mergedOverviewChip(in: items, activeDrawerItemId: "calendar_more_events", isItemPinned: { _ in false })?.id == "calendar_more_events")
        #expect(PurahPluginSubItem.mergedOverviewChip(in: items, activeDrawerItemId: nil, isItemPinned: { $0 == "calendar_more_events" })?.id == "calendar_more_events")
        #expect(PurahPluginSubItem.mergedOverviewChip(in: items, activeDrawerItemId: "evt_1", isItemPinned: { _ in false }) == nil)
        #expect(PurahPluginSubItem.mergedOverviewChip(in: [items[0]], activeDrawerItemId: nil, isItemPinned: { _ in false }) == nil)
    }

    @Test("makeOverviewDrawerContent dynamically dispatches through the existential")
    func testOverviewContentDispatch() {
        // Regression: the default lived only in a protocol extension, so
        // existential calls statically dispatched to `nil` and +N drawers
        // fell back to the generic chip. The requirement must win.
        let plugin: any PurahPodPlugin = CalendarPlugin()
        let store = TestDefaults.makeWorkspaceStore("calendarmergedoverviewtests")
        let context = PurahPluginContext(
            pod: store.pods.first(where: { $0.id == "calendar" })!,
            edge: .right,
            railWidth: 8.0,
            slotHeight: 300.0,
            drawerWidth: 320.0,
            isExpanded: true,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
        #expect(plugin.makeOverviewDrawerContent(context: context) != nil)
    }

    @Test("isMoreItemsID matches canonical and legacy spellings only")
    func testMoreItemsIDMatching() {
        #expect(PurahPluginSubItem.isMoreItemsID("calendar_more_events"))
        #expect(PurahPluginSubItem.isMoreItemsID("todo_more_items"))
        #expect(PurahPluginSubItem.isMoreItemsID("script_more_items"))
        #expect(!PurahPluginSubItem.isMoreItemsID("evt_1"))
        #expect(!PurahPluginSubItem.isMoreItemsID("calendar"))
    }

    @Test("Merged overview hit frame spans the whole pod height, not the chip slot")
    func testMergedFrameSpansPod() {
        let (store, _, _) = makeStore()

        store.activateDrawer(podId: "calendar", itemId: "calendar_more_events")

        let edge = store.pods.first(where: { $0.id == "calendar" })?.edge ?? .right
        let layout = store.resolvedPhysicalLayout(for: edge, totalHeight: 900.0)
        guard let item = layout.first(where: { $0.pod.id == "calendar" }) else {
            Issue.record("Calendar layout item missing")
            return
        }

        let frames = store.activeDrawerCardFrames(for: edge, totalHeight: 900.0, windowWidth: 580.0)
        let frame = frames.first { $0.width > 100 } ?? frames.first
        guard let frame else {
            Issue.record("Merged overview must produce a hit frame")
            return
        }

        // Whole-pod span (±6pt seam allowance) — NOT a single chip slot (~40-90pt).
        let expectedSpan = Double(item.spanH)
        let measuredSpan = frame.height - 12.0
        #expect(abs(measuredSpan - expectedSpan) < 2.0,
                "Merged frame height \(measuredSpan) must equal pod span \(expectedSpan)")
    }

    @Test("Regular chip activation keeps the chip-slot hit frame")
    func testRegularChipFrameStaysSlotSized() throws {
        let (store, plugin, _) = makeStore()

        // Ask the plugin which chip it actually draws first, instead of
        // guessing from the fixture's events: `onMount` syncs and the chip
        // list can be built from the synced set, so an event id from our own
        // fixture may not be on the rail at all — and an unknown id correctly
        // falls back to the whole-pod frame, which is what made this test
        // depend on the order the sync happened to finish in.
        let regularID = try #require(plugin.subItemId(at: 0, store: store),
                                     "The calendar pod must draw at least one chip")
        #expect(!PurahPluginSubItem.isMoreItemsID(regularID),
                "Slot 0 is a regular chip, not the +N overview")
        store.activateDrawer(podId: "calendar", itemId: regularID)

        let edge = store.pods.first(where: { $0.id == "calendar" })?.edge ?? .right
        let frames = store.activeDrawerCardFrames(for: edge, totalHeight: 900.0, windowWidth: 580.0)
        let frame = frames.first { $0.width > 100 } ?? frames.first
        guard let frame else {
            Issue.record("Regular chip activation must produce a hit frame")
            return
        }

        // A single chip slot, far below the whole-pod span.
        #expect(frame.height - 12.0 < 200.0,
                "Regular chip frame must stay slot-sized, got \(frame.height - 12.0)")
    }

    @Test("Bottom-clamped +N More overview shifts using full pod spanH rather than single-chip cardH")
    func testBottomClampedMergedOverviewShiftsBySpanH() throws {
        let (store, _, _) = makeStore()
        let totalHeight = 900.0

        // Move calendar pod near the bottom edge so startY + spanH > totalHeight - 12
        let calIdx = try #require(store.pods.firstIndex(where: { $0.id == "calendar" }))
        let edge = store.pods[calIdx].edge
        store.pods[calIdx].range = NormalizedRange(start: 0.78, length: 0.22)
        store.invalidateLayoutCache()

        store.activateDrawer(podId: "calendar", itemId: "calendar_more_events")
        let layout = store.resolvedPhysicalLayout(for: edge, totalHeight: totalHeight)
        let item = try #require(layout.first(where: { $0.pod.id == "calendar" }))
        let expectedShift = PurahSteppedCardMetrics.verticalShift(
            itemTop: item.startY,
            cardHeight: item.spanH,
            screenHeight: totalHeight
        )
        let shiftedTop = item.startY - expectedShift
        let expectedMinY = max((totalHeight - (item.startY + item.spanH - expectedShift)) - 6.0, 0.0)
        let expectedMaxY = min((totalHeight - shiftedTop) + 6.0, totalHeight)

        let frames = store.activeDrawerCardFrames(for: edge, totalHeight: totalHeight, windowWidth: 580.0)
        let frame = try #require(frames.first { $0.width > 100 } ?? frames.first)
        #expect(abs(frame.minY - expectedMinY) < 1.5, "Bottom-clamped +N More minY must match spanH shift")
        #expect(abs(frame.maxY - expectedMaxY) < 1.5, "Bottom-clamped +N More maxY must match spanH shift")
    }
}
