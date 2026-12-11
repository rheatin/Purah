// Sources/PurahUI/Common/PurahContextMenu.swift
import SwiftUI
import AppKit
import Observation
import PurahCore

/// The app's right-click surface.
///
/// SwiftUI's `.contextMenu` hands the list to AppKit, so a theme can style the
/// card but never the menu behind it. This control owns the list the same way
/// `PurahDropdown` does: one panel built from `PurahSurfaceTokens`, hosted in
/// its own non-activating window so it can extend past a clipped drawer card.
public struct PurahContextMenuModifier: ViewModifier {
    let entries: [PurahDropdownEntry]?
    let entriesProvider: (@MainActor () -> [PurahDropdownEntry])?
    let store: PurahWorkspaceStore?
    @Environment(\.colorScheme) private var colorScheme

    public init(entries: [PurahDropdownEntry], store: PurahWorkspaceStore?) {
        self.entries = entries
        self.entriesProvider = nil
        self.store = store
    }

    public init(
        store: PurahWorkspaceStore?,
        entriesProvider: @escaping @MainActor () -> [PurahDropdownEntry]
    ) {
        self.entries = nil
        self.entriesProvider = entriesProvider
        self.store = store
    }

    public func body(content: Content) -> some View {
        content.overlay(
            PurahContextMenuInstaller(
                entries: entries,
                entriesProvider: entriesProvider,
                store: store,
                colorScheme: colorScheme
            )
        )
    }
}

public extension View {
    /// Right-click with a menu drawn from the active theme.
    func purahContextMenu(
        _ entries: [PurahDropdownEntry],
        store: PurahWorkspaceStore? = nil
    ) -> some View {
        modifier(PurahContextMenuModifier(entries: entries, store: store))
    }

    /// Right-click with a lazily constructed menu, evaluated only on right-click
    /// so scrolling lists do not allocate context menu entries during layout.
    func purahContextMenu(
        store: PurahWorkspaceStore? = nil,
        entries: @escaping @MainActor () -> [PurahDropdownEntry]
    ) -> some View {
        modifier(PurahContextMenuModifier(store: store, entriesProvider: entries))
    }
}

/// One place that decides what a host card's right-click menu contains.
///
/// Every card used to spell out plugin actions, Configure, Pin and Unmount by
/// hand. Two of those spellings drifted, which is how a menu ended up with two
/// pin rows. The list is built here once.
@MainActor
public enum PurahContextMenuBuilder {
    public enum PinTarget {
        case drawer
        case item

        @MainActor
        fileprivate func title(isPinned: Bool) -> String {
            switch (self, isPinned) {
            case (.drawer, false): return "contextMenu.pinDrawer".localized
            case (.drawer, true): return "contextMenu.unpinDrawer".localized
            case (.item, false): return "contextMenu.pinItem".localized
            case (.item, true): return "contextMenu.unpinItem".localized
            }
        }
    }

    public static func hostEntries(
        pluginActions: [PurahMenuAction],
        displayName: String,
        isPinned: Bool,
        pinTarget: PinTarget,
        onConfigure: @escaping () -> Void,
        onTogglePin: @escaping () -> Void,
        onUnmount: (() -> Void)? = nil
    ) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = pluginActions.map { action in
            .item(PurahDropdownItem(
                id: action.id,
                title: action.title,
                systemImage: action.systemImage,
                isDestructive: action.isDestructive,
                showsCheckmark: false,
                // Plugin actions are main-actor closures; this menu only runs
                // its rows from AppKit's main-thread event loop.
                action: { MainActor.assumeIsolated { action.action() } }
            ))
        }
        if !entries.isEmpty {
            entries.append(.separator("plugin-actions"))
        }
        entries.append(.item(PurahDropdownItem(
            id: "host-configure",
            title: String(format: "contextMenu.configure".localized, displayName),
            systemImage: "gearshape",
            showsCheckmark: false,
            action: onConfigure
        )))
        entries.append(.item(PurahDropdownItem(
            id: "host-pin",
            title: pinTarget.title(isPinned: isPinned),
            systemImage: isPinned ? "pin.slash" : "pin",
            showsCheckmark: false,
            action: onTogglePin
        )))
        if let onUnmount {
            entries.append(.separator("host-unmount"))
            entries.append(.item(PurahDropdownItem(
                id: "host-unmount-action",
                title: "contextMenu.unmountFromRail".localized,
                systemImage: "xmark.circle",
                isDestructive: true,
                showsCheckmark: false,
                action: onUnmount
            )))
        }
        return entries
    }
}

