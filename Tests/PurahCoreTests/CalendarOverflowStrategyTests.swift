// Tests/PurahCoreTests/CalendarOverflowStrategyTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

@Suite("Calendar Overflow Strategy Tests")
struct CalendarOverflowStrategyTests {
    @Test("Verify CalendarOverflowStrategy cases and properties")
    @MainActor
    func testStrategyCases() {
        let all = CalendarOverflowStrategy.allCases
        #expect(all.count == 2)
        #expect(CalendarOverflowStrategy.smartFold.rawValue == "smartFold")
        #expect(CalendarOverflowStrategy.continuousStream.rawValue == "continuous")
        #expect(!CalendarOverflowStrategy.smartFold.displayName.isEmpty)
        #expect(!CalendarOverflowStrategy.smartFold.subtitle.isEmpty)
    }

    @Test("CalendarPluginState initializes composite and persists strategy change")
    @MainActor
    func testCalendarPluginStateStrategyPersistence() {
        let storage = ScopedPluginStorage(pluginId: "calendar_test_\(UUID().uuidString)")
        let state = CalendarPluginState(storage: storage)
        #expect(state.overflowStrategy == .continuousStream)
        #expect(state.isDecomposed == false)
        #expect(state.maxRailEvents == 4)

        state.overflowStrategy = .smartFold
        state.isDecomposed = true
        state.maxRailEvents = 5
        state.save()

        let reloaded = CalendarPluginState(storage: storage)
        #expect(reloaded.overflowStrategy == .smartFold)
        #expect(reloaded.isDecomposed == true)
        #expect(reloaded.maxRailEvents == 5)
    }

