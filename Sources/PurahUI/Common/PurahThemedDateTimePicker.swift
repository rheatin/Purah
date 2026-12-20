// Sources/PurahUI/Common/PurahThemedDateTimePicker.swift
import SwiftUI
import AppKit
import Observation
import PurahCore

/// Theme-native date & time picker replacing AppKit's `DatePicker(.stepperField)`.
///
/// The trigger lives inside a recessed well with tactile `-`/`+` step buttons.
/// Clicking the date/time readout opens a floating non-activating mini-month
/// calendar and time panel styled with `PurahSurfaceTokens` and reported back
/// through `InDrawerDropdownPanelFramesPreferenceKey` so `EdgeMouseMonitor` and
/// `PassThroughHostingView` keep the drawer open while avoiding `ScrollView` clipping.
public struct PurahThemedDateTimePicker: View {
    @Binding public var date: Date
    public var includesTime: Bool
    public var accentColor: Color?
    public var compact: Bool
    public var minimumDate: Date?
    public var accessibilityLabel: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var instanceID = UUID()
    @State private var isExpanded = false
    @State private var isHoveringReadout = false
    @State private var panelGlobalFrame: CGRect? = nil
    @State private var anchorBox = AnchorViewBox()

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var resolvedAccent: Color {
        accentColor ?? tokens.primaryAccent
    }

    private var adaptedAccentInk: Color {
        resolvedAccent.adaptiveInk(for: tokens.colorScheme)
    }

    private var canStepTriggerBackward: Bool {
        guard let minimumDate else { return true }
        return date > minimumDate
    }

    public init(
        date: Binding<Date>,
        includesTime: Bool = true,
        accentColor: Color? = nil,
        compact: Bool = false,
        minimumDate: Date? = nil,
        accessibilityLabel: String = ""
    ) {
        self._date = date
        self.includesTime = includesTime
        self.accentColor = accentColor
        self.compact = compact
        self.minimumDate = minimumDate
        self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let openHelp = includesTime
            ? "datetime.picker.open".localized
            : "datetime.picker.openDate".localized
        let effectiveAccessibility = accessibilityLabel.isEmpty ? openHelp : accessibilityLabel

        let hoverAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion)