private struct PurahContextMenuInstaller: NSViewRepresentable {
    let entries: [PurahDropdownEntry]?
    let entriesProvider: (@MainActor () -> [PurahDropdownEntry])?
    let store: PurahWorkspaceStore?
    let colorScheme: ColorScheme

    func makeNSView(context: Context) -> PurahContextMenuCatcherView {
        let view = PurahContextMenuCatcherView()
        view.entries = entries ?? []
        view.entriesProvider = entriesProvider
        view.store = store
        view.colorScheme = colorScheme
        return view
    }

    func updateNSView(_ nsView: PurahContextMenuCatcherView, context: Context) {
        nsView.entries = entries ?? []
        nsView.entriesProvider = entriesProvider
        nsView.store = store
        nsView.colorScheme = colorScheme
    }

    static func dismantleNSView(_ nsView: PurahContextMenuCatcherView, coordinator: ()) {
        PurahContextMenuController.shared.dismiss(ifOwnedBy: nsView)
    }
}

/// A transparent overlay that claims right-clicks and nothing else.
///
/// `hitTest` is asked during event dispatch, so the current event is the
/// cheapest honest signal: return the view for a right-click, `nil` for every
/// other event so hover and left-click keep flowing to the SwiftUI content
/// underneath.
final class PurahContextMenuCatcherView: NSView {
    var entries: [PurahDropdownEntry] = []
    var entriesProvider: (@MainActor () -> [PurahDropdownEntry])?
    weak var store: PurahWorkspaceStore?
    var colorScheme: ColorScheme = .dark

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            PurahContextMenuController.shared.dismiss(ifOwnedBy: self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard NSApp.currentEvent?.type == .rightMouseDown else { return nil }
        return super.hitTest(point)
    }

    override func rightMouseDown(with event: NSEvent) {
        let resolvedEntries = entriesProvider?() ?? entries
        guard !resolvedEntries.isEmpty else { return }
        let screenPoint = window?.convertPoint(toScreen: event.locationInWindow)
            ?? NSEvent.mouseLocation
        PurahContextMenuController.shared.show(
            entries: resolvedEntries,
            at: screenPoint,
            store: store,
            colorScheme: colorScheme,
            ownerView: self
        )
    }
}

@MainActor
@Observable
internal final class PurahContextMenuSession {
    let rootEntries: [PurahDropdownEntry]
    var submenuPath: [PurahDropdownItem] = []
    var highlightedID: String? = nil

    init(entries: [PurahDropdownEntry]) {
        self.rootEntries = entries
    }

    var currentEntries: [PurahDropdownEntry] {
        submenuPath.last?.children ?? rootEntries
    }

    func pushSubmenu(_ item: PurahDropdownItem) {
        guard !item.children.isEmpty else { return }
        submenuPath.append(item)
        highlightedID = PurahMenuKeyboardNavigator.selectableItems(in: item.children).first?.id
    }

    func popSubmenu() {
        let parentID = submenuPath.popLast()?.id
        highlightedID = parentID
    }
}

@MainActor
public final class PurahContextMenuController {
    public static let shared = PurahContextMenuController()

    private var panel: NSPanel?
    private weak var boundStore: PurahWorkspaceStore?
    private weak var ownerView: NSView?
    internal var activeSession: PurahContextMenuSession?
    private var showGeneration: UInt64 = 0
    private var clickMonitor: Any?
    private var globalMonitor: Any?
    private var keyMonitor: Any?

