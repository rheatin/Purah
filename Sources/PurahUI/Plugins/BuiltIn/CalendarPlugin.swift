import SwiftUI
import AppKit
import PurahCore
import UniformTypeIdentifiers

public struct CalendarPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "calendar",
        displayName: "Calendar",
        systemIcon: "calendar",
        author: "Project Purah",
        version: "0.1.0",
        description: "Day and week agenda timeline with upcoming event alerts",
        defaultEdge: .right,
        preferredZone: .goldenAction,
        ergonomicWeight: 45.0,
        minLengthRatio: 0.16,
        defaultColorHex: "#FF9F0A",
        permissions: [.calendar],
        supportsAlerts: true,
        alertStyle: .sonarWave
    )

    public let state: CalendarPluginState

    public func alertStyle(store: PurahWorkspaceStore) -> PluginAlertStyle? {
        state.alertStyle
    }

    public init(state: CalendarPluginState = CalendarPluginState()) {
        self.state = state
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        _ = state.lastAlertTick
        let now = Date()
        let event = state.resolveUpNextEvent(now: now)
        let normalColor = event?.colorHex.flatMap { Color(hex: $0) } ?? context.accentColor
        let color = event.map {
            CalendarUpNextStyle.color(for: $0, now: now, normalColor: normalColor)
        } ?? normalColor
        let status = event.map {
            CalendarUpNextStyle.status(for: $0, now: now)
        }
        let accessibilityValue = event.flatMap { event in
            state.upNextCountdownText(at: now).map { "\(event.title), \($0)" }
        } ?? "calendar.empty.title".localized

        return .gauge(
            segments: event.map {
                [PurahGaugeSegment(
                    id: $0.id,
                    ratio: state.upNextRailRatio(at: now),
                    color: color,
                    isAlerting: status == .danger
                )]
            } ?? [],
            trackColor: color.opacity(0.25),
            minimumVisibleFill: 0,
            accessibilityValueLabel: accessibilityValue
        )
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(CalendarDrawerView(state: state, store: context.store))
    }

    /// The one thing the drawer's summary row was actually for. When the
    /// calendar is not connected the same slot offers the connection, so the
    /// affordance survives without a whole row above the agenda.
    public func makeHeaderTrailingView(context: PurahPluginContext) -> AnyView? {
        let connected = context.store.isUsingRealCalendar
            && PermissionManager.shared.calendarStatus == .authorized
        let hasHiddenCalendars = !state.hiddenCalendarIdentifiers.isEmpty

        return AnyView(
            PurahHeaderGroup {
                PurahHeaderButton(
                    systemImage: "plus",
                    help: "calendar.action.newEvent".localized,
                    tint: context.accentColor,
                    isActive: state.isShowingEventEditor && state.editingEvent == nil
                ) {
                    if state.isShowingEventEditor && state.editingEvent == nil {
                        state.closeEventEditor()
                    } else {
                        state.openNewEventEditor()
                    }
                    context.performHaptic(.alignment)
                }

                PurahHeaderButton(
                    systemImage: hasHiddenCalendars
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease.circle",
                    help: "calendar.filter.title".localized,
                    tint: context.accentColor,
                    isActive: state.isShowingCalendarFilter || hasHiddenCalendars
                ) {
                    state.refreshAvailableCalendars()
                    state.isShowingEventEditor = false
                    state.isShowingCalendarFilter.toggle()
                    context.performHaptic(.alignment)
                }

                if connected {
                    PurahHeaderButton(
                        systemImage: "calendar.badge.clock",
                        help: "help.openAppleCalendar".localized,
                        tint: context.accentColor
                    ) {
                        launchAppleCalendar()
                        context.performHaptic(.alignment)
                    }
                } else {
                    let calStatus = PermissionManager.shared.calendarStatus
                    let isDenied = calStatus == .denied || calStatus == .restricted
                    PurahHeaderButton(
                        systemImage: isDenied ? "lock.shield" : "exclamationmark.triangle",
                        help: isDenied
                            ? UtilityPodCopy.text("calendar.permission.openSettingsHelp", "Open macOS Calendar Privacy Settings")
                            : "help.sampleCalendar".localized,
                        tint: context.palette.warningAccent
                    ) {
                        if isDenied {
                            PermissionManager.shared.openSystemSettings(for: "Privacy_Calendars")
                        } else {
                            Task {
                                let granted = await PermissionManager.shared.requestCalendarAccess()
                                if granted {
                                    state.syncEvents(into: context.store)
                                    SystemCalendarSyncService.shared.syncEvents(into: context.store)
                                } else if PermissionManager.shared.calendarStatus == .denied {
                                    PermissionManager.shared.openSystemSettings(for: "Privacy_Calendars")
                                }
                            }
                        }
                    }
                }
            }
        )
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(CalendarPluginSettingsView(state: state, store: store))
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
        store.calendarMaxRailEvents = state.maxRailEvents
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
    }

    // Central managed polling hook driving live time-based alerts and dynamic beacon glow
    public var preferredPollingInterval: TimeInterval? { 10.0 }

    public func onPollingTick(store: PurahWorkspaceStore) async {
        state.checkUpcomingAlerts(store: store)
    }

    public func onRailBarTap(subItemId: String?, context: PurahPluginContext) {
        context.performHaptic(.alignment)
        context.requestExpand()
    }

    /// The capability is always declared — `isDecomposed` is the current mode,
    /// not whether chips exist. Returning only `.composite` while composite
    /// would hide the sculptor/settings toggle, trapping a fresh install in the
    /// mode it started in.
    public var supportedDrawerModes: Set<PurahDrawerMode> { [.composite, .stepped] }

    public var decomposedPolicy: PurahDecomposedPolicy {
        if !state.isDecomposed {
            return .standardComposite
        }
        return PurahDecomposedPolicy(
            maxRailItems: state.maxRailEvents,
            minChipHeight: 40.0,
            maxChipHeight: 185.0,
            spacing: 2.5,
            overflowStrategy: .smartFold
        )
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        // Floor = taller of the two modes: composite drawer minimum (140) vs
        // the decomposed rail (chip min-height × on-rail count + spacing).
        let compositeMinimum: CGFloat = 140.0
        if !isDecomposed(store: store) || state.events.isEmpty {
            return compositeMinimum
        }
        return max(compositeMinimum, decomposedPolicy.calculateMinimumHeight(activeCount: state.events.count))
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        max(minimumDrawerHeight(store: store), 260.0)
    }

    public func acknowledgeAllAlerts(context: PurahPluginContext) {
        for event in state.events where (event.isOngoing || event.isImminent(leadTime: state.alertLeadTime)) {
            state.acknowledgeAlert(id: event.id)
            context.acknowledgeAlert(event.id)
        }
    }

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        if !isDecomposed(store: store) || store.isInSharedMajorPod(podId: "calendar") {
            return 360.0
        }
        return 310.0
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 300.0, maximum: 480.0)
    }

    private func effectiveEvents(store: PurahWorkspaceStore) -> [CalendarEventItem] {
        if state.events.isEmpty {
            return store._calendarEvents
        }
        if store._calendarEvents.isEmpty {
            return state.events
        }
        var combined = state.events
        for e in store._calendarEvents {
            if !combined.contains(where: { $0.id == e.id }) {
                combined.append(e)
            }
        }
        return combined
    }

    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        if store.isItemPinned(id: "calendar_more_events") { return true }
        return effectiveEvents(store: store).contains { store.isItemPinned(id: $0.id) }
    }

    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        if itemId == "calendar_more_events" || itemId == PurahPluginSubItem.moreItemsID(forPod: manifest.id) { return true }
        return effectiveEvents(store: store).contains { $0.id == itemId }
    }

    public var isDecomposed: Bool {
        state.isDecomposed
    }

    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return state.isDecomposed
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        state.isDecomposed = decomposed
        state.save()
        store.calendarOverflowStrategy = decomposed ? .smartFold : .continuousStream
        if decomposed { store.ensurePodFitsDecomposedChips(podId: manifest.id) }
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let now = Date()
        let (upcoming, _) = CalendarOrdering.splitByNow(state.events, now: now)
        let lines = upcoming.prefix(8).map { event in
            "\(event.startTime.formatted(date: .abbreviated, time: .shortened)) \(event.title) (\(event.calendarTitle))"
        }
        guard !lines.isEmpty else { return nil }
        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "Calendar, next events",
            summary: "\(upcoming.count) upcoming event(s)",
            items: Array(lines),
            updatedAt: now
        )
    }

    public func declaredAIActions() -> [PurahAIActionDescriptor] {
        [
            PurahAIActionDescriptor(
                actionId: "create_event",
                podId: manifest.id,
                title: "Create Calendar Event",
                description: "Schedule a calendar event in Apple Calendar",
                parameters: [
                    PurahAIActionParameter(name: "title", type: "string", description: "Event title", required: true),
                    PurahAIActionParameter(name: "start", type: "string", description: "ISO-8601 start timestamp", required: true),
                    PurahAIActionParameter(name: "end", type: "string", description: "Optional ISO-8601 end timestamp", required: false),
                    PurahAIActionParameter(name: "allDay", type: "boolean", description: "Whether event is all-day", required: false),
                    PurahAIActionParameter(name: "notes", type: "string", description: "Optional event notes", required: false),
                    PurahAIActionParameter(name: "calendar", type: "string", description: "Optional calendar name", required: false)
                ],
                parametersHint: "title (required), start (ISO-8601 required), end (optional), allDay (optional), notes (optional), calendar (optional)",
                requiresApproval: true
            ),
            PurahAIActionDescriptor(
                actionId: "reschedule_event",
                podId: manifest.id,
                title: "Reschedule Event",
                description: "Move an existing calendar event to a new start/end time",
                parameters: [
                    PurahAIActionParameter(name: "event_id", type: "string", description: "Optional event identifier", required: false),
                    PurahAIActionParameter(name: "title", type: "string", description: "Event title to match", required: false),
                    PurahAIActionParameter(name: "start", type: "string", description: "New ISO-8601 start timestamp", required: true),
                    PurahAIActionParameter(name: "end", type: "string", description: "Optional new ISO-8601 end timestamp", required: false)
                ],
                parametersHint: "event_id or title, start (ISO-8601 required), end (ISO-8601 optional)",
                requiresApproval: true
            )
        ]
    }

    public func executeAIAction(
        actionId: String,
        parameters: [String: String],
        store: PurahWorkspaceStore
    ) -> PurahAIActionExecutionResult {
        switch actionId {
        case "create_event":
            let title = parameters["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else {
                return .failure("Calendar event requires a title.")
            }
            guard let startRaw = parameters["start"],
                  let start = try? AIActionDraftParser.parseDate(startRaw) else {
                return .failure("Calendar event requires a valid ISO-8601 start time.")
            }
            let allDay = (parameters["allDay"]?.lowercased() == "true") || (parameters["allDay"] == "1")
            let end: Date
            if let endRaw = parameters["end"], !endRaw.isEmpty,
               let parsedEnd = try? AIActionDraftParser.parseDate(endRaw) {
                end = parsedEnd
            } else {
                end = start.addingTimeInterval(allDay ? 86_400 : 3600)
            }
            let notes = parameters["notes"]
            let calendarTitle = parameters["calendar"] ?? parameters["container"]

            if PurahWorkspaceStore.isTestingEnvironment && !state.calendarService.isAuthorized {
                let localEvent = CalendarEventItem(
                    id: "local-ai-\(UUID().uuidString)",
                    title: title,
                    calendarTitle: calendarTitle ?? "Calendar",
                    notes: notes,
                    startTime: start,
                    endTime: end,
                    isAllDay: allDay
                )
                state.events.append(localEvent)
                return .success("Scheduled \"\(title)\".")
            }

            do {
                try state.calendarService.createEvent(
                    title: title,
                    start: start,
                    end: end,
                    allDay: allDay,
                    notes: notes,
                    calendarTitle: calendarTitle
                )
                return .success("Scheduled \"\(title)\".")
            } catch {
                return .failure(error.localizedDescription)
            }

        case "reschedule_event":
            guard let startRaw = parameters["start"],
                  let newStart = try? AIActionDraftParser.parseDate(startRaw) else {
                return .failure("Reschedule requires a valid ISO-8601 start time.")
            }
            let explicitEnd: Date?
            if let endRaw = parameters["end"], !endRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsedEnd = try? AIActionDraftParser.parseDate(endRaw) else {
                    return .failure("Invalid ISO-8601 end time.")
                }
                explicitEnd = parsedEnd
            } else {
                explicitEnd = nil
            }

            let requestedId = (parameters["event_id"] ?? parameters["eventId"] ?? parameters["id"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let requestedTitle = (parameters["title"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !requestedId.isEmpty || !requestedTitle.isEmpty else {
                return .failure("Specify an event_id or title to reschedule.")
            }

            if effectiveEvents(store: store).isEmpty && state.calendarService.isAuthorized {
                state.calendarService.syncEvents(into: store, scope: .thisMonth)
            }
            let candidates = effectiveEvents(store: store)
            let matched: CalendarEventItem? = {
                if !requestedId.isEmpty {
                    let requestedBase = SystemCalendarSyncService.baseIdentifier(from: requestedId)
                    if let byId = candidates.first(where: {
                        $0.id == requestedId
                            || $0.eventIdentifier == requestedId
                            || SystemCalendarSyncService.baseIdentifier(from: $0.id) == requestedBase
                    }) {
                        return byId
                    }
                }
                if !requestedTitle.isEmpty {
                    return candidates.first(where: {
                        $0.title.localizedCaseInsensitiveCompare(requestedTitle) == .orderedSame
                    }) ?? candidates.first(where: {
                        $0.title.localizedCaseInsensitiveContains(requestedTitle)
                    })
                }
                return nil
            }()

            guard let event = matched else {
                let label = requestedTitle.isEmpty ? requestedId : requestedTitle
                return .failure("No calendar event matching \"\(label)\".")
            }

            let duration = max(900, event.endTime.timeIntervalSince(event.startTime))
            let newEnd = explicitEnd ?? newStart.addingTimeInterval(event.isAllDay ? 86_400 : duration)

            if state.calendarService.isAuthorized {
                do {
                    try state.updateEvent(
                        event,
                        title: event.title,
                        start: newStart,
                        end: newEnd,
                        allDay: event.isAllDay,
                        location: event.location == "Apple Calendar" ? nil : event.location,
                        notes: event.notes,
                        calendarIdentifier: event.calendarIdentifier,
                        calendarTitle: event.calendarTitle.isEmpty ? nil : event.calendarTitle,
                        store: store
                    )
                    return .success("Rescheduled \"\(event.title)\".")
                } catch {
                    return .failure(error.localizedDescription)
                }
            }

            if PurahWorkspaceStore.isTestingEnvironment {
                if let idx = state.events.firstIndex(where: { $0.id == event.id }) {
                    state.events[idx].startTime = newStart
                    state.events[idx].endTime = newEnd
                }
                if let idx = store._calendarEvents.firstIndex(where: { $0.id == event.id }) {
                    store._calendarEvents[idx].startTime = newStart
                    store._calendarEvents[idx].endTime = newEnd
                }
                return .success("Rescheduled \"\(event.title)\".")
            }

            return .failure(AIActionWriteError.accessDenied.localizedDescription)

        default:
            return .failure("Unknown Calendar action '\(actionId)'.")
        }
    }

    private func resolvedSubItemHeaders(store: PurahWorkspaceStore) -> [(id: String, title: String)] {
        guard state.isDecomposed else { return [] }
        let currentTime = CACurrentMediaTime()
        if currentTime - state.cacheTimestamp < 0.25 && !state.cachedSubItemHeaders.isEmpty {
            return state.cachedSubItemHeaders
        }

        let allEvents = effectiveEvents(store: store)
        guard !allEvents.isEmpty else {
            state.cachedSubItemHeaders = []
            state.cacheTimestamp = currentTime
            return []
        }

        let now = Date()
        let sortedEvents = CalendarPluginState.orderedForRail(allEvents, scope: state.scope, now: now)

        let maxLimit = max(state.maxRailEvents, 2)
        var result: [(id: String, title: String)] = []

        if sortedEvents.count > maxLimit {
            let primaryCount = max(maxLimit - 1, 0)
            let visible = Array(sortedEvents.prefix(primaryCount))
            let overflow = Array(sortedEvents.dropFirst(primaryCount))
            result = visible.map { ($0.id, $0.title) }
            let remaining = overflow.count
            let moreTitle = String(format: "calendar.overview.moreEvents".localized, remaining)
            result.append(("calendar_more_events", moreTitle))
        } else {
            result = sortedEvents.map { ($0.id, $0.title) }
        }

        state.cachedSubItemHeaders = result
        state.cacheTimestamp = currentTime
        return result
    }

    public var subItemCount: Int {
        resolvedSubItemHeaders(store: PurahWorkspaceStore()).count
    }

    public var subItemTitles: [String] {
        resolvedSubItemHeaders(store: PurahWorkspaceStore()).map(\.title)
    }

    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        guard isDecomposed(store: store) else { return 0 }
        return resolvedSubItemHeaders(store: store).count
    }

    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        let items = resolvedSubItemHeaders(store: store)
        guard items.indices.contains(index) else { return nil }
        return items[index].id
    }

    public func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        let items = resolvedSubItemHeaders(store: store)
        guard items.indices.contains(index) else { return nil }
        return items[index].title
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        guard state.isDecomposed else { return [] }
        let allEvents = effectiveEvents(store: context.store)
        guard !allEvents.isEmpty else { return [] }

        _ = state.lastAlertTick // Observable heartbeat trigger so SwiftUI live-updates when background tick fires
        let now = Date()
        let leadTime = state.alertLeadTime

        let sortedEvents = CalendarPluginState.orderedForRail(allEvents, scope: state.scope, now: now)
        let upNext = CalendarPluginState.resolveUpNextEvent(in: allEvents, scope: state.scope, now: now)

        let maxLimit = max(state.maxRailEvents, 2)

        var visibleEvents: [CalendarEventItem]
        var remainingCount: Int = 0

        if sortedEvents.count > maxLimit {
            let primaryCount = max(maxLimit - 1, 0)
            let visible = Array(sortedEvents.prefix(primaryCount))
            let overflow = Array(sortedEvents.dropFirst(primaryCount))
            visibleEvents = visible
            remainingCount = overflow.count
        } else {
            visibleEvents = sortedEvents
        }

        var subItems = visibleEvents.map { event in
            let isUpNext = event.id == upNext?.id
            let isPast = event.endTime < now
            let isOngoing = event.isOngoing
            let isImminent = event.isImminent(leadTime: leadTime, now: now)
            let isAcknowledged = state.isAlertAcknowledged(id: event.id) || context.store.isAlertAcknowledged(id: event.id)
            let isAlerting = (isOngoing || isImminent) && !isAcknowledged
            let itemState: RailItemActivityState = isOngoing ? .ongoing : (isAlerting ? .alerting : (isPast ? .inactive : .normal))
            let eventColor = event.colorHex.flatMap { Color(hex: $0) } ?? context.accentColor
            let proximityColor = CalendarUpNextStyle.color(
                for: event,
                now: now,
                normalColor: eventColor
            )
            let badgeText: String? = {
                if isUpNext {
                    return CalendarPluginState.countdownText(for: event, now: now)
                } else if isOngoing {
                    return "calendar.status.now".localized
                } else if isImminent {
                    return String(format: "calendar.status.inMinutes".localized, max(Int(ceil(event.startTime.timeIntervalSince(now) / 60.0)), 1))
                } else if isPast {
                    return "calendar.status.ended".localized
                }
                return nil
            }()
            // The card header has room for one live line under the title; the
            // shortest chip has no body at all, so the time and place live here.
            let place = (event.location.isEmpty || event.location == "Apple Calendar") ? "" : " · \(event.location)"
            return PurahPluginSubItem(
                id: event.id,
                title: event.title,
                subtitle: event.timeRangeLabel + place,
                systemIcon: "calendar",
                badge: badgeText,
                state: itemState,
                gaugeRatio: nil,
                gaugeStyle: .none,
                tintColorHex: isUpNext ? (proximityColor.toHex() ?? event.colorHex) : event.colorHex,
                isPinned: context.isItemPinned(event.id)
            )
        }

        if remainingCount > 0 {
            let isPinned = context.isItemPinned("calendar_more_events")
            let moreTitle = String(format: "calendar.overview.moreEvents".localized, remainingCount)
            subItems.append(
                PurahPluginSubItem(
                    id: "calendar_more_events",
                    title: moreTitle,
                    subtitle: "calendar.overview.title".localized,
                    systemIcon: "ellipsis.circle.fill",
                    badge: "\(remainingCount)",
                    state: .normal,
                    gaugeRatio: nil,
                    gaugeStyle: .none,
                    tintColorHex: "#FF9F0A",
                    isPinned: isPinned
                )
            )
        }

        return subItems
    }

    /// "+N" overview content: only what the rail does NOT already display,
    /// ordered by the shared now-anchored comparator so the drawer continues
    /// the rail's flow. The host supplies the shared shell.
    public func makeOverviewDrawerContent(context: PurahPluginContext) -> AnyView? {
        let railIDs = context.visibleSubItemIds
        let overflow = effectiveEvents(store: context.store)
            .filter { !railIDs.contains($0.id) }
            .sorted(by: CalendarOrdering.railComparator(now: Date()))
        return AnyView(
            CalendarAgendaOverviewDrawerView(
                events: overflow,
                edge: context.edge,
                store: context.store
            )
        )
    }

    public func makeSteppedDrawerContent(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId) else { return nil }
        let events = effectiveEvents(store: context.store)
        guard let event = events.first(where: { $0.id == subItemId }) else { return nil }
        let notes = (event.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let location = event.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLocation = !location.isEmpty && location != "Apple Calendar"
        let hasCalendar = !event.calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !notes.isEmpty || hasLocation || hasCalendar || event.isOngoing || event.url != nil else {
            return nil
        }
        return AnyView(
            CalendarSteppedBodyView(
                event: event,
                availableHeight: context.slotHeight,
                store: context.store
            )
        )
    }

    /// The chip's row already says title, status, time and place; a body is
    /// only worth drawing once it can hold the progress bar and notes.
    public func steppedDrawerMinimumBodyHeight(subItemId: String) -> CGFloat { 54.0 }

    /// Join / open in Calendar, at the end of the chip's row. The event's own
    /// action cannot live in the body: a 40pt chip's row is the whole card.
    public func makeSteppedRowAccessory(subItemId: String, context: PurahPluginContext) -> AnyView? {
        guard !PurahPluginSubItem.isMoreItemsID(subItemId) else { return nil }
        let events = effectiveEvents(store: context.store)
        guard let event = events.first(where: { $0.id == subItemId }) else { return nil }
        return AnyView(
            CalendarSteppedRowAccessory(
                event: event,
                rowScale: PurahSteppedCardMetrics.rowScale(cardHeight: context.slotHeight),
                store: context.store
            )
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
        )
    }

    /// Builds a structured text handoff payload for a calendar event so users can
    /// send event title, time, location, meeting link, and notes to AI, Notes,
    /// Clipboard, Todos, or any other enabled pod.
    public static func handoffPayload(for event: CalendarEventItem) -> PurahHandoffPayload {
        var lines: [String] = [event.title]
        let dateText = event.startTime.formatted(.dateTime.year().month(.abbreviated).day().weekday(.abbreviated))
        let timeSummary = event.isAllDay ? "\(dateText) · \("calendar.allDay".localized)" : "\(dateText) · \(event.timeRangeLabel)"
        lines.append(timeSummary)

        let calendarName = event.calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !calendarName.isEmpty {
            lines.append("Calendar: \(calendarName)")
        }

        let location = event.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !location.isEmpty && location != "Apple Calendar" {
            lines.append("Location: \(location)")
        }

        if let url = event.url {
            lines.append("Link: \(url.absoluteString)")
        }

        let notes = (event.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty {
            lines.append("")
            lines.append(notes)
        }

        return PurahHandoffPayload(
            kind: .text,
            text: lines.joined(separator: "\n"),
            title: event.title,
            sourcePluginId: "calendar"
        )
    }
}

