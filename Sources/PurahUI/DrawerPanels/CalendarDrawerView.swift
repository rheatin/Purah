// Sources/PurahUI/DrawerPanels/CalendarDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct CalendarDrawerView: View {
    public let state: CalendarPluginState
    public let store: PurahWorkspaceStore
    @State private var activeIndex: Int = 0
    @State private var agendaAnchorID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var podColor: Color {
        palette.podInkColor(for: "calendar", colorScheme: colorScheme) // Coral red-orange for calendar
    }

    public init(state: CalendarPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "calendar") as? CalendarPlugin)?.state ?? CalendarPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        Group {
            if state.events.isEmpty {
                emptyStateView()
            } else if let activeEvent = state.events.first(where: { $0.id == store.activeDrawerItemId }) {
                // Single event drawer mode
                singleEventCard(event: activeEvent)
                    .padding(.horizontal, 7)
                    .padding(.top, 5)
                    .padding(.bottom, 6)
            } else {
                // Full agenda event schedule list
                agendaListView()
            }
        }
        .task {
            state.syncEvents(into: store)
        }
    }

    // MARK: - Single Event Drawer View
    @ViewBuilder
    private func singleEventCard(event: CalendarEventItem) -> some View {
        let isPast = event.isPast
        let isOngoing = event.isOngoing
        let isImminent = event.isImminent(leadTime: state.alertLeadTime)
        let minsUntilStart = max(Int(ceil(event.startTime.timeIntervalSince(Date()) / 60.0)), 1)
        let isAcknowledged = state.isAlertAcknowledged(id: event.id) || store.isAlertAcknowledged(id: event.id)
        let isAlerting = (isOngoing || isImminent)
            && store.isAlertChannelEnabled(.railEffect, forPodId: "calendar")
            && !isAcknowledged
        let calColor: Color = {
            if let hex = event.colorHex {
                return Color(hex: hex)
            }
            return podColor
        }()

        HStack(alignment: .top, spacing: 8) {
            if isAlerting && !reduceMotion {
                ZStack {
                    Circle()
                        .stroke(isImminent && !isOngoing ? tokens.warningAccent : podColor, lineWidth: 1.2)
                        .phaseAnimator([0.0, 1.0]) { view, phase in
                            view
                                .scaleEffect(1.0 + phase * 0.85)
                                .opacity(0.65 * (1.0 - phase))
                        } animation: { _ in
                            .easeInOut(duration: 1.4).repeatForever(autoreverses: false)
                        }
                    Circle()
                        .fill(isImminent && !isOngoing ? tokens.warningAccent : podColor)
                        .frame(width: 7, height: 7)
                        .shadow(color: (isImminent && !isOngoing ? tokens.warningAccent : podColor).opacity(0.8), radius: 3)
                }
                .frame(width: 14, height: 14)
                .padding(.top, 2)
            } else if isPast {
                Circle()
                    .fill(tokens.hudSecondaryInk.opacity(0.25))
                    .frame(width: 7, height: 7)
                    .padding(.top, 4)
            } else if isImminent {
                Circle()
                    .fill(tokens.warningAccent)
                    .frame(width: 7, height: 7)
                    .shadow(color: tokens.warningAccent.opacity(0.6), radius: 3)
                    .padding(.top, 4)
            } else {
                Circle()
                    .fill(podColor)
                    .frame(width: 7, height: 7)
                    .padding(.top, 4)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Button {
                        openInSystemCalendar(event: event)
                    } label: {
                        Text(event.title)
                            .font(tokens.bodyFont(size: 12, weight: isOngoing ? .bold : .semibold))
                            .strikethrough(isPast, color: tokens.hudSecondaryInk.opacity(0.65))
                            .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.55) : tokens.hudPrimaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(1)
                    .help("help.openInAppleCalendar".localized)
                    .accessibilityLabel("help.openInAppleCalendar".localized)

                    if isOngoing {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(calColor.highContrastInk)
                                .frame(width: 3.5, height: 3.5)
                            Text("calendar.status.now".localized)
                                .font(tokens.bodyFont(size: 8, weight: .heavy))
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(calColor))
                        .foregroundColor(calColor.highContrastInk)
                        .shadow(color: calColor.opacity(0.6), radius: 3)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    } else if isImminent {
                        HStack(spacing: 2.5) {
                            Image(systemName: "clock.fill")
                                .font(.system(size: 7, weight: .bold))
                            Text(String(format: "calendar.status.inMinutes".localized, minsUntilStart))
                                .font(tokens.bodyFont(size: 8, weight: .heavy))
                        }
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(tokens.warningAccent))
                        .foregroundColor(tokens.warningAccent.highContrastInk)
                        .shadow(color: tokens.warningAccent.opacity(0.45), radius: 3)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    } else if isPast {
                        HStack(spacing: 2.5) {
                            Image(systemName: "checkmark")
                            Text("calendar.status.ended".localized)
                        }
                        .font(tokens.bodyFont(size: 7.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.6))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.hudPrimaryInk.opacity(0.04)))
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    }

                    Spacer(minLength: 4)

                    // Video meeting capsule button
                    if let url = event.url {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "video.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text("calendar.action.join".localized)
                                    .font(tokens.bodyFont(size: 10, weight: .bold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(podColor)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [tokens.innerSpecularBorder, Color.clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        ),
                                        lineWidth: 0.75
                                    )
                            )
                            .foregroundColor(podColor.contrastingSolidInk)
                            .modifier(OptionalGlow(color: podColor, enabled: isOngoing || isAlerting))
                        }
                        .buttonStyle(.tactile)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                        .help(String(format: "help.openLink".localized, url.absoluteString))
                        .accessibilityLabel(String(format: "help.openLink".localized, url.absoluteString))
                    }
                }

                HStack(spacing: 6) {
                    Text(event.timeRangeLabel)
                        .font(palette.fontMono)
                        .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Text("·")
                        .foregroundColor(tokens.hudSecondaryInk)

                    HStack(spacing: 3) {
                        Circle()
                            .fill(calColor)
                            .frame(width: 4.5, height: 4.5)
                        Text(event.calendarTitle)
                            .purahBadge(size: 8, weight: .bold)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(calColor.opacity(isPast ? 0.08 : 0.16))
                    .foregroundColor(calColor.opacity(isPast ? 0.45 : 1.0))
                    .cornerRadius(3)
                    .fixedSize(horizontal: true, vertical: false)

                    if !event.location.isEmpty && event.location != "Apple Calendar" {
                        Text(event.location)
                            .font(.system(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                if isOngoing {
                    eventProgressBar(calColor: calColor)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Group {
                if isOngoing {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                        .fill(calColor.opacity(0.11))
                } else if isImminent {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                        .fill(tokens.warningAccent.opacity(0.09))
                }
            }
        )
        .liquidCardBackground(strokeColor: isOngoing ? calColor.opacity(0.90) : (isImminent ? tokens.warningAccent.opacity(0.85) : (isPast ? tokens.cardBorder.opacity(0.15) : podColor.opacity(isAlerting ? 1.0 : 0.8))))
        .opacity(isPast ? 0.55 : 1.0)
        .onAppear {
            if event.isOngoing || event.isImminent {
                state.acknowledgeAlert(id: event.id)
                store.acknowledgeAlert(id: event.id)
            }
        }
    }

    @ViewBuilder
    private func eventProgressBar(event: CalendarEventItem? = nil, calColor: Color) -> some View {
        let resolvedEvent = event ?? state.events.first(where: { $0.id == store.activeDrawerItemId })
        if let resolvedEvent {
            let totalDuration = max(resolvedEvent.endTime.timeIntervalSince(resolvedEvent.startTime), 60.0)
            let elapsed = max(Date().timeIntervalSince(resolvedEvent.startTime), 0.0)
            let progress = min(max(elapsed / totalDuration, 0.0), 1.0)
            let remainingMins = max(Int(ceil(resolvedEvent.endTime.timeIntervalSince(Date()) / 60.0)), 0)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    HStack(spacing: 3.5) {
                        Circle().fill(calColor).frame(width: 3.5, height: 3.5)
                        Text("calendar.inProgress".localized)
                            .purahCaption(size: 8.5)
                            .foregroundColor(calColor)
                    }
                    Spacer()
                    Text(String(format: "calendar.remainingMinutes".localized, remainingMins))
                        .font(palette.fontMono)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(calColor.opacity(0.18))
                        Capsule().fill(calColor)
                            .frame(width: max(geo.size.width * CGFloat(progress), 6.0))
                    }
                }
                .frame(height: 3.5)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Empty State View
    @ViewBuilder
    private func emptyStateView() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // A stack's drawer is exactly as tall as the shelf it slid out of,
            // and on a shared pod that can be shorter than this composition
            // needs (the footer buttons used to be cut off by the card's
            // bottom edge). Centred while it fits, scrollable when it does not.
            GeometryReader { geo in
                PurahScrollableBody(indicators: .automatic) {
                    emptyStateContent
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: geo.size.height, alignment: .center)
                }
            }
        }
    }

    private var emptyStateContent: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 26))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.55))

            VStack(spacing: 3) {
                Text("calendar.empty.title".localized)
                    .font(tokens.bodyFont(size: 12, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)

                Text(String(format: "calendar.scopeValue".localized, state.scope.title))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(podColor.opacity(0.85))
            }

            // Inline Scope Selector Pills
            HStack(spacing: 4) {
                ForEach(CalendarTimeScope.allCases) { scopeCase in
                    let isSelected = state.scope == scopeCase
                    Button {
                        withAnimation(PurahMotionPolicy.tabSwitch) {
                            state.scope = scopeCase
                            state.save()
                            store.calendarScope = scopeCase
                            state.syncEvents(into: store)
                        }
                    } label: {
                        Text(scopeCase.title)
                            .font(tokens.bodyFont(size: 9, weight: isSelected ? .bold : .medium))
                            .foregroundColor(isSelected ? tokens.hudPrimaryInk : tokens.hudSecondaryInk)
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(isSelected ? podColor.opacity(0.22) : tokens.controlFill)
                            )
                            .overlay(
                                Capsule()
                                    .stroke(isSelected ? podColor.opacity(0.45) : tokens.cardBorder.opacity(0.8), lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.vertical, 2)

            HStack(spacing: 8) {
                Button {
                    openInSystemCalendar()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                            .font(.system(size: 9))
                        Text("calendar.openCalendar".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(tokens.controlFill))
                    .overlay(
                        Capsule()
                            .stroke(tokens.cardBorder, lineWidth: 0.8)
                    )
                }
                .buttonStyle(.tactile)
                .fixedSize(horizontal: true, vertical: false)

                Button {
                    state.loadSampleEvents(into: store)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar.badge.plus")
                            .font(.system(size: 9))
                        Text("calendar.loadSampleEvents".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(podColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(podColor.opacity(0.12)))
                    .overlay(
                        Capsule()
                            .stroke(podColor.opacity(0.35), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.tactile)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    // MARK: - Full Agenda Event List (Chrono Timeline View)
    @ViewBuilder
    private func agendaListView() -> some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 2) {
            if let upNext = observedUpNext(at: now) {
                nextUpRow(event: upNext, now: now)
                    .padding(.horizontal, 7)
                    .padding(.top, 5)
                    .padding(.bottom, 3)
            }

            // Chrono Event Cards — the viewport lands on "now" every open
            // A full agenda is a scrollable document; keep the indicators.
            PurahScrollableBody(indicators: .automatic) {
                LazyVStack(alignment: .leading, spacing: 6) {
                    // A day header only exists because that day has an event:
                    // an empty day never enters the list, so it can never draw
                    // a divider over nothing.
                    ForEach(Array(state.events.enumerated()), id: \.element.id) { index, event in
                        let isFirstOfDay = index == 0
                            || !Foundation.Calendar.current.isDate(
                                state.events[index - 1].startTime,
                                inSameDayAs: event.startTime
                            )
                        if isFirstOfDay {
                            dayDividerRow(for: event.startTime)
                        }
                        if event.id == nowLineEventID {
                            nowDividerRow()
                        }
                        agendaRow(event: event)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
            }
            .scrollPosition(id: $agendaAnchorID)
            .onAppear { anchorAgendaViewport() }
            .onChange(of: store.calendarScope) { anchorAgendaViewport() }
        }
    }

    private func observedUpNext(at now: Date) -> CalendarEventItem? {
        _ = state.lastAlertTick
        return state.resolveUpNextEvent(now: now)
    }

    @ViewBuilder
    private func nextUpRow(event: CalendarEventItem, now: Date) -> some View {
        let countdown = CalendarPluginState.countdownText(for: event, now: now)
        let eventColor = event.colorHex.flatMap { Color(hex: $0) } ?? podColor
        let urgencyColor = CalendarUpNextStyle.color(
            for: event,
            now: now,
            normalColor: eventColor
        )
        let actionTitle = event.url == nil
            ? "calendar.action.openInCalendar".localized
            : "calendar.action.join".localized
        let actionIcon = event.url == nil ? "calendar" : "video.fill"

        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text("calendar.upNext.title".localized)
                    .font(tokens.bodyFont(size: 8.5, weight: .heavy))
                    .foregroundColor(urgencyColor)
                    .textCase(.uppercase)

                Text(event.title)
                    .font(tokens.displayFont(size: 12.5, weight: .bold))
                    .tracking(tokens.titleTracking)
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 6) {
                    Text(event.timeRangeLabel)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)

                    Text(countdown)
                        .font(tokens.bodyFont(size: 8.5, weight: .heavy))
                        .foregroundColor(urgencyColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(urgencyColor.opacity(0.18)))
                        .fixedSize()
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            Button {
                if let url = event.url {
                    NSWorkspace.shared.open(url)
                } else {
                    launchAppleCalendar(at: event.startTime)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: actionIcon)
                        .font(.system(size: 9, weight: .bold))
                    Text(actionTitle)
                        .font(tokens.bodyFont(size: 9.5, weight: .bold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(podColor)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [tokens.innerSpecularBorder, Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
                .foregroundColor(podColor.contrastingSolidInk)
            }
            .buttonStyle(.tactile)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
            .help(actionTitle)
            .accessibilityLabel(actionTitle)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .fill(urgencyColor.opacity(0.09))
        )
        .liquidCardBackground(strokeColor: urgencyColor.opacity(0.55))
    }

    /// First event that has not ended — the "now" boundary in this list.
    private var nowLineEventID: String? {
        CalendarOrdering.recentAnchorID(in: state.events)
    }

    /// Lands the viewport on "now" with up to two ended rows visible above,
    /// so the present reads as a position on the timeline rather than a cut.
    private func anchorAgendaViewport() {
        guard let upcomingID = nowLineEventID,
              let upcomingIndex = state.events.firstIndex(where: { $0.id == upcomingID }) else {
            agendaAnchorID = state.events.first?.id
            return
        }
        if upcomingIndex >= 2 {
            agendaAnchorID = state.events[upcomingIndex - 2].id
        } else {
            agendaAnchorID = state.events.first?.id
        }
    }

    /// The line that says which day the rows below belong to. Without one, a
    /// multi-day agenda was an undifferentiated run of "09:00 …".
    @ViewBuilder
    private func dayDividerRow(for date: Date) -> some View {
        let calendar = Foundation.Calendar.current
        let dayText = date.formatted(.dateTime.month(.abbreviated).day().weekday(.abbreviated))
        let label: String = {
            if calendar.isDateInToday(date) { return "\(("calendar.day.today".localized)) · \(dayText)" }
            if calendar.isDateInTomorrow(date) { return "\(("calendar.day.tomorrow".localized)) · \(dayText)" }
            return dayText
        }()

        HStack(spacing: 6) {
            Text(label)
                .font(tokens.bodyFont(size: 8.5, weight: .bold))
                .foregroundColor(podColor.opacity(0.9))
                .fixedSize()
            Rectangle()
                .fill(tokens.cardBorder.opacity(0.30))
                .frame(height: 1)
        }
        .padding(.top, 3)
    }

    @ViewBuilder
    private func nowDividerRow() -> some View {
        HStack(spacing: 6) {
            Rectangle()
                .fill(tokens.warningAccent.opacity(0.55))
                .frame(height: 1)
            Text("calendar.status.now".localized)
                .font(tokens.bodyFont(size: 8.5, weight: .bold))
                .foregroundColor(tokens.warningAccent)
                .fixedSize()
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func agendaRow(event: CalendarEventItem) -> some View {
        let isPast = event.isPast
        let isOngoing = event.isOngoing
        let isImminent = event.isImminent(leadTime: state.alertLeadTime)
        let minsUntilStart = max(Int(ceil(event.startTime.timeIntervalSince(Date()) / 60.0)), 1)
        let calColor = event.colorHex.flatMap { Color(hex: $0) } ?? podColor

        HStack(spacing: 10) {
            // Left Time Column (width: 44)
            VStack(alignment: .trailing, spacing: 1.5) {
                if event.isAllDay {
                    Text("calendar.allDay".localized)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudPrimaryInk)
                } else {
                    Text(event.startTime.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudPrimaryInk)
                    Text(event.endTime.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                        .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.35) : tokens.hudSecondaryInk)
                }
            }
            .frame(width: 44, alignment: .trailing)

            // Vertical Color Accent Bar
            if isPast {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(tokens.hudSecondaryInk.opacity(0.25))
                    .frame(width: 2.5, height: 26)
            } else if isOngoing {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(calColor)
                    .frame(width: 4, height: 30)
                    .shadow(color: calColor.opacity(0.7), radius: 4)
            } else if isImminent {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(tokens.warningAccent)
                    .frame(width: 4, height: 30)
                    .shadow(color: tokens.warningAccent.opacity(0.6), radius: 3)
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(calColor)
                    .frame(width: 3, height: 28)
            }

            // Middle Info Column
            VStack(alignment: .leading, spacing: 2.5) {
                Text(event.title)
                    .font(tokens.bodyFont(size: 11.5, weight: isOngoing ? .bold : .semibold))
                    .strikethrough(isPast, color: tokens.hudSecondaryInk.opacity(0.65))
                    .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.55) : tokens.hudPrimaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 6) {
                    Text(event.calendarTitle)
                        .font(tokens.bodyFont(size: 8, weight: .bold))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(calColor.opacity(isPast ? 0.10 : 0.16))
                        .foregroundColor(calColor.opacity(isPast ? 0.6 : 1.0))
                        .cornerRadius(3)
                        .lineLimit(1)

                    if !event.location.isEmpty && event.location != "Apple Calendar" {
                        HStack(spacing: 2.5) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.system(size: 7.5))
                            Text(event.location)
                                .font(.system(size: 8.5))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundColor(tokens.hudSecondaryInk)
                    }
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            // Right Status / Action Column
            HStack(spacing: 5) {
                if isOngoing {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(calColor.highContrastInk)
                            .frame(width: 3.5, height: 3.5)
                        Text("calendar.status.now".localized)
                        .font(tokens.bodyFont(size: 8, weight: .heavy))
                    }
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(calColor))
                    .foregroundColor(calColor.highContrastInk)
                    .shadow(color: calColor.opacity(0.55), radius: 3)
                    .fixedSize()
                } else if isImminent {
                    HStack(spacing: 2.5) {
                        Image(systemName: "clock.fill")
                            .font(.system(size: 7, weight: .bold))
                        Text(String(format: "calendar.status.inMinutes".localized, minsUntilStart))
                            .font(tokens.bodyFont(size: 8, weight: .heavy))
                    }
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(tokens.warningAccent))
                    .foregroundColor(tokens.warningAccent.highContrastInk)
                    .shadow(color: tokens.warningAccent.opacity(0.45), radius: 3)
                    .fixedSize()
                } else if isPast {
                    HStack(spacing: 2.5) {
                        Image(systemName: "checkmark")
                        Text("calendar.status.ended".localized)
                    }
                    .font(tokens.bodyFont(size: 7.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.6))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(tokens.hudPrimaryInk.opacity(0.04)))
                    .fixedSize()
                }

                if let url = event.url {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "video.fill")
                                .font(.system(size: 7.5, weight: .bold))
                            Text("calendar.action.join".localized)
                                .font(tokens.bodyFont(size: 8.5, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(podColor.opacity(0.20))
                        .foregroundColor(podColor)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    }
                    .buttonStyle(.tactile)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(2)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(2)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            Group {
                if isOngoing {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                        .fill(calColor.opacity(0.11))
                } else if isImminent {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                        .fill(tokens.warningAccent.opacity(0.09))
                }
            }
        )
        .liquidCardBackground(strokeColor: isOngoing ? calColor.opacity(0.90) : (isImminent ? tokens.warningAccent.opacity(0.85) : (isPast ? tokens.cardBorder.opacity(0.15) : tokens.cardBorder.opacity(0.32))))
        .opacity(isPast ? 0.55 : 1.0)
    }

}

internal func launchAppleCalendar(at date: Date? = nil) {
    if let calAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
        NSWorkspace.shared.openApplication(at: calAppURL, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    } else if let fallback = URL(string: "ical://") {
        NSWorkspace.shared.open(fallback)
    }

    let targetDate = date ?? Date()
    let calendar = Calendar.current
    let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: targetDate)
    let y = comps.year ?? 2026
    let m = comps.month ?? 1
    let d = comps.day ?? 1
    let h = comps.hour ?? 0
    let min = comps.minute ?? 0

    let script = """
    tell application "Calendar"
        activate
        switch view to day view
        set targetDate to (current date)
        set day of targetDate to 1
        set year of targetDate to \(y)
        set month of targetDate to \(m)
        set day of targetDate to \(d)
        set hours of targetDate to \(h)
        set minutes of targetDate to \(min)
        set seconds of targetDate to 0
        view calendar at targetDate
    end tell
    """
    DispatchQueue.global(qos: .userInteractive).async {
        var error: NSDictionary?
        if let appleScript = NSAppleScript(source: script) {
            appleScript.executeAndReturnError(&error)
        }
    }
}

fileprivate func openInSystemCalendar(event: CalendarEventItem? = nil) {
    launchAppleCalendar(at: event?.startTime)
}

// MARK: - Full Agenda Overview Drawer (+N More / Continuous Stream)
public struct CalendarAgendaOverviewDrawerView: View {
    public let events: [CalendarEventItem]
    public let edge: MountEdge
    public let store: PurahWorkspaceStore
    @State private var overviewAnchorID: String?

    /// Upcoming ascending, then ended descending — both sides hug "now".
    private var orderedBatches: (upcoming: [CalendarEventItem], ended: [CalendarEventItem]) {
        CalendarOrdering.splitByNow(events)
    }

    private var palette: ThemePalette { ThemeManager.shared.palette }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        events: [CalendarEventItem],
        edge: MountEdge,
        store: PurahWorkspaceStore
    ) {
        self.events = events
        self.edge = edge
        self.store = store
    }

    public var body: some View {
        let podColor = palette.podColor(for: "calendar")
        let batches = orderedBatches
        return PurahOverviewList(
            showsHeader: false,
            icon: "calendar.badge.clock",
            title: "calendar.overview.title".localized,
            count: events.count,
            accent: podColor,
            headerTrailing: sampleConnectHidden ? nil : {
                AnyView(
                    Button {
                        Task {
                            let granted = await PermissionManager.shared.requestCalendarAccess()
                            if granted {
                                SystemCalendarSyncService.shared.syncEvents(into: store)
                            }
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 8, weight: .semibold))
                            Text("calendar.sampleConnect".localized)
                                .font(tokens.bodyFont(size: 8, weight: .semibold))
                        }
                        .foregroundColor(tokens.warningAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(tokens.warningAccent.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                .stroke(tokens.warningAccent.opacity(0.35), lineWidth: 0.8)
                        )
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    }
                    .buttonStyle(.tactile)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("help.sampleCalendar".localized)
                    .accessibilityLabel("help.sampleCalendar".localized)
                )
            },
            showsBoundary: !batches.ended.isEmpty,
            boundaryTitle: "calendar.overview.pastBoundary".localized,
            boundaryColor: tokens.warningAccent,
            primary: {
                ForEach(batches.upcoming) { event in
                    agendaRow(event: event, podColor: podColor)
                }
            },
            secondary: {
                ForEach(batches.ended) { event in
                    agendaRow(event: event, podColor: podColor)
                }
            },
            footerCaption: store.calendarScope.title,
            actionIcon: "arrow.up.forward.app",
            actionTitle: "Apple Calendar",
            onAction: { launchAppleCalendar() },
            scrollAnchor: $overviewAnchorID
        )
        .purahContextMenu(
            [
                .item(PurahDropdownItem(
                    id: "calendar-configure",
                    title: String(format: "contextMenu.configure".localized, "Calendar"),
                    systemImage: "gearshape",
                    showsCheckmark: false,
                    action: { store.openPluginSettings(id: "calendar") }
                )),
                .separator("calendar-open-group"),
                .item(PurahDropdownItem(
                    id: "calendar-open",
                    title: "contextMenu.calendar.openInAppleCalendar".localized,
                    systemImage: "calendar",
                    showsCheckmark: false,
                    action: { openInSystemCalendar() }
                ))
            ],
            store: store
        )
    }

    /// Sample-mode connect prompt shows only before the system calendar is linked.
    private var sampleConnectHidden: Bool {
        store.isUsingRealCalendar && PermissionManager.shared.calendarStatus == .authorized
    }

    @ViewBuilder
    private func agendaRow(event: CalendarEventItem, podColor: Color) -> some View {
        let isPast = event.isPast
        let isOngoing = event.isOngoing
        let isImminent = event.isImminent(leadTime: store.calendarAlertLeadTime)
        let minsUntilStart = max(Int(ceil(event.startTime.timeIntervalSince(Date()) / 60.0)), 1)
        let calColor = event.colorHex.flatMap { Color(hex: $0) } ?? podColor

        HStack(spacing: 8) {
            // Left vertical accent bar
            if isPast {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(tokens.hudSecondaryInk.opacity(0.25))
                    .frame(width: 2.5, height: 26)
            } else if isOngoing {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(calColor)
                    .frame(width: 4, height: 30)
                    .shadow(color: calColor.opacity(0.7), radius: 4)
            } else if isImminent {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(tokens.warningAccent)
                    .frame(width: 4, height: 30)
                    .shadow(color: tokens.warningAccent.opacity(0.6), radius: 3)
            } else {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(calColor)
                    .frame(width: 3, height: 28)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(event.title)
                        .font(tokens.bodyFont(size: 11, weight: isOngoing ? .bold : .medium))
                        .strikethrough(isPast, color: tokens.hudSecondaryInk.opacity(0.65))
                        .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.55) : tokens.hudPrimaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    Spacer(minLength: 4)

                    if isOngoing {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(calColor.highContrastInk)
                                .frame(width: 3.5, height: 3.5)
                            Text("calendar.status.now".localized)
                                .font(tokens.bodyFont(size: 8, weight: .heavy))
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(calColor))
                        .foregroundColor(calColor.highContrastInk)
                        .shadow(color: calColor.opacity(0.55), radius: 3)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    } else if isImminent {
                        HStack(spacing: 2.5) {
                            Image(systemName: "clock.fill")
                                .font(.system(size: 7, weight: .bold))
                            Text(String(format: "calendar.status.inMinutes".localized, minsUntilStart))
                                .font(tokens.bodyFont(size: 8, weight: .heavy))
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.warningAccent))
                        .foregroundColor(tokens.warningAccent.highContrastInk)
                        .shadow(color: tokens.warningAccent.opacity(0.45), radius: 3)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    } else if isPast {
                        HStack(spacing: 2.5) {
                            Image(systemName: "checkmark")
                            Text("calendar.status.ended".localized)
                        }
                        .font(tokens.bodyFont(size: 7.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.6))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.hudPrimaryInk.opacity(0.04)))
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    }

                    if let url = event.url {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "video.fill")
                                    .font(.system(size: 7))
                                Text("calendar.action.join".localized)
                                    .font(.system(size: 8.5, weight: .bold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(podColor.opacity(0.18))
                            .foregroundColor(podColor)
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        }
                        .buttonStyle(.tactile)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                    }
                }

                HStack(spacing: 4) {
                    Text(event.timeRangeLabel)
                        .font(palette.fontMono)
                        .font(.system(size: 9))
                        .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudSecondaryInk)

                    if !event.location.isEmpty && event.location != "Apple Calendar" {
                        Text("·")
                            .foregroundColor(tokens.hudSecondaryInk)
                        Text(event.location)
                            .font(.system(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            Group {
                if isOngoing {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                        .fill(calColor.opacity(0.11))
                } else if isImminent {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                        .fill(tokens.warningAccent.opacity(0.09))
                }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .stroke(
                    isOngoing ? calColor.opacity(0.90) : (isImminent ? tokens.warningAccent.opacity(0.85) : (isPast ? tokens.cardBorder.opacity(0.15) : tokens.cardBorder.opacity(0.32))),
                    lineWidth: 0.8
                )
        )
        .opacity(isPast ? 0.55 : 1.0)
    }


    private func openInSystemCalendar(event: CalendarEventItem? = nil) {
        launchAppleCalendar(at: event?.startTime)
    }
}