    private init() {}

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    internal var currentPanelAppearanceName: NSAppearance.Name? {
        panel?.appearance?.name
    }

    public func show(
        entries: [PurahDropdownEntry],
        at screenPoint: NSPoint,
        store: PurahWorkspaceStore?,
        colorScheme: ColorScheme,
        ownerView: NSView? = nil
    ) {
        guard !entries.isEmpty else { return }
        dismiss()
        NotificationCenter.default.post(
            name: PurahDropdownCoordinator.didOpenNotification,
            object: nil
        )

        showGeneration &+= 1
        let generation = showGeneration
        boundStore = store
        self.ownerView = ownerView
        let initialPodId = store?.activeDrawerPodId
        let initialItemId = store?.activeDrawerItemId
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let cornerRadius = CGFloat(tokens.geometry.cardRadius)
        let session = PurahContextMenuSession(entries: entries)
        activeSession = session
        let root = PurahContextMenuPanelView(
            session: session,
            tokens: tokens,
            onSelect: { [weak self] item in
                self?.dismiss()
                item.action()
            },
            onHeightChange: { [weak self] newHeight in
                self?.resizePanelHeight(newHeight, generation: generation)
            }
        )
        .environment(\.colorScheme, tokens.colorScheme)
        .fontDesign(tokens.fontDesign)
        .tint(tokens.primaryAccent)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = cornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        hosting.layoutSubtreeIfNeeded()

        var size = hosting.fittingSize
        if !size.width.isFinite || size.width < 1 { size.width = 208 }
        if !size.height.isFinite || size.height < 1 { size.height = 28 }
        size.width = ceil(size.width)
        size.height = ceil(size.height)

        let panel = getOrCreatePanel()
        panel.appearance = NSAppearance(named: tokens.isDark ? .darkAqua : .aqua)
        panel.contentView = hosting
        panel.setFrame(NSRect(origin: .zero, size: size), display: false)
        panel.setFrameOrigin(origin(for: size, near: screenPoint))
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.invalidateShadow()

        boundStore?.activeContextMenuScreenFrame = panel.frame.insetBy(dx: -6, dy: -6)
        boundStore?.onDismissContextMenu = { [weak self] in
            self?.dismiss()
        }
        if let store {
            armDrawerChangeObservation(
                store: store,
                generation: generation,
                initialPodId: initialPodId,
                initialItemId: initialItemId
            )
        }
        installMonitors()
    }

    public func dismiss(ifOwnedBy view: NSView) {
        guard ownerView === view else { return }
        dismiss()
    }

    public func dismiss() {
        showGeneration &+= 1
        removeMonitors()
        boundStore?.onDismissContextMenu = nil
        boundStore?.activeContextMenuScreenFrame = nil
        boundStore = nil
        ownerView = nil
        activeSession = nil
        panel?.orderOut(nil)
    }

    /// Resizes the panel when navigating into or out of a submenu while
    /// keeping the panel's top edge anchored so rows do not jump away from the
    /// pointer.
    private func resizePanelHeight(_ rawHeight: CGFloat, generation: UInt64) {
        guard showGeneration == generation,
              let panel,
              panel.isVisible else { return }
        let targetHeight = max(ceil(rawHeight), 28)
        guard abs(panel.frame.height - targetHeight) >= 1 else { return }

        var frame = panel.frame
        let topY = frame.maxY
        frame.size.height = targetHeight
        frame.origin.y = topY - targetHeight

        let screen = NSScreen.screens.first { $0.frame.intersects(frame) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            let margin: CGFloat = 6
            frame.origin.y = min(max(frame.origin.y, visible.minY + margin), visible.maxY - frame.height - margin)
        }

        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
        boundStore?.activeContextMenuScreenFrame = panel.frame.insetBy(dx: -6, dy: -6)
    }

