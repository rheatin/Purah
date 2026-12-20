// Sources/PurahUI/Common/PurahThemedDropdown.swift
import SwiftUI
import AppKit
import PurahCore

/// One selectable row in a themed dropdown.
public struct PurahDropdownItem: Identifiable {
    public let id: String
    public let title: String
    public let systemImage: String?
    public let iconTint: Color?
    /// A colour chip in the leading slot when there is no glyph to tint.
    /// Tag rows carry identity in their colour, not in a symbol, so a tinted
    /// SF Symbol would either invent an icon or drop the colour entirely.
    public let swatchColor: Color?
    public let isSelected: Bool
    public let isDisabled: Bool
    public let isDestructive: Bool
    public let showsCheckmark: Bool
    public let children: [PurahDropdownEntry]
    public let action: () -> Void

    public init(
        id: String,
        title: String,
        systemImage: String? = nil,
        iconTint: Color? = nil,
        swatchColor: Color? = nil,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        isDestructive: Bool = false,
        showsCheckmark: Bool = true,
        children: [PurahDropdownEntry] = [],
        action: @escaping () -> Void = {}
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.swatchColor = swatchColor
        self.isSelected = isSelected
        self.isDisabled = isDisabled
        self.isDestructive = isDestructive
        self.showsCheckmark = showsCheckmark
        self.children = children
        self.action = action
    }
}

/// A row, or a rule between rows. A separator has no action and is not
/// selectable, so it is a separate case rather than an item with a flag.
public enum PurahDropdownEntry: Identifiable {
    case item(PurahDropdownItem)
    case separator(String)

    public var id: String {
        switch self {
        case .item(let item): return "item-\(item.id)"
        case .separator(let id): return "separator-\(id)"
        }
    }
}

/// Where the panel lives.
///
/// A drawer cannot use a system popover: it steals key focus and its transient
/// window sits outside the drawer's hit rectangle, which makes EdgeMouseMonitor
/// collapse the drawer while the menu is still open. Settings windows have the
/// opposite problem — an inline overlay is clipped by the card and scroll view
/// around it — so the same panel is hosted in a popover there.
public enum PurahDropdownPresentation {
    case inline(expandsUpward: Bool = false, alignTrailing: Bool = false)
    case popover(arrowEdge: Edge? = nil)
}

struct InDrawerDropdownPanelFramesPreferenceKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

enum InDrawerDropdownFrameMath {
    static func union(of frames: [CGRect]) -> CGRect? {
        let validFrames = frames.filter { $0.width > 0 && $0.height > 0 }
        guard var result = validFrames.first else { return nil }
        for frame in validFrames.dropFirst() {
            result = result.union(frame)
        }
        return result
    }

    /// Converts a SwiftUI `.global` rect (top-left origin) into AppKit window
    /// coordinates (bottom-left origin). `NSHostingView` is already flipped
    /// (`isFlipped == true`), so flipping `y` manually before calling
    /// `convert(_:to:nil)` flips twice and mirrors bottom menus to the top.
    @MainActor
    static func windowRect(fromGlobalTopLeft rect: CGRect, in contentView: NSView) -> CGRect {
        let localRect: NSRect
        if contentView.isFlipped {
            localRect = rect
        } else {
            localRect = NSRect(
                x: rect.minX,
                y: contentView.bounds.height - rect.maxY,
                width: rect.width,
                height: rect.height
            )
        }
        return contentView.convert(localRect, to: nil)
    }

    /// Hit-tests an AppKit window point against an inline dropdown's trigger
    /// and panel frames (both in SwiftUI `.global` top-left coordinates).
    @MainActor
    static func containsWindowPoint(
        _ point: NSPoint,
        triggerFrame: CGRect,
        panelFrame: CGRect?,
        in contentView: NSView,
        slop: CGFloat = 6
    ) -> Bool {
        if triggerFrame.width > 0,
           windowRect(fromGlobalTopLeft: triggerFrame, in: contentView)
               .insetBy(dx: -slop, dy: -slop)
               .contains(point) {
            return true
        }
        if let panelFrame,
           panelFrame.width > 0,
           windowRect(fromGlobalTopLeft: panelFrame, in: contentView)
               .insetBy(dx: -slop, dy: -slop)
               .contains(point) {
            return true
        }
        return false
    }
}

