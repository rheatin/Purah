// Sources/PurahUI/DrawerPanels/CalendarDrawerView.swift
import SwiftUI
import AppKit
import PurahCore

public struct CalendarDrawerView: View {
    public let state: CalendarPluginState
    public let store: PurahWorkspaceStore
    @State private var agendaAnchorID: String?
    @State private var expandedEventID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var podAccent: Color {
        palette.podColor(for: "calendar", store: store)
    }

    private var podColor: Color {
        palette.podInkColor(for: "calendar", store: store, colorScheme: colorScheme) // Coral red-orange for calendar
    }

    private func swatchTint(_ hex: String?) -> Color {
        calendarSwatchTint(hex, fallback: podColor)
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
        VStack(alignment: .leading, spacing: 0) {
            if state.isShowingEventEditor {
                CalendarEventEditorPanel(
                    state: state,
                    store: store,
                    podAccent: podAccent,
                    podColor: podColor,
                    resolveColor: { swatchTint($0) }
                )
            } else {
                if state.isShowingCalendarFilter {
                    calendarFilterPanel()
                        .padding(.horizontal, 7)
                        .padding(.top, 5)
                        .padding(.bottom, 3)
                }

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
        }
        .task {
            if !state.events.isEmpty {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }
            state.syncEventsIfStale(into: store, minInterval: 15)
        }
    }

    // MARK: - In-Drawer Calendar Visibility Filter Panel
    @ViewBuilder
    private func calendarFilterPanel() -> some View {
        let calendars = state.filterableCalendars
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(podColor)
                Text("calendar.filter.title".localized)
                    .font(tokens.bodyFont(size: 10, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)

                Spacer()

                if !state.hiddenCalendarIdentifiers.isEmpty {
                    Button {
                        state.showAllCalendars(store: store)
                    } label: {
                        Text("calendar.filter.showAll".localized)
                            .font(tokens.bodyFont(size: 9, weight: .semibold))
                            .foregroundColor(podColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(podColor.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    }
                    .buttonStyle(.tactile)
                }

                Button {
                    state.isShowingCalendarFilter = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.tactile)
                .help("help.dismiss".localized)
                .accessibilityLabel("help.dismiss".localized)
            }

            if calendars.isEmpty {
                Text("calendar.filter.empty".localized)
                    .font(tokens.bodyFont(size: 9.5, weight: .regular))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.vertical, 2)
            } else {
                PurahScrollableBody {
                    VStack(spacing: 3.5) {
                        ForEach(calendars) { cal in
                            let isVisible = !state.isCalendarHidden(cal.id)
                            let toggleHelp = String(format: "calendar.filter.toggleHelp".localized, cal.title)
                            HStack(spacing: 6) {
                                Toggle(
                                    isOn: Binding(
                                        get: { !state.isCalendarHidden(cal.id) },
                                        set: { visible in
                                            state.setCalendarHidden(!visible, identifier: cal.id, store: store)
                                        }
                                    )
                                ) {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(swatchTint(cal.colorHex))
                                            .frame(width: 5.5, height: 5.5)
                                        Text(cal.title)
                                            .font(tokens.bodyFont(size: 10, weight: isVisible ? .semibold : .regular))
                                            .foregroundColor(isVisible ? tokens.hudPrimaryInk : tokens.hudSecondaryInk)
                                            .lineLimit(1)
                                    }
                                }
                                .toggleStyle(PurahCheckboxToggleStyle(helpText: toggleHelp))
                                .accessibilityLabel(cal.title)

                                Spacer(minLength: 4)

                                if cal.isSubscribed {
                                    Text("calendar.filter.subscribed".localized)
                                        .font(tokens.monoFont(size: 7.5, weight: .semibold))
                                        .foregroundColor(tokens.hudSecondaryInk)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .fill(isVisible ? tokens.controlFill.opacity(0.7) : Color.clear)
                            )
                        }
                    }
                }
                .frame(maxHeight: 112)
            }
        }
        .padding(7)
        .purahRecessedWell(cornerRadius: cardRadius)
        .onExitCommand {
            state.isShowingCalendarFilter = false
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
        let calColor = calendarSwatchTint(event.colorHex, fallback: podColor)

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
                        .font(tokens.monoFont(size: 10, weight: .medium))
                        .monospacedDigit()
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
                    .clipShape(RoundedRectangle(cornerRadius: min(CGFloat(tokens.geometry.controlRadius), 4), style: .continuous))
                    .fixedSize(horizontal: true, vertical: false)

                    if !event.location.isEmpty && event.location != "Apple Calendar" {
                        Text(event.location)
                            .font(tokens.bodyFont(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                if isOngoing {
                    eventProgressBar(calColor: calColor)
                }

                let trimmedNotes = (event.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedNotes.isEmpty {
                    Text(trimmedNotes)
                        .font(tokens.bodyFont(size: 9.5, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(3)
                        .lineSpacing(1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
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
        .purahContextMenu(store: store) {
            eventContextEntries(for: event)
        }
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
                        .font(tokens.monoFont(size: 8.5, weight: .medium))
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
        let calStatus = PermissionManager.shared.calendarStatus
        let isDenied = calStatus == .denied || calStatus == .restricted
        let allFiltered = state.allEventsHiddenByFilter

        return VStack(spacing: 8) {
            Image(systemName: allFiltered ? "line.3.horizontal.decrease.circle" : (isDenied ? "calendar.badge.exclamationmark" : "calendar.badge.clock"))
                .font(.system(size: 26))
                .foregroundColor(isDenied ? tokens.warningAccent.opacity(0.85) : tokens.hudSecondaryInk.opacity(0.55))

            VStack(spacing: 3) {
                Text(
                    allFiltered
                        ? UtilityPodCopy.text("calendar.empty.filteredOut", "All events hidden by filter")
                        : (isDenied ? UtilityPodCopy.text("calendar.permission.deniedTitle", "Calendar access is off") : "calendar.empty.title".localized)
                )
                    .font(tokens.bodyFont(size: 12, weight: .medium))
                    .foregroundColor(tokens.hudPrimaryInk)

                if allFiltered {
                    Text(UtilityPodCopy.format("calendar.empty.filteredDetail", "%d hidden in current range", state.hiddenEventCount))
                        .font(tokens.monoFont(size: 9.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                } else if isDenied {
                    Text(UtilityPodCopy.text("calendar.permission.deniedSubtitle", "Allow Full Calendar Access in System Settings to view and edit real events."))
                        .font(tokens.bodyFont(size: 9.5, weight: .regular))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                } else {
                    Text(String(format: "calendar.scopeValue".localized, state.scope.title))
                        .font(tokens.monoFont(size: 10, weight: .semibold))
                        .foregroundColor(podColor.opacity(0.85))
                }
            }

            if !isDenied && !allFiltered {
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
            }

            HStack(spacing: 8) {
                if !state.hiddenCalendarIdentifiers.isEmpty {
                    Button {
                        state.showAllCalendars(store: store)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "eye")
                                .font(.system(size: 9))
                            Text("calendar.filter.showAll".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(allFiltered ? podColor.contrastingSolidInk : podColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(allFiltered ? podColor : podColor.opacity(0.12)))
                        .overlay(
                            Capsule()
                                .stroke(podColor.opacity(allFiltered ? 0 : 0.35), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.tactile)
                    .fixedSize(horizontal: true, vertical: false)
                }

                if isDenied {
                    Button {
                        PermissionManager.shared.openSystemSettings(for: "Privacy_Calendars")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 9, weight: .bold))
                            Text("permissions.row.openSettings".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(tokens.warningAccent.contrastingSolidInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(tokens.warningAccent))
                    }
                    .buttonStyle(.tactile)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(UtilityPodCopy.text("calendar.permission.openSettingsHelp", "Open macOS Calendar Privacy Settings"))
                } else if !allFiltered {
                    Button {
                        state.openNewEventEditor()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 9, weight: .bold))
                            Text("calendar.action.newEvent".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(podColor.contrastingSolidInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(podColor))
                    }
                    .buttonStyle(.tactile)
                    .fixedSize(horizontal: true, vertical: false)
                }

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

                if !allFiltered && (!state.isUsingRealCalendar || calStatus != .authorized) {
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
    }

    // MARK: - Full Agenda Event List (Chrono Timeline View)
    @ViewBuilder
    private func agendaListView() -> some View {
        let now = Date()
        let calStatus = PermissionManager.shared.calendarStatus
        let showsSampleNotice = !state.isUsingRealCalendar && !calStatus.isGranted

        VStack(alignment: .leading, spacing: 2) {
            if showsSampleNotice {
                sampleCalendarNoticeBanner(status: calStatus)
                    .padding(.horizontal, 7)
                    .padding(.top, 5)
            }

            if let upNext = observedUpNext(at: now) {
                nextUpRow(event: upNext, now: now)
                    .padding(.horizontal, 7)
                    .padding(.top, showsSampleNotice ? 3 : 5)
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
    private func sampleCalendarNoticeBanner(status: AccessStatus) -> some View {
        let isDenied = status == .denied || status == .restricted
        let warningInk = tokens.warningAccent.adaptiveInk(for: colorScheme)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        HStack(spacing: 6) {
            Image(systemName: isDenied ? "lock.shield" : "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(warningInk)

            Text(isDenied ? UtilityPodCopy.text("calendar.permission.deniedTitle", "Calendar access is off") : "calendar.sampleBanner".localized)
                .font(tokens.bodyFont(size: 9, weight: .semibold))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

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
                    .font(tokens.bodyFont(size: 8.5, weight: .bold))
                    .foregroundColor(warningInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tokens.warningAccent.opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
            }
            .buttonStyle(.tactile)
            .fixedSize()
            .help(isDenied ? UtilityPodCopy.text("calendar.permission.openSettingsHelp", "Open macOS Calendar Privacy Settings") : "help.sampleCalendar".localized)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .fill(tokens.warningAccent.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                .strokeBorder(tokens.warningAccent.opacity(0.32), lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private func nextUpRow(event: CalendarEventItem, now: Date) -> some View {
        let countdown = CalendarPluginState.countdownText(for: event, now: now)
        let eventColor = swatchTint(event.colorHex)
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
                        .font(tokens.monoFont(size: 9, weight: .medium))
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
        .purahContextMenu(store: store) {
            eventContextEntries(for: event)
        }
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
        let calColor = calendarSwatchTint(event.colorHex, fallback: podColor)
        let trimmedNotes = (event.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isExpanded = expandedEventID == event.id
        let controlRadius = CGFloat(tokens.geometry.controlRadius)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                // Left Time Column (width: 44)
                VStack(alignment: .trailing, spacing: 1.5) {
                    if event.isAllDay {
                        Text("calendar.allDay".localized)
                            .font(tokens.monoFont(size: 9, weight: .bold))
                            .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudPrimaryInk)
                    } else {
                        Text(event.startTime.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                            .font(tokens.monoFont(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudPrimaryInk)
                        Text(event.endTime.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                            .font(tokens.monoFont(size: 8.5, weight: .medium))
                            .monospacedDigit()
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
                        .lineLimit(isExpanded ? 2 : 1)
                        .truncationMode(.tail)

                    HStack(spacing: 6) {
                        Text(event.calendarTitle)
                            .font(tokens.bodyFont(size: 8, weight: .bold))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(calColor.opacity(isPast ? 0.10 : 0.16))
                            .foregroundColor(calColor.opacity(isPast ? 0.6 : 1.0))
                            .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
                            .lineLimit(1)

                        if !event.location.isEmpty && event.location != "Apple Calendar" {
                            HStack(spacing: 2.5) {
                                Image(systemName: "mappin.and.ellipse")
                                    .font(.system(size: 7.5))
                                Text(event.location)
                                    .font(tokens.bodyFont(size: 8.5))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .foregroundColor(tokens.hudSecondaryInk)
                        }

                        if !trimmedNotes.isEmpty {
                            Image(systemName: "doc.text")
                                .font(.system(size: 7.5, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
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
                            .cornerRadius(controlRadius)
                        }
                        .buttonStyle(.tactile)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                        .help(String(format: "help.openLink".localized, url.absoluteString))
                        .accessibilityLabel(String(format: "help.openLink".localized, url.absoluteString))
                    }

                    Button {
                        state.openEditEventEditor(event)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.75))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("calendar.action.editEvent".localized)
                    .accessibilityLabel("calendar.action.editEvent".localized)
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(PurahMotionPolicy.microLight) {
                    expandedEventID = isExpanded ? nil : event.id
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    if !trimmedNotes.isEmpty {
                        Text(trimmedNotes)
                            .font(tokens.bodyFont(size: 9.5, weight: .regular))
                            .foregroundColor(tokens.hudPrimaryInk.opacity(0.84))
                            .lineSpacing(1.5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 6) {
                        if let url = event.url {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                                store.onToast?("handoff.copiedToClipboard".localized, "link")
                                store.triggerControlHaptic(.alignment)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "link")
                                        .font(.system(size: 8, weight: .semibold))
                                    Text(UtilityPodCopy.text("calendar.action.copyLink", "Copy Link"))
                                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                                }
                                .foregroundColor(podColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(podColor.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                            }
                            .buttonStyle(.tactile)
                        }

                        Button {
                            if let text = CalendarPlugin.handoffPayload(for: event).text {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(text, forType: .string)
                                store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                                store.triggerControlHaptic(.alignment)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 8, weight: .semibold))
                                Text("ai.action.copy".localized)
                                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                            }
                            .foregroundColor(tokens.hudSecondaryInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                        }
                        .buttonStyle(.tactile)

                        Button {
                            openInSystemCalendar(event: event)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.system(size: 8, weight: .semibold))
                                Text("calendar.openCalendar".localized)
                                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                            }
                            .foregroundColor(tokens.hudSecondaryInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                        }
                        .buttonStyle(.tactile)

                        Spacer(minLength: 0)
                    }
                }
                .padding(.leading, 54)
                .padding(.top, 2)
                .transition(.opacity)
            }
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
        .purahContextMenu(store: store) {
            eventContextEntries(for: event)
        }
    }

    private func eventContextEntries(for event: CalendarEventItem) -> [PurahDropdownEntry] {
        let payload = CalendarPlugin.handoffPayload(for: event)
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "calendar-edit-\(event.id)",
                title: "calendar.action.editEvent".localized,
                systemImage: "pencil",
                showsCheckmark: false,
                action: { state.openEditEventEditor(event) }
            )),
            .item(PurahDropdownItem(
                id: "calendar-open-\(event.id)",
                title: "calendar.action.openInCalendar".localized,
                systemImage: "calendar",
                showsCheckmark: false,
                action: { openInSystemCalendar(event: event) }
            )),
            .item(PurahDropdownItem(
                id: "calendar-copy-\(event.id)",
                title: "ai.action.copy".localized,
                systemImage: "doc.on.doc",
                showsCheckmark: false,
                action: {
                    if let text = payload.text {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                    }
                }
            ))
        ]
        if let url = event.url {
            entries.append(.item(PurahDropdownItem(
                id: "calendar-copy-link-\(event.id)",
                title: UtilityPodCopy.text("calendar.action.copyLink", "Copy Link"),
                systemImage: "link",
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    store.onToast?("handoff.copiedToClipboard".localized, "link")
                }
            )))
        }
        if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
            entries.append(.separator("calendar-handoff-sep-\(event.id)"))
            entries.append(sendTo)
        }
        entries.append(.separator("calendar-delete-group-\(event.id)"))
        entries.append(
            .item(PurahDropdownItem(
                id: "calendar-delete-\(event.id)",
                title: "calendar.action.deleteEvent".localized,
                systemImage: "trash",
                isDestructive: true,
                showsCheckmark: false,
                action: {
                    do {
                        try state.deleteEvent(event, store: store)
                        store.triggerControlHaptic(.levelChange)
                    } catch {
                        state.eventEditorError = error.localizedDescription
                        if let warningToast = store.onCapacityWarningToast {
                            warningToast(error.localizedDescription)
                        } else {
                            store.onToast?(error.localizedDescription, "exclamationmark.triangle")
                        }
                    }
                }
            ))
        )
        return entries
    }

}

// MARK: - In-Drawer Event Editor Sheet

private struct CalendarEventEditorPanel: View {
    private enum EditorField: Hashable {
        case title
        case location
        case notes
    }

    let state: CalendarPluginState
    let store: PurahWorkspaceStore
    let podAccent: Color
    let podColor: Color
    let resolveColor: (String?) -> Color

    @State private var title: String = ""
    @State private var isAllDay: Bool = false
    @State private var startTime: Date = Date()
    @State private var endTime: Date = Date().addingTimeInterval(3600)
    @State private var location: String = ""
    @State private var notes: String = ""
    @State private var selectedCalendarId: String? = nil
    @State private var selectedCalendarTitle: String? = nil
    @FocusState private var focusedField: EditorField?
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var isEditing: Bool {
        state.editingEvent != nil
    }

    private var writableCalendars: [CalendarSourceInfo] {
        state.writableCalendars
    }

    private var selectedCalendarDisplayTitle: String {
        if let id = selectedCalendarId,
           let match = writableCalendars.first(where: { $0.id == id }) {
            return match.title
        }
        if let selectedCalendarTitle, !selectedCalendarTitle.isEmpty {
            return selectedCalendarTitle
        }
        return writableCalendars.first?.title ?? "calendar.editor.defaultCalendar".localized
    }

    private var calendarDropdownEntries: [PurahDropdownEntry] {
        writableCalendars.map { cal in
            .item(PurahDropdownItem(
                id: "cal-dest-\(cal.id)",
                title: cal.title,
                swatchColor: resolveColor(cal.colorHex),
                isSelected: selectedCalendarId == cal.id || (selectedCalendarId == nil && cal.isDefault),
                action: {
                    selectedCalendarId = cal.id
                    selectedCalendarTitle = cal.title
                }
            ))
        }
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let cardRadius = CGFloat(tokens.geometry.cardRadius)

        VStack(spacing: 0) {
            // Fixed Header (kept outside ScrollView so the calendar dropdown is never clipped)
            HStack(spacing: 6) {
                Image(systemName: isEditing ? "pencil" : "calendar.badge.plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(podColor)
                Text(isEditing ? "calendar.editor.editTitle".localized : "calendar.editor.newTitle".localized)
                    .font(tokens.displayFont(size: 11.5, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if !writableCalendars.isEmpty {
                    PurahDropdown(
                        entries: calendarDropdownEntries,
                        presentation: .inline(expandsUpward: false, alignTrailing: true),
                        panelWidth: 185,
                        panelMaxHeight: 160
                    ) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(resolveColor(writableCalendars.first(where: { $0.id == selectedCalendarId })?.colorHex))
                                .frame(width: 6, height: 6)
                            Text(selectedCalendarDisplayTitle)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 7.5, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(tokens.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: 0.7)
                        )
                    }
                    .fixedSize()
                    .help("calendar.editor.calendar".localized)
                    .accessibilityLabel("calendar.editor.calendar".localized)
                }

                Button {
                    state.closeEventEditor()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.tactile)
                .help("calendar.editor.cancel".localized)
                .accessibilityLabel("calendar.editor.cancel".localized)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .zIndex(10)

            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: 1)

            // Middle Scrollable Form Fields
            PurahScrollableBody(indicators: .automatic) {
                VStack(alignment: .leading, spacing: 7) {
                    // Title field
                    TextField("calendar.editor.titlePlaceholder".localized, text: $title)
                        .textFieldStyle(.plain)
                        .focused($focusedField, equals: .title)
                        .font(tokens.bodyFont(size: 11.5, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .onSubmit {
                            if canSave { saveEvent() }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .purahRecessedWell(
                            cornerRadius: controlRadius,
                            isFocused: focusedField == .title,
                            accentColor: podAccent
                        )
                        .purahAutoFocusTextField(trigger: state.editorFocusTrigger)

                    // All-Day toggle & Start/End Date-Time pickers
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("calendar.allDay".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                                .foregroundColor(tokens.hudSecondaryInk)
                            Spacer(minLength: 4)
                            PurahThemedToggle(
                                isOn: $isAllDay,
                                accentColor: podAccent,
                                accessibilityLabel: "calendar.allDay".localized
                            )
                        }

                        HStack(spacing: 6) {
                            Text("calendar.editor.starts".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .frame(width: 40, alignment: .leading)

                            PurahThemedDateTimePicker(
                                date: $startTime,
                                includesTime: !isAllDay,
                                accentColor: podAccent,
                                accessibilityLabel: "calendar.editor.starts".localized
                            )
                            .onChange(of: startTime) { oldStart, newStart in
                                endTime = CalendarEventDraftTiming.shiftedEnd(
                                    oldStart: oldStart,
                                    newStart: newStart,
                                    oldEnd: endTime,
                                    isAllDay: isAllDay
                                )
                            }
                        }

                        HStack(spacing: 6) {
                            Text("calendar.editor.ends".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .frame(width: 40, alignment: .leading)

                            PurahThemedDateTimePicker(
                                date: $endTime,
                                includesTime: !isAllDay,
                                accentColor: podAccent,
                                minimumDate: startTime,
                                accessibilityLabel: "calendar.editor.ends".localized
                            )
                        }

                        if !isAllDay {
                            let currentDurationMins = CalendarEventDraftTiming.durationMinutes(from: startTime, to: endTime)
                            HStack(spacing: 5) {
                                Text(UtilityPodCopy.text("calendar.editor.duration", "Length"))
                                    .font(tokens.bodyFont(size: 9, weight: .medium))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .frame(width: 40, alignment: .leading)

                                HStack(spacing: 4) {
                                    ForEach(CalendarEventDraftTiming.quickDurationMinutes, id: \.self) { mins in
                                        let isSelected = currentDurationMins == mins
                                        Button {
                                            endTime = CalendarEventDraftTiming.endDate(startingAt: startTime, durationMinutes: mins)
                                            store.triggerControlHaptic(.alignment)
                                        } label: {
                                            Text(CalendarEventDraftTiming.presetLabel(minutes: mins))
                                                .font(tokens.monoFont(size: 8.5, weight: isSelected ? .bold : .medium))
                                                .foregroundColor(isSelected ? podColor : tokens.hudSecondaryInk)
                                                .padding(.horizontal, 6.5)
                                                .padding(.vertical, 2.5)
                                                .background(
                                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                                        .fill(isSelected ? podColor.opacity(0.18) : tokens.controlFill)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                                        .stroke(isSelected ? podColor.opacity(0.45) : tokens.cardBorder.opacity(0.6), lineWidth: 0.65)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                        .fixedSize()
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }

                    // Location & Notes
                    TextField("calendar.editor.locationPlaceholder".localized, text: $location)
                        .textFieldStyle(.plain)
                        .focused($focusedField, equals: .location)
                        .onSubmit {
                            if canSave { saveEvent() }
                        }
                        .font(tokens.bodyFont(size: 10.5, weight: .regular))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5.5)
                        .purahRecessedWell(
                            cornerRadius: controlRadius,
                            isFocused: focusedField == .location,
                            accentColor: podAccent
                        )

                    TextField("calendar.editor.notesPlaceholder".localized, text: $notes, axis: .vertical)
                        .textFieldStyle(.plain)
                        .focused($focusedField, equals: .notes)
                        .font(tokens.bodyFont(size: 10, weight: .regular))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(2...4)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5.5)
                        .purahRecessedWell(
                            cornerRadius: controlRadius,
                            isFocused: focusedField == .notes,
                            accentColor: podAccent
                        )

                    if let errorText = state.eventEditorError {
                        Text(errorText)
                            .font(tokens.bodyFont(size: 9.5, weight: .medium))
                            .foregroundColor(tokens.dangerAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: 1)

            // Pinned Bottom Footer Actions (never clipped at 140pt..260pt drawer heights)
            HStack(spacing: 6) {
                if let existing = state.editingEvent {
                    Button(role: .destructive) {
                        do {
                            try state.deleteEvent(existing, store: store)
                            state.closeEventEditor()
                            store.triggerControlHaptic(.levelChange)
                        } catch {
                            state.eventEditorError = error.localizedDescription
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "trash")
                                .font(.system(size: 9, weight: .semibold))
                            Text("calendar.action.deleteEvent".localized)
                                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                        }
                        .foregroundColor(tokens.dangerAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule(style: .continuous).fill(tokens.dangerAccent.opacity(0.12)))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(tokens.dangerAccent.opacity(0.35), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.tactile)
                    .help("calendar.action.deleteEvent".localized)
                }

                Spacer(minLength: 4)

                Button {
                    state.closeEventEditor()
                } label: {
                    Text("calendar.editor.cancel".localized)
                        .font(tokens.bodyFont(size: 10, weight: .medium))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule(style: .continuous).fill(tokens.controlFill))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(tokens.cardBorder, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.tactile)

                Button {
                    saveEvent()
                } label: {
                    Text("calendar.editor.save".localized)
                        .font(tokens.bodyFont(size: 10, weight: .bold))
                        .foregroundColor(canSave ? podAccent.contrastingSolidInk : tokens.hudSecondaryInk.opacity(0.75))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(canSave ? podAccent : tokens.hudSecondaryInk.opacity(0.22))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [canSave ? tokens.innerSpecularBorder : Color.clear, Color.clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                        )
                }
                .buttonStyle(.tactile)
                .disabled(!canSave)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .liquidCardBackground(cornerRadius: cardRadius)
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .onExitCommand {
            state.closeEventEditor()
        }
        .onAppear {
            populateFields()
            focusedField = .title
        }
        .onChange(of: state.editingEvent?.id) { _, _ in
            populateFields()
            focusedField = .title
        }
    }

    private func populateFields() {
        if let existing = state.editingEvent {
            title = existing.title
            isAllDay = existing.isAllDay
            startTime = existing.startTime
            endTime = existing.endTime
            location = existing.location == "Apple Calendar" ? "" : existing.location
            notes = existing.notes ?? ""
            selectedCalendarId = existing.calendarIdentifier
            selectedCalendarTitle = existing.calendarTitle
        } else {
            let now = Date()
            let cal = Foundation.Calendar.current
            let nextHour = cal.nextDate(
                after: now,
                matching: DateComponents(minute: 0, second: 0),
                matchingPolicy: .nextTime
            ) ?? now.addingTimeInterval(1800)
            title = ""
            isAllDay = false
            startTime = nextHour
            endTime = nextHour.addingTimeInterval(3600)
            location = ""
            notes = ""
            let defaultCal = writableCalendars.first(where: \.isDefault) ?? writableCalendars.first
            selectedCalendarId = defaultCal?.id
            selectedCalendarTitle = defaultCal?.title
        }
    }

    private func saveEvent() {
        do {
            if let existing = state.editingEvent {
                try state.updateEvent(
                    existing,
                    title: title,
                    start: startTime,
                    end: endTime,
                    allDay: isAllDay,
                    location: location,
                    notes: notes,
                    calendarIdentifier: selectedCalendarId,
                    calendarTitle: selectedCalendarTitle,
                    store: store
                )
            } else {
                try state.createEvent(
                    title: title,
                    start: startTime,
                    end: endTime,
                    allDay: isAllDay,
                    location: location,
                    notes: notes,
                    calendarIdentifier: selectedCalendarId,
                    calendarTitle: selectedCalendarTitle,
                    store: store
                )
            }
            state.closeEventEditor()
            store.triggerControlHaptic(.alignment)
        } catch {
            state.eventEditorError = error.localizedDescription
        }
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

fileprivate func calendarSwatchTint(_ hex: String?, fallback: Color) -> Color {
    hex.map { Color(hex: $0) } ?? fallback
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
        let podColor = palette.podColor(for: "calendar", store: store)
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
                        let status = PermissionManager.shared.calendarStatus
                        if status == .denied || status == .restricted {
                            PermissionManager.shared.openSystemSettings(for: "Privacy_Calendars")
                        } else {
                            Task {
                                let granted = await PermissionManager.shared.requestCalendarAccess()
                                if granted {
                                    SystemCalendarSyncService.shared.syncEvents(into: store)
                                } else if PermissionManager.shared.calendarStatus == .denied {
                                    PermissionManager.shared.openSystemSettings(for: "Privacy_Calendars")
                                }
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
            actionTitle: "calendar.appleCalendar".localized,
            onAction: { launchAppleCalendar() },
            scrollAnchor: $overviewAnchorID
        )
        .purahContextMenu(
            [
                .item(PurahDropdownItem(
                    id: "calendar-configure",
                    title: String(format: "contextMenu.configure".localized, "pod.calendar".localized),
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
        let calColor = calendarSwatchTint(event.colorHex, fallback: podColor)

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
                                    .font(tokens.bodyFont(size: 8.5, weight: .bold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(podColor.opacity(0.18))
                            .foregroundColor(podColor)
                            .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous))
                        }
                        .buttonStyle(.tactile)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(2)
                        .help(String(format: "help.openLink".localized, url.absoluteString))
                        .accessibilityLabel(String(format: "help.openLink".localized, url.absoluteString))
                    }
                }

                HStack(spacing: 4) {
                    Text(event.timeRangeLabel)
                        .font(tokens.monoFont(size: 9, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(isPast ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudSecondaryInk)

                    if !event.location.isEmpty && event.location != "Apple Calendar" {
                        Text("·")
                            .foregroundColor(tokens.hudSecondaryInk)
                        Text(event.location)
                            .font(tokens.bodyFont(size: 9))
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
        .liquidCardBackground(
            strokeColor: isOngoing ? calColor.opacity(0.90) : (isImminent ? tokens.warningAccent.opacity(0.85) : (isPast ? tokens.cardBorder.opacity(0.15) : tokens.cardBorder.opacity(0.32)))
        )
        .opacity(isPast ? 0.55 : 1.0)
    }


    private func openInSystemCalendar(event: CalendarEventItem? = nil) {
        launchAppleCalendar(at: event?.startTime)
    }
}