    private func armDrawerChangeObservation(
        store: PurahWorkspaceStore,
        generation: UInt64,
        initialPodId: String?,
        initialItemId: String?
    ) {
        withObservationTracking {
            _ = store.activeDrawerPodId
            _ = store.activeDrawerItemId
        } onChange: { [weak self, weak store] in
            Task { @MainActor [weak self, weak store] in
                guard let self, let store, self.showGeneration == generation, self.isVisible else {
                    return
                }
                if store.activeDrawerPodId != initialPodId || store.activeDrawerItemId != initialItemId {
                    self.dismiss()
                } else {
                    self.armDrawerChangeObservation(
                        store: store,
                        generation: generation,
                        initialPodId: initialPodId,
                        initialItemId: initialItemId
                    )
                }
            }
        }
    }

    private func origin(for size: CGSize, near point: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(point) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            return NSPoint(x: point.x, y: point.y - size.height)
        }
        let margin: CGFloat = 6
        var x = point.x
        var y = point.y - size.height
        x = min(max(x, visible.minX + margin), visible.maxX - size.width - margin)
        y = min(max(y, visible.minY + margin), visible.maxY - size.height - margin)
        return NSPoint(x: x, y: y)
    }

    private func installMonitors() {
        removeMonitors()
        clickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel {
                self.dismiss()
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isVisible == true else {
                return event
            }
            return self.handleKeyCode(event.keyCode) ? nil : event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.dismiss() }
        }
    }

    /// Handles a keyboard event while the context menu panel is visible.
    /// Returns `true` when the key was consumed by menu navigation.
    @discardableResult
    internal func handleKeyCode(_ keyCode: UInt16) -> Bool {
        guard isVisible, let session = activeSession else { return false }
        let entries = session.currentEntries
        switch PurahMenuKeyboardNavigator.handle(
            keyCode: keyCode,
            entries: entries,
            highlightedID: session.highlightedID,
            hasParentSubmenu: !session.submenuPath.isEmpty
        ) {
        case .highlight(let id):
            session.highlightedID = id
            return true
        case .activate(let id):
            if let item = PurahMenuKeyboardNavigator.selectableItems(in: entries).first(where: { $0.id == id }) {
                dismiss()
                item.action()
            }
            return true
        case .openSubmenu(let id):
            if let item = PurahMenuKeyboardNavigator.selectableItems(in: entries).first(where: { $0.id == id }),
               !item.children.isEmpty {
                withAnimation(PurahMotionPolicy.microLight) {
                    session.pushSubmenu(item)
                }
            }
            return true
        case .closeSubmenu:
            withAnimation(PurahMotionPolicy.microLight) {
                session.popSubmenu()
            }
            return true
        case .dismiss:
            dismiss()
            return true
        case .ignore:
            return false
        }
    }

    private func removeMonitors() {
        for monitor in [clickMonitor, globalMonitor, keyMonitor] {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
        clickMonitor = nil
        globalMonitor = nil
        keyMonitor = nil
    }

    private func getOrCreatePanel() -> NSPanel {
        if let panel { return panel }
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 208, height: 40),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.level = .floating
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.becomesKeyOnlyIfNeeded = true
        created.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        panel = created
        return created
    }
}

internal struct PurahContextMenuPanelView: View {
    let session: PurahContextMenuSession
    let tokens: PurahSurfaceTokens
    let onSelect: (PurahDropdownItem) -> Void
    var onHeightChange: ((CGFloat) -> Void)? = nil

    init(
        session: PurahContextMenuSession,
        tokens: PurahSurfaceTokens,
        onSelect: @escaping (PurahDropdownItem) -> Void,
        onHeightChange: ((CGFloat) -> Void)? = nil
    ) {
        self.session = session
        self.tokens = tokens
        self.onSelect = onSelect
        self.onHeightChange = onHeightChange
    }

    init(
        entries: [PurahDropdownEntry],
        tokens: PurahSurfaceTokens,
        onSelect: @escaping (PurahDropdownItem) -> Void,
        onHeightChange: ((CGFloat) -> Void)? = nil
    ) {
        self.init(
            session: PurahContextMenuSession(entries: entries),
            tokens: tokens,
            onSelect: onSelect,
            onHeightChange: onHeightChange
        )
    }