public enum PurahDropdownCoordinator {
    public static let didOpenNotification = Notification.Name("PurahDropdown.didOpen")

    @MainActor
    public static func dismissAll() {
        NotificationCenter.default.post(name: didOpenNotification, object: nil)
    }
}

/// Pure keyboard reducer shared by `PurahDropdown` and `PurahContextMenu`.
enum PurahMenuKeyAction: Equatable {
    case highlight(String)
    case activate(String)
    case openSubmenu(String)
    case closeSubmenu
    case dismiss
    case ignore
}

enum PurahMenuKeyboardNavigator {
    static func selectableItems(in entries: [PurahDropdownEntry]) -> [PurahDropdownItem] {
        entries.compactMap { entry in
            guard case .item(let item) = entry, !item.isDisabled else { return nil }
            return item
        }
    }

    static func handle(
        keyCode: UInt16,
        entries: [PurahDropdownEntry],
        highlightedID: String?,
        hasParentSubmenu: Bool
    ) -> PurahMenuKeyAction {
        let items = selectableItems(in: entries)
        let currentIndex = highlightedID.flatMap { id in items.firstIndex { $0.id == id } }

        switch keyCode {
        case 53: // Escape
            return .dismiss
        case 125: // Down arrow
            guard !items.isEmpty else { return .ignore }
            let nextIndex = currentIndex.map { ($0 + 1) % items.count } ?? 0
            return .highlight(items[nextIndex].id)
        case 126: // Up arrow
            guard !items.isEmpty else { return .ignore }
            let prevIndex = currentIndex.map { ($0 - 1 + items.count) % items.count } ?? (items.count - 1)
            return .highlight(items[prevIndex].id)
        case 124: // Right arrow
            guard let index = currentIndex, !items[index].children.isEmpty else { return .ignore }
            return .openSubmenu(items[index].id)
        case 123, 51: // Left arrow or Delete/Backspace
            return hasParentSubmenu ? .closeSubmenu : .ignore
        case 36, 76, 49: // Return, Keypad Enter, Space
            guard let index = currentIndex else { return .ignore }
            let item = items[index]
            return item.children.isEmpty ? .activate(item.id) : .openSubmenu(item.id)
        default:
            return .ignore
        }
    }
}

/// The one dropdown surface in the app.
///
/// System `Menu` draws its popup with AppKit, so a theme can style the trigger
/// but never the list behind it. This control owns the list too: the same
/// `PurahSurfaceTokens` fill, border, grain and typography that the rest of the
/// window uses. Themes need no extra registration — any pack that renders the
/// tokens renders this panel.
public struct PurahDropdown<Trigger: View>: View {
    public let entries: [PurahDropdownEntry]
    public var presentation: PurahDropdownPresentation
    public var panelWidth: CGFloat
    public var panelMaxHeight: CGFloat
    public var triggerHeight: CGFloat
    public var startsExpanded: Bool
    public var tokensOverride: PurahSurfaceTokens?
    public var onExpandedChange: ((Bool) -> Void)?
    @ViewBuilder public var trigger: () -> Trigger

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var instanceID = UUID()
    @State private var isExpanded = false
    @State private var submenuPath: [PurahDropdownItem] = []
    @State private var hoveringOptionID: String?
    @State private var isHoveringTrigger = false
    @State private var isHoveringPanel = false
    @State private var triggerFrame: CGRect = .zero
    @State private var panelSize: CGSize = .zero
    @State private var hoverExitTask: Task<Void, Never>?
    @State private var clickOutsideMonitor: Any?
    @State private var keyMonitor: Any?