        HStack(spacing: compact ? 3 : 4) {
            Button {
                togglePanel()
            } label: {
                HStack(spacing: compact ? 4 : 5) {
                    Image(systemName: includesTime ? "calendar.badge.clock" : "calendar")
                        .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                        .foregroundColor(adaptedAccentInk)

                    Text(formattedTriggerLabel)
                        .font(tokens.monoFont(size: compact ? 10.5 : 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)

                    Spacer(minLength: 2)
                }
                .padding(.leading, compact ? 6 : 7)
                .padding(.trailing, 4)
                .padding(.vertical, compact ? 4 : 5)
                .background(
                    RoundedRectangle(cornerRadius: max(controlRadius - 1, 3), style: .continuous)
                        .fill(isHoveringReadout && isEnabled ? tokens.hudPrimaryInk.opacity(tokens.isDark ? 0.05 : 0.035) : .clear)
                        .padding(.leading, 2)
                        .padding(.vertical, 2)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(hoverAnimation) {
                    isHoveringReadout = isEnabled && hovering
                }
            }
            .help(openHelp)
            .accessibilityLabel("\(effectiveAccessibility), \(formattedTriggerLabel)")

            HStack(spacing: 2) {
                stepButton(
                    systemImage: "minus",
                    help: "datetime.picker.stepBack".localized,
                    isDisabled: !canStepTriggerBackward
                ) {
                    stepDate(direction: -1)
                }
                stepButton(systemImage: "plus", help: "datetime.picker.stepForward".localized) {
                    stepDate(direction: 1)
                }
            }
            .padding(.trailing, 3)
        }
        .frame(maxWidth: .infinity)
        .opacity(isEnabled ? 1.0 : 0.45)
        .purahRecessedWell(
            cornerRadius: controlRadius,
            isFocused: isExpanded,
            accentColor: resolvedAccent
        )
        .background(
            PurahDateTimeAnchorRepresentable(box: anchorBox)
                .allowsHitTesting(false)
        )
        .background {
            Color.clear.preference(
                key: InDrawerDropdownPanelFramesPreferenceKey.self,
                value: panelGlobalFrame.map { [$0] } ?? []
            )
        }
        .onChange(of: date) { _, newValue in
            PurahDateTimePanelController.shared.syncDate(newValue, ownerID: instanceID)
        }
        .onChange(of: includesTime) { _, newValue in
            PurahDateTimePanelController.shared.syncIncludesTime(newValue, ownerID: instanceID)
        }
        .onChange(of: minimumDate) { _, newValue in
            PurahDateTimePanelController.shared.syncMinimumDate(newValue, ownerID: instanceID)
        }
        .onReceive(NotificationCenter.default.publisher(for: PurahDropdownCoordinator.didOpenNotification)) { note in
            guard isExpanded, (note.object as? UUID) != instanceID else { return }
            closePanel()
        }
        .onDisappear {
            if isExpanded {
                closePanel()
            }
        }
    }

    @ViewBuilder
    private func stepButton(
        systemImage: String,
        help: String,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let radius = max(CGFloat(tokens.geometry.controlRadius) - 1, 3)
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: compact ? 8 : 8.5, weight: .bold))
                .foregroundColor(tokens.hudSecondaryInk)
                .frame(width: compact ? 16 : 18, height: compact ? 16 : 18)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(tokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(tokens.cardBorder.opacity(0.8), lineWidth: 0.6)
                )
        }
        .buttonStyle(.tactile)
        .disabled(isDisabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private var formattedTriggerLabel: String {
        if includesTime {
            if compact {
                let datePart = date.formatted(.dateTime.month(.abbreviated).day())
                let timePart = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                return "\(datePart) \(timePart)"
            }
            let datePart = date.formatted(.dateTime.year().month(.abbreviated).day())
            let timePart = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
            return "\(datePart)  \(timePart)"
        }
        if compact {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.year().month(.abbreviated).day())
    }

    private func stepDate(direction: Int) {
        let cal = Calendar.current
        let candidate: Date
        if includesTime {
            candidate = cal.date(byAdding: .minute, value: direction * 30, to: date)
                ?? date.addingTimeInterval(TimeInterval(direction * 1800))
        } else {
            candidate = cal.date(byAdding: .day, value: direction, to: date)
                ?? date.addingTimeInterval(TimeInterval(direction * 86_400))
        }
        let clamped = clampToMinimum(candidate)
        guard clamped != date else { return }
        date = clamped
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private func clampToMinimum(_ candidate: Date) -> Date {
        if let minimumDate, candidate < minimumDate {
            return minimumDate
        }
        return candidate
    }

    private func togglePanel() {
        if isExpanded {
            closePanel()
        } else {
            openPanel()
        }
    }

    private func openPanel() {
        guard let anchorView = anchorBox.view, let hostWindow = anchorView.window else { return }
        PurahContextMenuController.shared.dismiss()
        NotificationCenter.default.post(
            name: PurahDropdownCoordinator.didOpenNotification,
            object: instanceID
        )

        let animation = PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)
        let globalFrame = PurahDateTimePanelController.shared.present(
            ownerID: instanceID,
            anchorView: anchorView,
            hostWindow: hostWindow,
            initialDate: date,
            includesTime: includesTime,
            minimumDate: minimumDate,
            accentColor: resolvedAccent,
            colorScheme: colorScheme,
            onDateChange: { updated in
                date = clampToMinimum(updated)
            },
            onDismiss: {
                withAnimation(animation) {
                    isExpanded = false
                    panelGlobalFrame = nil
                }
            }
        )
        withAnimation(animation) {
            isExpanded = true
            panelGlobalFrame = globalFrame
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private func closePanel() {
        PurahDateTimePanelController.shared.dismiss(ownerID: instanceID)
        let animation = PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)
        withAnimation(animation) {
            isExpanded = false
            panelGlobalFrame = nil
        }
    }
}

// MARK: - Zero-Hit-Test Anchor NSView

@MainActor
private final class AnchorViewBox {
    weak var view: NSView?
}

@MainActor
private final class PurahDateTimeAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        // Zero-Block Click-Through invariant: anchor never consumes pointer events.
        nil
    }
}