// MARK: - Ambient rail expression

enum CalendarUpNextStyle {
    /// Inverted deadlines are inclusive at their boundary. `danger` is a hair
    /// below ten so exactly 10m remains amber, while anything under 10m alerts.
    static let proximityThreshold = PurahTelemetryThreshold(
        warning: 30,
        danger: 9.999_999,
        isInverted: true
    )

    static func minutesUntilStart(for event: CalendarEventItem, now: Date) -> Double {
        if event.startTime <= now && now < event.endTime { return 0 }
        return max(event.startTime.timeIntervalSince(now) / 60.0, 0)
    }

    static func status(for event: CalendarEventItem, now: Date) -> TelemetryStatusLevel {
        proximityThreshold.status(for: minutesUntilStart(for: event, now: now))
    }

    static func color(
        for event: CalendarEventItem,
        now: Date,
        normalColor: Color
    ) -> Color {
        PurahTelemetryMetricResolver.color(
            for: minutesUntilStart(for: event, now: now),
            threshold: proximityThreshold,
            normalColor: normalColor
        )
    }
}

// MARK: - Calendar settings

public struct CalendarPluginSettingsView: View {
    public let state: CalendarPluginState
    public let store: PurahWorkspaceStore

    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(state: CalendarPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "calendar") as? CalendarPlugin)?.state ?? CalendarPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 14) {
            // 0. Sample Calendar Notice (if not connected)
            if !state.isUsingRealCalendar || PermissionManager.shared.calendarStatus != .authorized {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(tokens.warningAccent)
                        .font(.subheadline)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("calendar.sampleBanner".localized)
                            .font(tokens.bodyFont(size: 11, weight: .bold))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("calendar.connectPrompt".localized)
                            .font(tokens.bodyFont(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    Spacer()
                    let isDenied = PermissionManager.shared.calendarStatus == .denied
                        || PermissionManager.shared.calendarStatus == .restricted
                    Button {
                        if isDenied {
                            PermissionManager.shared.openSystemSettings(for: "Privacy_Calendars")
                        } else {
                            Task {
                                let granted = await PermissionManager.shared.requestCalendarAccess()
                                if granted {
                                    state.syncEvents(into: store)
                                    SystemCalendarSyncService.shared.syncEvents(into: store)
                                } else if PermissionManager.shared.calendarStatus == .denied {
                                    PermissionManager.shared.openSystemSettings(for: "Privacy_Calendars")
                                }
                            }
                        }
                    } label: {
                        Text(isDenied ? "permissions.row.openSettings".localized : "calendar.connect".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                            .foregroundColor(tokens.warningAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                    }
                    .buttonStyle(TactileKeycapButtonStyle(
                        cornerRadius: controlRadius,
                        fillColor: tokens.warningAccent.opacity(0.16),
                        borderColor: tokens.warningAccent.opacity(0.45)
                    ))
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .fill(tokens.warningAccent.opacity(0.08))
                )
                .liquidCardBackground(cornerRadius: cardRadius, strokeColor: tokens.warningAccent.opacity(0.45))
            }

            // Card 1: Timeline Overflow & Rail Capacity
            PurahPluginSettingsCard(
                title: "Timeline Overflow & Rail Capacity",
                subtitle: "Display density, time window, and overflow strategy",
                icon: "calendar",
                iconColor: tokens.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    // Calendar Scope
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("calendar.scope".localized)
                                .font(tokens.bodyFont(size: 11.5, weight: .medium))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Spacer()
                            Text(state.scope.title)
                                .font(tokens.monoFont(size: 10, weight: .bold))
                                .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                        }

                        PurahThemedSegmentedPicker(
                            options: Array(CalendarTimeScope.allCases),
                            selection: Binding(
                                get: { state.scope },
                                set: { scope in
                                    state.scope = scope
                                    state.save()
                                    store.calendarScope = scope
                                    state.syncEvents(into: store)
                                }
                            ),
                            titleForOption: \.title
                        )
                    }

                    let isStacked = store.isInSharedMajorPod(podId: "calendar")

                    if !isStacked && state.isDecomposed {
                        PurahThemedSliderRow(
                            title: "calendar.maxRailEvents".localized,
                            subtitle: "calendar.maxRailEvents.desc".localized,
                            value: Binding(
                                get: { Double(state.maxRailEvents) },
                                set: {
                                    state.maxRailEvents = Int($0)
                                    state.save()
                                    store.calendarMaxRailEvents = Int($0)
                                    store.savePersistentState()
                                    store.invalidateLayoutCache()
                                    store.onWindowsRebuildNeeded?()
                                }
                            ),
                            range: 2...6,
                            step: 1,
                            valueBadgeText: String(format: "calendar.eventCount".localized, state.maxRailEvents)
                        )
                        .padding(10)
                        .purahRecessedWell(cornerRadius: cardRadius)
                    }
                }
            }

            // Card 2: Per-Calendar Visibility Filters
            PurahPluginSettingsCard(
                title: "calendar.filter.settingsTitle".localized,
                subtitle: "calendar.filter.settingsSubtitle".localized,
                icon: "line.3.horizontal.decrease.circle.fill",
                iconColor: tokens.primaryAccent
            ) {
                CalendarVisibilityFilterSettingsSection(state: state, store: store)
            }

            // Card 3: Advance Notice
            //
            // Only calendar behaviour lives here. The edge style and the
            // notification channels moved to the Alerts card, where every other
            // pod's live — a plugin page carrying its own copy is how the two
            // could disagree.
            PurahPluginSettingsCard(
                title: "calendar.advanceNotice.title".localized,
                subtitle: "calendar.advanceNotice.subtitle".localized,
                icon: "bell.badge.fill",
                iconColor: tokens.warningAccent
            ) {
                PurahSettingPillPickerRow(
                    title: "calendar.alert.advanceNotice".localized,
                    badgeText: state.alertLeadTime.localizedDisplayName,
                    options: Array(CalendarAlertLeadTime.allCases),
                    selection: Binding(
                        get: { state.alertLeadTime },
                        set: { lead in
                            state.alertLeadTime = lead
                            state.save()
                            state.checkUpcomingAlerts(store: store)
                        }
                    ),
                    titleForOption: \.localizedDisplayName
                )
            }
        }
    }
}