    public init(
        entries: [PurahDropdownEntry],
        presentation: PurahDropdownPresentation = .inline(),
        panelWidth: CGFloat = 180,
        panelMaxHeight: CGFloat = 320,
        triggerHeight: CGFloat = 22,
        startsExpanded: Bool = false,
        tokensOverride: PurahSurfaceTokens? = nil,
        onExpandedChange: ((Bool) -> Void)? = nil,
        @ViewBuilder trigger: @escaping () -> Trigger
    ) {
        self.entries = entries
        self.presentation = presentation
        self.panelWidth = panelWidth
        self.panelMaxHeight = panelMaxHeight
        self.triggerHeight = triggerHeight
        self.startsExpanded = startsExpanded
        self.tokensOverride = tokensOverride
        self.onExpandedChange = onExpandedChange
        self.trigger = trigger
        _isExpanded = State(initialValue: startsExpanded)
    }

    private var tokens: PurahSurfaceTokens {
        tokensOverride ?? PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var currentEntries: [PurahDropdownEntry] {
        submenuPath.last?.children ?? entries
    }

    public var body: some View {
        switch presentation {
        case .inline(let expandsUpward, let alignTrailing):
            inlineBody(expandsUpward: expandsUpward, alignTrailing: alignTrailing)
        case .popover(let arrowEdge):
            popoverBody(arrowEdge: arrowEdge)
        }
    }

    private var triggerButton: some View {
        Button {
            toggle()
        } label: {
            trigger()
        }
        .buttonStyle(.plain)
    }

    private func inlineBody(expandsUpward: Bool, alignTrailing: Bool) -> some View {
        triggerButton
            .fixedSize()
            .background {
                if isExpanded {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { triggerFrame = proxy.frame(in: .global) }
                            .onChange(of: proxy.frame(in: .global)) { _, frame in
                                triggerFrame = frame
                            }
                    }
                }
            }
            .onHover { hovering in
                updatePointerHover(hovering, isPanel: false)
            }
            .overlay(alignment: inlineOverlayAlignment(
                expandsUpward: expandsUpward,
                alignTrailing: alignTrailing
            )) {
                if isExpanded {
                    panel(inPopover: false)
                        .background {
                            GeometryReader { proxy in
                                Color.clear
                                    .onAppear { panelSize = proxy.size }
                                    .onChange(of: proxy.size) { _, size in
                                        panelSize = size
                                    }
                            }
                        }
                        .offset(y: expandsUpward ? -(triggerHeight + 2) : triggerHeight + 2)
                        .zIndex(2)
                        .allowsHitTesting(true)
                        .onHover { hovering in
                            updatePointerHover(hovering, isPanel: true)
                        }
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(
                                    scale: 0.97,
                                    anchor: inlineScaleAnchor(
                                        expandsUpward: expandsUpward,
                                        alignTrailing: alignTrailing
                                    )
                                ))
                        )
                }
            }
            .zIndex(1)
            .background {
                Color.clear.preference(
                    key: InDrawerDropdownPanelFramesPreferenceKey.self,
                    value: inlinePanelGlobalFrame.map { [$0] } ?? []
                )
            }
            .onChange(of: isExpanded) { _, expanded in
                onExpandedChange?(expanded)
                if expanded {
                    PurahContextMenuController.shared.dismiss()
                    NotificationCenter.default.post(
                        name: PurahDropdownCoordinator.didOpenNotification,
                        object: instanceID
                    )
                    installMonitors()
                } else {
                    removeMonitors()
                    panelSize = .zero
                    submenuPath = []
                    hoveringOptionID = nil
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: PurahDropdownCoordinator.didOpenNotification)) { note in
                guard isExpanded, (note.object as? UUID) != instanceID else { return }
                close()
            }
            .onAppear {
                if isExpanded {
                    PurahContextMenuController.shared.dismiss()
                    NotificationCenter.default.post(
                        name: PurahDropdownCoordinator.didOpenNotification,
                        object: instanceID
                    )
                    installMonitors()
                }
            }
            .onDisappear {
                hoverExitTask?.cancel()
                hoverExitTask = nil
                removeMonitors()
            }
    }

    private func popoverBody(arrowEdge: Edge?) -> some View {
        triggerButton
            .popover(isPresented: $isExpanded, arrowEdge: arrowEdge ?? .bottom) {
                panel(inPopover: true)
                    .presentationBackground {
                        PurahDropdownPanelBackground(
                            tokensOverride: tokensOverride,
                            placement: .behindWindow
                        )
                    }
                    .onExitCommand {
                        close()
                    }
            }
            .onChange(of: isExpanded) { _, expanded in
                onExpandedChange?(expanded)
                if expanded {
                    PurahContextMenuController.shared.dismiss()
                    NotificationCenter.default.post(
                        name: PurahDropdownCoordinator.didOpenNotification,
                        object: instanceID
                    )
                    installKeyboardMonitorOnly()
                } else {
                    removeMonitors()
                    submenuPath = []
                    hoveringOptionID = nil
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: PurahDropdownCoordinator.didOpenNotification)) { note in
                guard isExpanded, (note.object as? UUID) != instanceID else { return }
                close()
            }
            .onAppear {
                if isExpanded {
                    installKeyboardMonitorOnly()
                }
            }
            .onDisappear {
                removeMonitors()
            }
    }

    private var inlinePanelGlobalFrame: CGRect? {
        guard isExpanded, triggerFrame.width > 0, panelSize.width > 0 else {
            return nil
        }
        guard case .inline(let expandsUpward, let alignTrailing) = presentation else { return nil }
        return CGRect(
            x: alignTrailing ? triggerFrame.maxX - panelSize.width : triggerFrame.minX,
            y: expandsUpward
                ? triggerFrame.maxY - panelSize.height - triggerHeight - 2
                : triggerFrame.minY + triggerHeight + 2,
            width: panelSize.width,
            height: panelSize.height
        )
    }

    private func inlineOverlayAlignment(expandsUpward: Bool, alignTrailing: Bool) -> Alignment {
        switch (expandsUpward, alignTrailing) {
        case (false, false): return .topLeading
        case (false, true): return .topTrailing
        case (true, false): return .bottomLeading
        case (true, true): return .bottomTrailing
        }
    }

    private func inlineScaleAnchor(expandsUpward: Bool, alignTrailing: Bool) -> UnitPoint {
        switch (expandsUpward, alignTrailing) {
        case (false, false): return .topLeading
        case (false, true): return .topTrailing
        case (true, false): return .bottomLeading
        case (true, true): return .bottomTrailing
        }
    }

    private func panel(inPopover: Bool) -> some View {
        let height = estimatedPanelHeight
        let shape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
        let content = VStack(spacing: 0) {
            if !submenuPath.isEmpty {
                PurahMenuSubmenuBackRow(
                    title: submenuPath.last?.title ?? "",
                    tokens: tokens
                ) {
                    guard isExpanded else { return }
                    hoverExitTask?.cancel()
                    hoverExitTask = nil
                    withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                        _ = submenuPath.popLast()
                    }
                }
            }

            PurahScrollableBody(indicators: .automatic) {
                VStack(spacing: 0) {
                    ForEach(currentEntries) { entry in
                        switch entry {
                        case .item(let item):
                            optionButton(item)
                        case .separator:
                            PurahMenuSeparator(tokens: tokens)
                        }
                    }
                }
                .padding(.vertical, 3)
            }
            .frame(height: max(height - (submenuPath.isEmpty ? 0 : 24), 24))
        }
        .frame(width: panelWidth, height: height)
        .clipShape(shape)
        .contentShape(shape)

        return Group {
            if inPopover {
                content
            } else {
                content
                    .background {
                        PurahDropdownPanelBackground(
                            tokensOverride: tokensOverride,
                            placement: .withinWindow
                        )
                        .shadow(
                            color: tokens.contactShadow,
                            radius: 12,
                            x: 0,
                            y: 4
                        )
                    }
            }
        }
        .onExitCommand {
            close()
        }
    }

    /// A `ScrollView` has no intrinsic height: with only `maxHeight` to go on it
    /// collapses to a sliver inside an overlay, so the menu opened with an
    /// invisible body. Rows are fixed-height, so the panel can state its own
    /// height and still scroll once the list outgrows `panelMaxHeight`.
    private var estimatedPanelHeight: CGFloat {
        let rowHeight: CGFloat = 24
        let separatorHeight: CGFloat = 7
        let verticalPadding: CGFloat = 6
        let backRowHeight: CGFloat = submenuPath.isEmpty ? 0 : 24
        let rowsHeight = currentEntries.reduce(CGFloat(0)) { partial, entry in
            switch entry {
            case .item: return partial + rowHeight
            case .separator: return partial + separatorHeight
            }
        }
        return min(
            max(rowsHeight + backRowHeight + verticalPadding, 28),
            panelMaxHeight
        )
    }

    private func optionButton(_ item: PurahDropdownItem) -> some View {
        Button {
            if item.children.isEmpty {
                item.action()
                close()
            } else {
                guard isExpanded else { return }
                hoverExitTask?.cancel()
                hoverExitTask = nil
                withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
                    submenuPath.append(item)
                }
            }
        } label: {
            PurahMenuRowLabel(
                item: item,
                tokens: tokens,
                isHighlighted: hoveringOptionID == item.id
            )
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.45 : 1)
        .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : .isButton)
        .onHover { hovering in
            hoveringOptionID = hovering ? item.id : nil
        }
    }

    private func toggle() {
        hoverExitTask?.cancel()
        hoverExitTask = nil
        if !isExpanded {
            submenuPath = []
        }
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)) {
            isExpanded.toggle()
        }
    }

    private func close() {
        hoverExitTask?.cancel()
        hoverExitTask = nil
        withAnimation(PurahMotionPolicy.animation(PurahMotionPolicy.menuCommit, reduceMotion: reduceMotion)) {
            isExpanded = false
            hoveringOptionID = nil
        }
    }

    private func updatePointerHover(_ hovering: Bool, isPanel: Bool) {
        if isPanel {
            isHoveringPanel = hovering
        } else {
            isHoveringTrigger = hovering
        }

        hoverExitTask?.cancel()
        hoverExitTask = nil
        guard isExpanded, !isHoveringTrigger, !isHoveringPanel else { return }

        hoverExitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            close()
        }
    }

    private func installMonitors() {
        removeMonitors()
        clickOutsideMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            guard isExpanded else { return event }
            if !eventIsInsideDropdown(event) {
                close()
            }
            return event
        }
        attachKeyMonitor()
    }

    private func installKeyboardMonitorOnly() {
        removeMonitors()
        attachKeyMonitor()
    }

    private func attachKeyMonitor() {
        let stepAnimation = PurahMotionPolicy.animation(PurahMotionPolicy.microLight, reduceMotion: reduceMotion)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard isExpanded else { return event }
            switch PurahMenuKeyboardNavigator.handle(
                keyCode: event.keyCode,
                entries: currentEntries,
                highlightedID: hoveringOptionID,
                hasParentSubmenu: !submenuPath.isEmpty
            ) {
            case .highlight(let id):
                hoveringOptionID = id
                return nil
            case .activate(let id):
                if let item = PurahMenuKeyboardNavigator.selectableItems(in: currentEntries).first(where: { $0.id == id }) {
                    item.action()
                    close()
                }
                return nil
            case .openSubmenu(let id):
                if let item = PurahMenuKeyboardNavigator.selectableItems(in: currentEntries).first(where: { $0.id == id }),
                   !item.children.isEmpty {
                    hoverExitTask?.cancel()
                    hoverExitTask = nil
                    withAnimation(stepAnimation) {
                        submenuPath.append(item)
                        hoveringOptionID = PurahMenuKeyboardNavigator.selectableItems(in: item.children).first?.id
                    }
                }
                return nil
            case .closeSubmenu:
                hoverExitTask?.cancel()
                hoverExitTask = nil
                let parentID = submenuPath.last?.id
                withAnimation(stepAnimation) {
                    _ = submenuPath.popLast()
                    hoveringOptionID = parentID
                }
                return nil
            case .dismiss:
                close()
                return nil
            case .ignore:
                return event
            }
        }
    }

    private func removeMonitors() {
        if let clickOutsideMonitor {
            NSEvent.removeMonitor(clickOutsideMonitor)
            self.clickOutsideMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func eventIsInsideDropdown(_ event: NSEvent) -> Bool {
        guard let window = event.window, let contentView = window.contentView else {
            return true
        }
        return InDrawerDropdownFrameMath.containsWindowPoint(
            event.locationInWindow,
            triggerFrame: triggerFrame,
            panelFrame: inlinePanelGlobalFrame,
            in: contentView
        )
    }
}

struct PurahDropdownPanelBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var tokensOverride: PurahSurfaceTokens?
    var placement: PurahMenuBackdropPlacement = .withinWindow

    var body: some View {
        let tokens = tokensOverride ?? PurahSurfaceTokens(colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
        PurahMenuSurfaceBackground(
            shape: shape,
            tokens: tokens,
            placement: placement
        )
    }
}

/// Shared row label used by both `PurahDropdown` and `PurahContextMenu` so
/// dropdown lists and right-click menus render with identical metrics,
/// typography, and hover highlights across every theme pack.
internal struct PurahMenuRowLabel: View {
    let item: PurahDropdownItem
    let tokens: PurahSurfaceTokens
    let isHighlighted: Bool

    var body: some View {
        let destructiveInk = tokens.dangerAccent.adaptiveInk(for: tokens.colorScheme)
        let checkmarkInk = tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme)
        let resolvedIconTint: Color = if item.isDestructive {
            destructiveInk
        } else if let customTint = item.iconTint {
            customTint.adaptiveInk(for: tokens.colorScheme)
        } else {
            tokens.hudSecondaryInk
        }

        HStack(spacing: 7) {
            if let icon = item.systemImage {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(resolvedIconTint)
                    .frame(width: 13)
            } else if let swatch = item.swatchColor {
                Circle()
                    .fill(swatch)
                    .frame(width: 7, height: 7)
                    .overlay(
                        Circle().strokeBorder(tokens.innerSpecularBorder, lineWidth: 0.5)
                    )
                    .frame(width: 13)
            }
            Text(item.title)
                .font(tokens.bodyFont(size: 10, weight: item.isSelected ? .semibold : .regular))
                .lineLimit(1)
                .foregroundColor(
                    item.isDestructive
                        ? destructiveInk
                        : tokens.hudPrimaryInk.opacity(item.isSelected || isHighlighted ? 1.0 : 0.90)
                )
            Spacer(minLength: 0)
            if !item.children.isEmpty {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(isHighlighted ? 0.9 : 0.7))
            } else if item.isSelected && item.showsCheckmark {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(checkmarkInk)
            }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .background {
            if isHighlighted {
                let highlightShape = RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                let fillTint: Color = item.isDestructive
                    ? tokens.dangerAccent.opacity(tokens.isDark ? 0.16 : 0.11)
                    : tokens.hudPrimaryInk.opacity(
                        tokens.surfaceSpec.backdropMode == .hudGlass
                            ? (tokens.isDark ? 0.12 : 0.085)
                            : (tokens.isDark ? 0.09 : 0.065)
                    )
                if tokens.surfaceSpec.backdropMode == .hudGlass {
                    highlightShape
                        .fill(fillTint)
                        .overlay(
                            highlightShape.strokeBorder(
                                item.isDestructive
                                    ? destructiveInk.opacity(tokens.isDark ? 0.30 : 0.24)
                                    : tokens.innerSpecularBorder.opacity(tokens.isDark ? 0.22 : 0.45),
                                lineWidth: 0.5
                            )
                        )
                        .padding(.horizontal, 3)
                } else {
                    highlightShape
                        .fill(fillTint)
                        .padding(.horizontal, 3)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

/// Shared submenu navigation header row for `PurahDropdown` and `PurahContextMenu`.
internal struct PurahMenuSubmenuBackRow: View {
    let title: String
    let tokens: PurahSurfaceTokens
    var rowHeight: CGFloat = 24
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(title)
                    .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundColor(isHovered ? tokens.hudPrimaryInk : tokens.hudSecondaryInk)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                        .fill(tokens.hudPrimaryInk.opacity(tokens.isDark ? 0.08 : 0.055))
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: 1)
        }
    }
}

/// Shared hairline separator rule for `PurahDropdown` and `PurahContextMenu`.
internal struct PurahMenuSeparator: View {
    let tokens: PurahSurfaceTokens

    var body: some View {
        Rectangle()
            .fill(tokens.hairlineBorder)
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
    }
}