private struct PurahDateTimeAnchorRepresentable: NSViewRepresentable {
    let box: AnchorViewBox

    func makeNSView(context: Context) -> PurahDateTimeAnchorNSView {
        let view = PurahDateTimeAnchorNSView(frame: .zero)
        box.view = view
        return view
    }

    func updateNSView(_ nsView: PurahDateTimeAnchorNSView, context: Context) {
        box.view = nsView
    }
}

// MARK: - Floating Non-Activating Calendar & Time Panel Controller

@Observable
@MainActor
private final class PurahDateTimePanelSession {
    var date: Date
    var displayedMonth: Date
    var includesTime: Bool
    var minimumDate: Date?
    var accentColor: Color
    var colorScheme: ColorScheme
    let onDateChange: (Date) -> Void
    let onDismiss: () -> Void

    init(
        date: Date,
        includesTime: Bool,
        minimumDate: Date?,
        accentColor: Color,
        colorScheme: ColorScheme,
        onDateChange: @escaping (Date) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.date = date
        self.displayedMonth = Self.startOfMonth(for: date)
        self.includesTime = includesTime
        self.minimumDate = minimumDate
        self.accentColor = accentColor
        self.colorScheme = colorScheme
        self.onDateChange = onDateChange
        self.onDismiss = onDismiss
    }

    static func startOfMonth(for date: Date) -> Date {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: date)
        return cal.date(from: comps) ?? date
    }
}

@MainActor
internal final class PurahDateTimePanelController {
    static let shared = PurahDateTimePanelController()

    private var panel: NSPanel?
    private var activeOwnerID: UUID?
    private var activeSession: PurahDateTimePanelSession?
    private var clickMonitor: Any?
    private var globalClickMonitor: Any?
    private var keyMonitor: Any?

    private init() {}

    internal var isVisible: Bool {
        panel?.isVisible == true
    }

    internal var currentPanelAppearanceName: NSAppearance.Name? {
        panel?.appearance?.name
    }

    func present(
        ownerID: UUID,
        anchorView: NSView,
        hostWindow: NSWindow,
        initialDate: Date,
        includesTime: Bool,
        minimumDate: Date?,
        accentColor: Color,
        colorScheme: ColorScheme,
        onDateChange: @escaping (Date) -> Void,
        onDismiss: @escaping () -> Void
    ) -> CGRect? {
        dismissCurrent(notifyOwner: activeOwnerID != ownerID)

        let session = PurahDateTimePanelSession(
            date: initialDate,
            includesTime: includesTime,
            minimumDate: minimumDate,
            accentColor: accentColor,
            colorScheme: colorScheme,
            onDateChange: onDateChange,
            onDismiss: onDismiss
        )
        activeOwnerID = ownerID
        activeSession = session

        let panelWidth: CGFloat = 232
        let panelHeight: CGFloat = includesTime ? 292 : 226
        let panelSize = CGSize(width: panelWidth, height: panelHeight)

        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let panel = getOrCreatePanel()
        panel.appearance = NSAppearance(named: tokens.isDark ? .darkAqua : .aqua)
        let contentView = PurahDateTimePanelContentView(session: session)
            .environment(\.colorScheme, tokens.colorScheme)
            .fontDesign(tokens.fontDesign)
            .tint(tokens.primaryAccent)
        let hostingView = NSHostingView(rootView: contentView)
        hostingView.frame = NSRect(origin: .zero, size: panelSize)
        panel.contentView = hostingView
        panel.level = NSWindow.Level(rawValue: max(hostWindow.level.rawValue + 1, NSWindow.Level.floating.rawValue))

        let anchorWindowRect = anchorView.convert(anchorView.bounds, to: nil)
        let anchorScreenRect = hostWindow.convertToScreen(anchorWindowRect)
        let origin = computeOrigin(for: panelSize, anchoredTo: anchorScreenRect)
        let panelScreenFrame = NSRect(origin: origin, size: panelSize)

        panel.setFrame(panelScreenFrame, display: true)
        panel.orderFront(nil)
        installMonitors(hostWindow: hostWindow, anchorView: anchorView)

        return globalTopLeftFrame(for: panelScreenFrame, in: hostWindow)
    }