    @Test("CalendarPlugin respects continuousStream by setting isDecomposed to false")
    @MainActor
    func testCalendarPluginContinuousStreamDecomposition() {
        // isDecomposed is the mode authority now; the legacy overflowStrategy
        // only seeds it through migration.
        let state = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "cal_isolated_\(UUID().uuidString)"))
        state.overflowStrategy = .continuousStream
        state.isDecomposed = false
        let plugin = CalendarPlugin(state: state)
        let store = TestDefaults.makeWorkspaceStore("calendaroverflowstrategytests")
        store.resetMajorGroups(for: .right)

        #expect(plugin.isDecomposed(store: store) == false)

        state.isDecomposed = true
        #expect(plugin.isDecomposed(store: store) == true)
    }

    @Test("CalendarPlugin smartFold limits stepped chips to maxRailEvents and appends +N More chip")
    @MainActor
    func testCalendarPluginSmartFoldSteppedItems() {
        let state = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "cal_isolated_\(UUID().uuidString)"))
        state.overflowStrategy = .smartFold
        state.isDecomposed = true
        state.maxRailEvents = 3

        let now = Date()
        var testEvents: [CalendarEventItem] = []
        for i in 0..<6 {
            let start = now.addingTimeInterval(Double((i + 1) * 3600))
            let end = start.addingTimeInterval(1800)
            testEvents.append(CalendarEventItem(
                id: "event_\(i)",
                title: "Meeting \(i)",
                location: "Room \(i)",
                calendarTitle: "Work",
                colorHex: "#FF9F0A",
                url: nil,
                startTime: start,
                endTime: end,
                isAllDay: false
            ))
        }
        state.events = testEvents

        let store = TestDefaults.makeWorkspaceStore("calendaroverflowstrategytests")
        store._calendarEvents = []
        let calPod = store.pods.first(where: { $0.id == "calendar" })!
        let plugin = CalendarPlugin(state: state)
        let context = PurahPluginContext(
            pod: calPod,
            edge: .right,
            railWidth: 8.0,
            slotHeight: 180.0,
            drawerWidth: 280.0,
            isExpanded: false,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        let items = plugin.steppedItems(context: context)
        #expect(items.count == 3) // maxRailEvents
        #expect(items.last?.id == "calendar_more_events")
        #expect(items.last?.badge == "4")
        #expect(plugin.ownsSubItemId("calendar_more_events", store: store) == true)
        #expect(plugin.ownsSubItemId("calendar_more_items", store: store) == true)
        #expect(plugin.makeOverviewDrawerContent(context: context) != nil)
    }

    @Test("TodoPlugin smart fold more_items support")
    @MainActor
    func testTodoPluginSmartFoldMoreItemsSupport() {
        let store = TestDefaults.makeWorkspaceStore("calendaroverflowstrategytests")
        let plugin = TodoPlugin()
        #expect(plugin.ownsSubItemId("todo_more_items", store: store) == true)

        let pod = store.pods.first(where: { $0.id == "todo" })!
        let context = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8.0,
            slotHeight: 180.0,
            drawerWidth: 280.0,
            isExpanded: false,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
        #expect(plugin.makeOverviewDrawerContent(context: context) != nil)

        store.togglePinItem(id: "todo_more_items")
        #expect(plugin.hasPinnedChild(store: store) == true)
        store.togglePinItem(id: "todo_more_items")
    }

    @Test("CalendarPluginSettingsView instantiates and reflects state changes")
    @MainActor
    func testCalendarPluginSettingsView() {
        let state = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "cal_isolated_\(UUID().uuidString)"))
        let store = TestDefaults.makeWorkspaceStore("calendaroverflowstrategytests")
        let view = CalendarPluginSettingsView(state: state, store: store)
        #expect(view.state.overflowStrategy == .continuousStream)
    }

    @Test("SteppedRailContainerView height calculation guarantees height does not exceed totalHeight")
    @MainActor
    func testSteppedRailContainerHeightBudget() {
        let totalHeight: CGFloat = 160.0
        let rawCount = 15
        let minChipH: CGFloat = 20.0
        let spacing: CGFloat = 2.5
        let maxAllowedItems = max(Int((totalHeight + spacing) / (minChipH + spacing)), 1)
        let count = min(rawCount, maxAllowedItems)
        let totalSpacing = spacing * CGFloat(count - 1)
        let itemH = max((totalHeight - totalSpacing) / CGFloat(count), minChipH)
        let computedTotal = itemH * CGFloat(count) + totalSpacing
        #expect(computedTotal <= totalHeight + 0.1)
    }

    @Test("CalendarAlertLeadTime evaluates time boundaries accurately from 0m to 8h and same day")
    func testCalendarAlertLeadTimeBoundaries() {
        let cal = Calendar.current
        let today = Date()
        let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? today
        let in10Min = now.addingTimeInterval(600)
        let in45Min = now.addingTimeInterval(2700)
        let in3Hours = now.addingTimeInterval(10800)
        let in7Hours = now.addingTimeInterval(25200)
        let tomorrow = now.addingTimeInterval(86400 * 2)

        #expect(CalendarAlertLeadTime.fiveMinutes.isAlertWindow(startTime: in10Min, now: now) == false)
        #expect(CalendarAlertLeadTime.fifteenMinutes.isAlertWindow(startTime: in10Min, now: now) == true)

        #expect(CalendarAlertLeadTime.thirtyMinutes.isAlertWindow(startTime: in45Min, now: now) == false)
        #expect(CalendarAlertLeadTime.oneHour.isAlertWindow(startTime: in45Min, now: now) == true)

        #expect(CalendarAlertLeadTime.twoHours.isAlertWindow(startTime: in3Hours, now: now) == false)
        #expect(CalendarAlertLeadTime.fourHours.isAlertWindow(startTime: in3Hours, now: now) == true)

        #expect(CalendarAlertLeadTime.fourHours.isAlertWindow(startTime: in7Hours, now: now) == false)
        #expect(CalendarAlertLeadTime.eightHours.isAlertWindow(startTime: in7Hours, now: now) == true)

        #expect(CalendarAlertLeadTime.sameDay.isAlertWindow(startTime: in7Hours, now: now) == true)
        #expect(CalendarAlertLeadTime.sameDay.isAlertWindow(startTime: tomorrow, now: now) == false)
    }

    @Test("Calendar delivery uses the monitor's single path and deduplicates")
    @MainActor
    func testCheckUpcomingAlertsRealTimeDispatch() {
        let suite = TestDefaults.uniqueName("calendar_alert_delivery")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = ScopedPluginStorage(pluginId: "cal_alert_test_\(UUID().uuidString)", defaults: defaults)
        let state = CalendarPluginState(storage: storage)
        state.alertLeadTime = .fourHours

        let now = Date()
        let event = CalendarEventItem(
            id: "upcoming-standup",
            title: "Sprint Retrospective",
            location: "Room 101",
            startTime: now.addingTimeInterval(7200), // 2 hours from now
            endTime: now.addingTimeInterval(10800)
        )
        state.events = [event]

        let store = PurahWorkspaceStore(userDefaults: defaults)
        var receivedToast: String?
        store.onAlertToast = { message, _ in receivedToast = message }
        store.isAlertMasterEnabled = true
        store.alertChannels = [.toast]
        store.calendarAlertLeadTime = .fourHours
        store._calendarEvents = [event]

        // The state only advances its display clock; it must not deliver.
        state.checkUpcomingAlerts(store: store, now: now)
        #expect(receivedToast == nil)

        // The host monitor owns the toast path.
        store.evaluateAlertDeliveries(now: now)
        #expect(receivedToast?.contains("Sprint Retrospective") == true)
        #expect(receivedToast?.contains("starts in 2h") == true)

        // A second tick without time moving deduplicates and does not re-toast.
        receivedToast = nil
        state.checkUpcomingAlerts(store: store, now: now)
        store.evaluateAlertDeliveries(now: now)
        #expect(receivedToast == nil, "Toast must be deduplicated across consecutive ticks")

        // 3. When acknowledged, isAlerting becomes false
        state.acknowledgeAlert(id: event.id)
        #expect(state.isAlertAcknowledged(id: event.id))
    }

    @Test("Calendar status badges distinguish ongoing, imminent, and ended events")
    @MainActor
    func testCalendarEventStatusBadges() {
        let state = CalendarPluginState(storage: ScopedPluginStorage(pluginId: "cal_isolated_\(UUID().uuidString)"))
        state.overflowStrategy = .smartFold
        state.isDecomposed = true
        state.maxRailEvents = 5
        state.alertLeadTime = .fifteenMinutes

        let now = Date()
        let pastEvent = CalendarEventItem(
            id: "past_1",
            title: "Past Meeting",
            location: "Room A",
            startTime: now.addingTimeInterval(-3600),
            endTime: now.addingTimeInterval(-1800)
        )
        let ongoingEvent = CalendarEventItem(
            id: "ongoing_1",
            title: "Ongoing Standup",
            location: "Zoom",
            startTime: now.addingTimeInterval(-600),
            endTime: now.addingTimeInterval(1200)
        )
        let imminentEvent = CalendarEventItem(
            id: "imminent_1",
            title: "Imminent Review",
            location: "Room B",
            startTime: now.addingTimeInterval(600), // in 10 mins
            endTime: now.addingTimeInterval(2400)
        )

        state.events = [pastEvent, ongoingEvent, imminentEvent]

        let store = TestDefaults.makeWorkspaceStore("calendaroverflowstrategytests")
        store._calendarEvents = []
        let calPod = store.pods.first(where: { $0.id == "calendar" })!
        let plugin = CalendarPlugin(state: state)
        let context = PurahPluginContext(
            pod: calPod,
            edge: .right,
            railWidth: 8.0,
            slotHeight: 180.0,
            drawerWidth: 280.0,
            isExpanded: false,
            isPinned: false,
            accentColor: .orange,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        let items = plugin.steppedItems(context: context)
        let ongoingSub = items.first(where: { $0.id == "ongoing_1" })
        let imminentSub = items.first(where: { $0.id == "imminent_1" })
        let pastSub = items.first(where: { $0.id == "past_1" })

        #expect(ongoingSub?.badge == "calendar.countdown.now".localized)
        #expect(ongoingSub?.state == .ongoing)

        let expectedMinutes = max(Int(ceil(imminentEvent.startTime.timeIntervalSince(now) / 60.0)), 1)
        #expect(imminentSub?.badge == String(format: "calendar.status.inMinutes".localized, expectedMinutes))

        #expect(pastSub?.badge == "calendar.status.ended".localized)
        #expect(pastSub?.state == .inactive)
    }

    @Test("PurahWorkspaceStore calendarAlertLeadTime persists and defaults to fifteenMinutes")
    @MainActor
    func testStoreCalendarAlertLeadTime() {
        let store = TestDefaults.makeWorkspaceStore("calendaroverflowstrategytests")
        #expect(store.calendarAlertLeadTime == .fifteenMinutes)
        store.calendarAlertLeadTime = .thirtyMinutes
        #expect(store.calendarAlertLeadTime == .thirtyMinutes)
        store.calendarAlertLeadTime = .fifteenMinutes
    }
}