    private let width: CGFloat = 208
    private let rowHeight: CGFloat = 24
    private let separatorHeight: CGFloat = 7
    private let maxHeight: CGFloat = 340

    private var currentEntries: [PurahDropdownEntry] {
        session.currentEntries
    }

    private var contentHeight: CGFloat {
        let backRowHeight: CGFloat = session.submenuPath.isEmpty ? 0 : rowHeight
        let rows = currentEntries.reduce(CGFloat(0)) { partial, entry in
            switch entry {
            case .item: return partial + rowHeight
            case .separator: return partial + separatorHeight
            }
        }
        return backRowHeight + rows + 8
    }

    private var resolvedHeight: CGFloat {
        min(max(contentHeight, 28), maxHeight)
    }

    var body: some View {
        let radius = CGFloat(tokens.geometry.cardRadius)
        let panelShape = UnevenRoundedRectangle(
            topLeadingRadius: radius,
            bottomLeadingRadius: radius,
            bottomTrailingRadius: radius,
            topTrailingRadius: radius,
            style: .continuous
        )
        VStack(spacing: 0) {
            if let parent = session.submenuPath.last {
                submenuBackRow(title: parent.title)
            }
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(currentEntries) { entry in
                        switch entry {
                        case .item(let item):
                            row(item)
                        case .separator:
                            Rectangle()
                                .fill(tokens.hairlineBorder)
                                .frame(height: 1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: width, height: resolvedHeight)
        .liquidDrawerBackground(
            shape: panelShape,
            accentColor: tokens.primaryAccent,
            includesOuterShadow: false
        )
        .onChange(of: resolvedHeight) { _, newHeight in
            onHeightChange?(newHeight)
        }
    }

    private func submenuBackRow(title: String) -> some View {
        Button {
            withAnimation(PurahMotionPolicy.microLight) {
                session.popSubmenu()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(title)
                    .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundColor(tokens.hudSecondaryInk)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(tokens.hairlineBorder)
                .frame(height: 1)
        }
    }

    private func row(_ item: PurahDropdownItem) -> some View {
        PurahContextMenuRow(
            item: item,
            tokens: tokens,
            isHighlighted: session.highlightedID == item.id,
            onHoverChange: { hovering in
                if hovering {
                    session.highlightedID = item.id
                } else if session.highlightedID == item.id {
                    session.highlightedID = nil
                }
            }
        ) {
            if item.children.isEmpty {
                onSelect(item)
            } else {
                withAnimation(PurahMotionPolicy.microLight) {
                    session.pushSubmenu(item)
                }
            }
        }
    }
}

private struct PurahContextMenuRow: View {
    let item: PurahDropdownItem
    let tokens: PurahSurfaceTokens
    let isHighlighted: Bool
    let onHoverChange: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon = item.systemImage {
                    Image(systemName: icon)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(item.iconTint ?? tokens.hudSecondaryInk)
                        .frame(width: 13)
                } else if let swatch = item.swatchColor {
                    Circle()
                        .fill(swatch)
                        .frame(width: 7, height: 7)
                        .overlay(Circle().strokeBorder(tokens.innerSpecularBorder, lineWidth: 0.5))
                        .frame(width: 13)
                }
                Text(item.title)
                    .font(tokens.bodyFont(size: 10, weight: item.isSelected ? .bold : .regular))
                    .lineLimit(1)
                    .foregroundColor(
                        item.isDestructive
                            ? tokens.dangerAccent
                            : tokens.hudPrimaryInk.opacity(item.isSelected ? 1.0 : 0.9)
                    )
                Spacer(minLength: 0)
                if !item.children.isEmpty {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.7))
                } else if item.isSelected && item.showsCheckmark {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(tokens.primaryAccent)
                }
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                    .fill(isHighlighted ? tokens.hudPrimaryInk.opacity(tokens.isDark ? 0.10 : 0.07) : Color.clear)
                    .padding(.horizontal, 3)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.45 : 1)
        .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : .isButton)
        .onHover(perform: onHoverChange)
    }
}