    func syncDate(_ date: Date, ownerID: UUID) {
        guard activeOwnerID == ownerID, let session = activeSession else { return }
        session.date = date
    }

    func syncIncludesTime(_ includesTime: Bool, ownerID: UUID) {
        guard activeOwnerID == ownerID, let session = activeSession else { return }
        session.includesTime = includesTime
    }

    func syncMinimumDate(_ minimumDate: Date?, ownerID: UUID) {
        guard activeOwnerID == ownerID, let session = activeSession else { return }
        session.minimumDate = minimumDate
    }

    func dismiss(ownerID: UUID) {
        guard activeOwnerID == ownerID else { return }
        dismissCurrent(notifyOwner: false)
    }

    func dismissActiveAndNotify() {
        dismissCurrent(notifyOwner: true)
    }

    private func dismissCurrent(notifyOwner: Bool) {
        removeMonitors()
        let previousSession = activeSession
        activeOwnerID = nil
        activeSession = nil
        panel?.orderOut(nil)
        if notifyOwner {
            previousSession?.onDismiss()
        }
    }

    private func getOrCreatePanel() -> NSPanel {
        if let panel { return panel }
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 232, height: 280),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.level = .floating
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.becomesKeyOnlyIfNeeded = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        panel = created
        return created
    }

    private func computeOrigin(for size: CGSize, anchoredTo anchorScreenRect: NSRect) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.intersects(anchorScreenRect) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let gap: CGFloat = 4
        var x = anchorScreenRect.minX
        var y = anchorScreenRect.minY - size.height - gap

        guard let visible = screen?.visibleFrame else {
            return NSPoint(x: x, y: y)
        }
        let margin: CGFloat = 6
        if y < visible.minY + margin {
            let aboveY = anchorScreenRect.maxY + gap
            if aboveY + size.height <= visible.maxY - margin {
                y = aboveY
            } else {
                y = visible.minY + margin
            }
        }
        x = min(max(x, visible.minX + margin), visible.maxX - size.width - margin)
        y = min(max(y, visible.minY + margin), visible.maxY - size.height - margin)
        return NSPoint(x: x, y: y)
    }

    private func globalTopLeftFrame(for screenRect: NSRect, in hostWindow: NSWindow) -> CGRect? {
        guard let contentView = hostWindow.contentView else { return nil }
        let windowRect = hostWindow.convertFromScreen(screenRect)
        let localRect = contentView.convert(windowRect, from: nil)
        if contentView.isFlipped {
            return localRect
        }
        return CGRect(
            x: localRect.minX,
            y: contentView.bounds.height - localRect.maxY,
            width: localRect.width,
            height: localRect.height
        )
    }

    private func installMonitors(hostWindow: NSWindow, anchorView: NSView) {
        removeMonitors()
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self, weak hostWindow, weak anchorView] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window === panel {
                return event
            }
            if let hostWindow, event.window === hostWindow, let anchorView {
                let ptInAnchor = anchorView.convert(event.locationInWindow, from: nil)
                if anchorView.bounds.insetBy(dx: -2, dy: -2).contains(ptInAnchor) {
                    return event
                }
            }
            self.dismissCurrent(notifyOwner: true)
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissCurrent(notifyOwner: true)
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            return self.handleKeyCode(event.keyCode) ? nil : event
        }
    }

    /// Handles keyboard navigation while the calendar & time panel is visible:
    /// Left/Right arrows step ±1 day, Up/Down arrows step ±7 days, Return/Enter confirms & closes, Escape closes.
    @discardableResult
    internal func handleKeyCode(_ keyCode: UInt16) -> Bool {
        guard isVisible, let session = activeSession else { return false }
        let dayDelta: Int?
        switch keyCode {
        case 53, 36, 76: // Escape, Return, Keypad Enter
            dismissCurrent(notifyOwner: true)
            return true
        case 123: // Left arrow
            dayDelta = -1
        case 124: // Right arrow
            dayDelta = 1
        case 126: // Up arrow
            dayDelta = -7
        case 125: // Down arrow
            dayDelta = 7
        default:
            dayDelta = nil
        }
        guard let dayDelta else { return false }
        let cal = Calendar.current
        let candidate = cal.date(byAdding: .day, value: dayDelta, to: session.date)
            ?? session.date.addingTimeInterval(TimeInterval(dayDelta * 86_400))
        let resolved: Date
        if let minDate = session.minimumDate, candidate < minDate {
            resolved = minDate
        } else {
            resolved = candidate
        }
        if resolved != session.date {
            session.date = resolved
            session.displayedMonth = PurahDateTimePanelSession.startOfMonth(for: resolved)
            session.onDateChange(resolved)
        }
        return true
    }

    private func removeMonitors() {
        for monitor in [clickMonitor, globalClickMonitor, keyMonitor] {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        clickMonitor = nil
        globalClickMonitor = nil
        keyMonitor = nil
    }
}