private struct CalendarVisibilityFilterSettingsSection: View {
    let state: CalendarPluginState
    let store: PurahWorkspaceStore
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    var body: some View {
        let calendars = state.filterableCalendars
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let cardRadius = CGFloat(tokens.geometry.cardRadius)

        VStack(alignment: .leading, spacing: 8) {
            if calendars.isEmpty {
                Text("calendar.filter.empty".localized)
                    .font(tokens.bodyFont(size: 10.5, weight: .regular))
                    .foregroundColor(tokens.hudSecondaryInk)
            } else {
                VStack(spacing: 6) {
                    ForEach(calendars) { cal in
                        let isVisible = !state.isCalendarHidden(cal.id)
                        let calColor = cal.colorHex.map { Color(hex: $0) } ?? tokens.primaryAccent
                        HStack(spacing: 8) {
                            Circle()
                                .fill(calColor)
                                .frame(width: 8, height: 8)

                            Text(cal.title)
                                .font(tokens.bodyFont(size: 11, weight: .semibold))
                                .foregroundColor(isVisible ? tokens.hudPrimaryInk : tokens.hudSecondaryInk)
                                .lineLimit(1)

                            if cal.isSubscribed {
                                Text("calendar.filter.subscribed".localized)
                                    .font(tokens.monoFont(size: 8.5, weight: .semibold))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(tokens.controlFill)
                                    .clipShape(Capsule())
                            }

                            Spacer(minLength: 6)

                            PurahThemedToggle(
                                isOn: Binding(
                                    get: { !state.isCalendarHidden(cal.id) },
                                    set: { visible in
                                        state.setCalendarHidden(!visible, identifier: cal.id, store: store)
                                    }
                                ),
                                accentColor: calColor,
                                accessibilityLabel: cal.title,
                                helpText: String(format: "calendar.filter.toggleHelp".localized, cal.title)
                            )
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .purahRecessedWell(cornerRadius: cardRadius)
                    }
                }
            }

            if !state.hiddenCalendarIdentifiers.isEmpty {
                HStack {
                    Spacer()
                    Button {
                        state.showAllCalendars(store: store)
                    } label: {
                        Text("calendar.filter.showAll".localized)
                            .font(tokens.bodyFont(size: 10, weight: .semibold))
                            .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(TactileKeycapButtonStyle(
                        cornerRadius: controlRadius,
                        fillColor: tokens.primaryAccent.opacity(0.12),
                        borderColor: tokens.primaryAccent.opacity(0.35)
                    ))
                }
            }
        }
        .onAppear {
            state.refreshAvailableCalendars()
        }
    }
}