// MARK: - Mini-Month Calendar Grid & Time Selector Content

private struct PurahDateTimePanelContentView: View {
    @Bindable var session: PurahDateTimePanelSession
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredDay: Date? = nil

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var adaptedAccentInk: Color {
        session.accentColor.adaptiveInk(for: tokens.colorScheme)
    }

    private var calendar: Calendar {
        Calendar.current
    }

    var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let shape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
            monthHeader(controlRadius: controlRadius)
            weekdayHeader
            dayGrid(controlRadius: controlRadius)

            if session.includesTime {
                Rectangle()
                    .fill(tokens.hairlineBorder)
                    .frame(height: 1)

                timeSection(controlRadius: controlRadius)
            }
        }
        .padding(10)
        .frame(width: 232)
        .background {
            PurahMenuSurfaceBackground(
                shape: shape,
                tokens: tokens,
                placement: .behindWindow
            )
        }
        .clipShape(shape)
        .contentShape(shape)
    }

    // MARK: Month Navigation Header

    @ViewBuilder
    private func monthHeader(controlRadius: CGFloat) -> some View {
        HStack(spacing: 4) {
            navArrowButton(
                systemImage: "chevron.left",
                help: "datetime.picker.prevMonth".localized
            ) {
                shiftMonth(by: -1)
            }

            Text(session.displayedMonth.formatted(.dateTime.month(.abbreviated).year()))
                .font(tokens.displayFont(size: 11.5, weight: .semibold))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                jumpToToday()
            } label: {
                Text("calendar.day.today".localized)
                    .font(tokens.bodyFont(size: 9, weight: .semibold))
                    .foregroundColor(adaptedAccentInk)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(session.accentColor.opacity(tokens.isDark ? 0.20 : 0.14))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(session.accentColor.opacity(0.35), lineWidth: 0.7)
                    )
            }
            .buttonStyle(.tactile)
            .help("calendar.day.today".localized)
            .accessibilityLabel("calendar.day.today".localized)

            navArrowButton(
                systemImage: "chevron.right",
                help: "datetime.picker.nextMonth".localized
            ) {
                shiftMonth(by: 1)
            }
        }
    }

    @ViewBuilder
    private func navArrowButton(
        systemImage: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        let radius = CGFloat(tokens.geometry.controlRadius)
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundColor(tokens.hudSecondaryInk)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(tokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(tokens.cardBorder.opacity(0.75), lineWidth: 0.6)
                )
        }
        .buttonStyle(.tactile)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: Weekday Header

    private var weekdayHeader: some View {
        let symbols = rotatedWeekdaySymbols
        return HStack(spacing: 2) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(tokens.monoFont(size: 9, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var rotatedWeekdaySymbols: [String] {
        let symbols = calendar.veryShortWeekdaySymbols
        let firstIdx = max(0, min(calendar.firstWeekday - 1, symbols.count - 1))
        return Array(symbols[firstIdx...]) + Array(symbols[..<firstIdx])
    }

    // MARK: Calendar Grid

    private struct DayCell: Identifiable {
        let date: Date
        let isInDisplayedMonth: Bool
        var id: TimeInterval { date.timeIntervalSinceReferenceDate }
    }

    private var monthCells: [DayCell] {
        let monthStart = PurahDateTimePanelSession.startOfMonth(for: session.displayedMonth)
        let weekday = calendar.component(.weekday, from: monthStart)
        let leadingOffset = (weekday - calendar.firstWeekday + 7) % 7
        guard let gridStart = calendar.date(byAdding: .day, value: -leadingOffset, to: monthStart) else {
            return []
        }
        let targetMonth = calendar.component(.month, from: monthStart)
        return (0..<42).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: gridStart) else {
                return nil
            }
            let inMonth = calendar.component(.month, from: day) == targetMonth
            return DayCell(date: day, isInDisplayedMonth: inMonth)
        }
    }

    @ViewBuilder
    private func dayGrid(controlRadius: CGFloat) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
        let cellRadius = min(controlRadius, 6)
        let minDayStart = session.minimumDate.map { calendar.startOfDay(for: $0) }

        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(monthCells) { cell in
                let isSelected = calendar.isDate(cell.date, inSameDayAs: session.date)
                let isToday = calendar.isDateInToday(cell.date)
                let isHovered = hoveredDay.map { calendar.isDate($0, inSameDayAs: cell.date) } ?? false
                let isDisabled = minDayStart.map { calendar.startOfDay(for: cell.date) < $0 } ?? false
                let dayNumber = calendar.component(.day, from: cell.date)

                Button {
                    selectDay(cell.date)
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: cellRadius, style: .continuous)
                            .fill(
                                isSelected
                                    ? session.accentColor
                                    : (isHovered && !isDisabled ? tokens.controlFill : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: cellRadius, style: .continuous)
                                    .strokeBorder(
                                        isSelected
                                            ? tokens.innerSpecularBorder
                                            : (isToday ? adaptedAccentInk.opacity(0.75) : Color.clear),
                                        lineWidth: isToday && !isSelected ? 1.0 : 0.7
                                    )
                            )

                        VStack(spacing: 1) {
                            Text("\(dayNumber)")
                                .font(tokens.monoFont(size: 10, weight: isSelected || isToday ? .bold : .medium))
                                .monospacedDigit()
                                .foregroundColor(
                                    isSelected
                                        ? session.accentColor.contrastingSolidInk
                                        : (isDisabled
                                            ? tokens.hudSecondaryInk.opacity(0.25)
                                            : (cell.isInDisplayedMonth
                                                ? tokens.hudPrimaryInk
                                                : tokens.hudSecondaryInk.opacity(0.38)))
                                )

                            if isToday && !isSelected {
                                Circle()
                                    .fill(adaptedAccentInk)
                                    .frame(width: 3, height: 3)
                            }
                        }
                    }
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .onHover { hovering in
                    hoveredDay = hovering ? cell.date : (isHovered ? nil : hoveredDay)
                }
                .accessibilityLabel(cell.date.formatted(.dateTime.month(.wide).day().year()))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
    }

    // MARK: Time Selector Bar

    private func canStepBackward(minutes: Int) -> Bool {
        guard minutes < 0, let minDate = session.minimumDate else { return true }
        return session.date > minDate
    }

    @ViewBuilder
    private func timeSection(controlRadius: CGFloat) -> some View {
        let comps = calendar.dateComponents([.hour, .minute], from: session.date)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let canStepBack = canStepBackward(minutes: -5)

        VStack(spacing: 6) {
            HStack(spacing: 6) {
                timeUnitStepper(
                    valueText: String(format: "%02d", hour),
                    decrementHelp: "datetime.picker.prevHour".localized,
                    incrementHelp: "datetime.picker.nextHour".localized,
                    controlRadius: controlRadius,
                    isDecrementDisabled: !canStepBack,
                    onDecrement: { adjustTime(minutes: -60) },
                    onIncrement: { adjustTime(minutes: 60) }
                )

                Text(":")
                    .font(tokens.monoFont(size: 12, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)

                timeUnitStepper(
                    valueText: String(format: "%02d", minute),
                    decrementHelp: "datetime.picker.prevMinute".localized,
                    incrementHelp: "datetime.picker.nextMinute".localized,
                    controlRadius: controlRadius,
                    isDecrementDisabled: !canStepBack,
                    onDecrement: { adjustTime(minutes: -5) },
                    onIncrement: { adjustTime(minutes: 5) }
                )
            }

            HStack(spacing: 4) {
                quickDeltaPill(label: "-15m", minutes: -15, controlRadius: controlRadius, isDisabled: !canStepBack)
                quickDeltaPill(label: "+15m", minutes: 15, controlRadius: controlRadius)
                quickDeltaPill(label: "+30m", minutes: 30, controlRadius: controlRadius)
                quickDeltaPill(label: "+1h", minutes: 60, controlRadius: controlRadius)
            }
        }
    }

    @ViewBuilder
    private func timeUnitStepper(
        valueText: String,
        decrementHelp: String,
        incrementHelp: String,
        controlRadius: CGFloat,
        isDecrementDisabled: Bool = false,
        onDecrement: @escaping () -> Void,
        onIncrement: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 3) {
            Button(action: onDecrement) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 18, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.tactile)
            .disabled(isDecrementDisabled)
            .help(decrementHelp)
            .accessibilityLabel(decrementHelp)

            Text(valueText)
                .font(tokens.monoFont(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(tokens.hudPrimaryInk)
                .frame(minWidth: 22)

            Button(action: onIncrement) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 18, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.tactile)
            .help(incrementHelp)
            .accessibilityLabel(incrementHelp)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        .purahRecessedWell(cornerRadius: controlRadius, accentColor: session.accentColor)
    }

    @ViewBuilder
    private func quickDeltaPill(
        label: String,
        minutes: Int,
        controlRadius: CGFloat,
        isDisabled: Bool = false
    ) -> some View {
        Button {
            adjustTime(minutes: minutes)
        } label: {
            Text(label)
                .font(tokens.monoFont(size: 9.5, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(tokens.hudPrimaryInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .strokeBorder(tokens.cardBorder.opacity(0.85), lineWidth: 0.65)
                )
        }
        .buttonStyle(.tactile)
        .disabled(isDisabled)
        .help(label)
        .accessibilityLabel(label)
    }

    // MARK: Actions

    private func shiftMonth(by offset: Int) {
        guard let next = calendar.date(byAdding: .month, value: offset, to: session.displayedMonth) else {
            return
        }
        let animation = PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)
        withAnimation(animation) {
            session.displayedMonth = PurahDateTimePanelSession.startOfMonth(for: next)
        }
    }

    private func jumpToToday() {
        let now = Date()
        let timeComps = calendar.dateComponents([.hour, .minute], from: session.date)
        var targetComps = calendar.dateComponents([.year, .month, .day], from: now)
        targetComps.hour = timeComps.hour
        targetComps.minute = timeComps.minute
        let candidate = calendar.date(from: targetComps) ?? now
        commitDate(candidate, updateDisplayedMonth: true)
    }

    private func selectDay(_ day: Date) {
        let timeComps = calendar.dateComponents([.hour, .minute], from: session.date)
        var targetComps = calendar.dateComponents([.year, .month, .day], from: day)
        targetComps.hour = timeComps.hour
        targetComps.minute = timeComps.minute
        let candidate = calendar.date(from: targetComps) ?? day
        commitDate(candidate, updateDisplayedMonth: true)
        if !session.includesTime {
            PurahDateTimePanelController.shared.dismissActiveAndNotify()
        }
    }

    private func adjustTime(minutes: Int) {
        let candidate = calendar.date(byAdding: .minute, value: minutes, to: session.date)
            ?? session.date.addingTimeInterval(TimeInterval(minutes * 60))
        commitDate(candidate, updateDisplayedMonth: true)
    }

    private func commitDate(_ candidate: Date, updateDisplayedMonth: Bool) {
        let resolved: Date
        if let minDate = session.minimumDate, candidate < minDate {
            resolved = minDate
        } else {
            resolved = candidate
        }
        let changed = resolved != session.date
        session.date = resolved
        if updateDisplayedMonth {
            session.displayedMonth = PurahDateTimePanelSession.startOfMonth(for: resolved)
        }
        if changed {
            session.onDateChange(resolved)
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        }
    }
}
